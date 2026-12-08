import Foundation
import Network
import os

struct EchoResult: Codable, Sendable {
    let target: String
    let transmitted: Int
    let received: Int

    var loss: Double? {
        transmitted == 0 ? nil : Double(transmitted - received) / Double(transmitted)
    }
}

enum PacketLoss {
    static func address(_ target: String) -> String? {
        if let v4 = IPv4Address(target), let first = v4.rawValue.first, (1..<224).contains(first) {
            return v4.debugDescription
        }
        if let v6 = IPv6Address(target), v6.rawValue.first != 0xff, v6.rawValue.contains(where: { $0 != 0 }) {
            return v6.debugDescription
        }
        return nil
    }

    static func measure(_ target: String) async -> EchoResult? {
        guard let address = address(target) else { return nil }
        let v6 = IPv6Address(address) != nil
        let child = PingProcess()
        return await child.perform(executable: v6 ? "/sbin/ping6" : "/sbin/ping", target: address)
    }

    static func parse(_ output: String, target: String) -> EchoResult? {
        let pattern = /(?m)^(\d+) packets transmitted, (\d+) (?:packets )?received,/
        guard let match = output.firstMatch(of: pattern),
              let tx = Int(match.1), let rx = Int(match.2), (1...5).contains(tx), (0...tx).contains(rx) else {
            return nil
        }
        return EchoResult(target: target, transmitted: tx, received: rx)
    }
}

private final class PingProcess: Sendable {
    private struct State: Sendable {
        var process: Process?
        var cancelled = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func perform(executable: String, target: String) async -> EchoResult? {
        let (values, continuation) = AsyncStream<String>.makeStream()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = ["-n", "-q", "-c", "5", "-i", "0.5", target]
        child.environment = ["LC_ALL": "C"]
        let stdout = Pipe()
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { process in
            defer { continuation.finish() }
            guard process.terminationReason == .exit else { return }
            let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
            continuation.yield(String(decoding: bytes, as: UTF8.self))
        }

        let watchdog = Task {
            try await Task.sleep(for: .seconds(7))
            // SIGINT asks ping to stop and emit the observed counters.
            state.withLock { state in if state.process?.isRunning == true { state.process?.interrupt() } }
        }
        defer {
            watchdog.cancel()
            state.withLock { state in
                if state.process?.isRunning == true { state.process?.terminate() }
                state.process = nil
            }
        }
        return await withTaskCancellationHandler {
            let started = state.withLock { state in
                guard !state.cancelled else { return false }
                do {
                    try child.run()
                    state.process = child
                    return true
                } catch { return false }
            }
            guard started else { return nil }
            for await output in values { return PacketLoss.parse(output, target: target) }
            return nil
        } onCancel: {
            state.withLock { state in
                state.cancelled = true
                if state.process?.isRunning == true { state.process?.terminate() }
            }
        }
    }
}
