import Foundation

struct SpeedTester: Sendable {
    let transport: HTTPTransport

    private struct Latency: Sendable {
        let value: Double?
        let window: DateInterval
        let failure: DiagnosticFailure?
        let received: Int
    }

    private struct Batch: Sendable {
        let responses: [HTTPResult]
        let bytesPerRequest: Int
    }

    func measure(server: SpeedServer, mib: Int, seconds: Int, allowsEcho: Bool = false,
                 update: @escaping @Sendable (SpeedResult) async -> Void) async -> SpeedResult {
        let start = ContinuousClock.now
        let startDate = Date()
        let deadline = start.advanced(by: .seconds(seconds))
        var result = SpeedResult(server: server, plannedMiB: mib, limitSeconds: seconds,
            samples: [], idle: [], loaded: [], transferredBytes: 0, duration: 0, failures: [])
        result.methodVersion = 2
        guard server.isValid, SpeedBudget.supportedMiB.contains(mib), SpeedBudget.supportedSeconds.contains(seconds) else {
            result.failures.append(.init(kind: .unexpected, domain: "MlemSpeed", code: 1))
            return result
        }

        result.phase = .latency
        await update(result)
        async let echo = measureEcho(allowed: allowsEcho, target: server.echoTarget)
        let idleDeadline = min(deadline, start.advanced(by: .seconds(min(5, seconds / 3))))
        for _ in 0..<3 where !Task.isCancelled {
            guard let remaining = Self.remaining(until: idleDeadline) else { break }
            let reply = await latency(server.latencyURL, timeout: min(1.7, remaining))
            if let value = reply.value { result.idle.append(value) }
            if let failure = reply.failure, failure.kind != .cancelled { result.failures.append(failure) }
            result.transferredBytes += reply.received
        }

        let uploadBudget = mib / 2
        let downloadBudget = mib - uploadBudget
        let lanes = mib < 32 ? 2 : 4
        let payload = Self.payload(length: min(16, uploadBudget) * SpeedBudget.bytesPerMiB)
        for direction in ThroughputSample.Direction.allCases where !Task.isCancelled {
            let time = Self.remaining(until: deadline) ?? 0
            let phaseDeadline = direction == .download
                ? ContinuousClock.now.advanced(by: .seconds(time / 2)) : deadline
            result.phase = direction == .download ? .download : .upload
            await update(result)
            let budget = direction == .download ? downloadBudget : uploadBudget
            await measureDirection(direction, server: server, budget: budget, lanes: lanes, payload: payload,
                deadline: phaseDeadline, start: start, startDate: startDate, result: &result, update: update)
        }

        result.echo = await echo
        result.duration = Self.seconds(start.duration(to: .now))
        result.phase = nil
        return result
    }

    private func measureDirection(_ direction: ThroughputSample.Direction, server: SpeedServer, budget: Int, lanes: Int,
                                  payload: Data, deadline: ContinuousClock.Instant, start: ContinuousClock.Instant,
                                  startDate: Date, result: inout SpeedResult,
                                  update: @escaping @Sendable (SpeedResult) async -> Void) async {
        var remainingMiB = budget
        var nextSize = 1
        var measured = 0.0
        var successfulBatches = 0
        while remainingMiB > 0, measured < 6, !Task.isCancelled,
              let remainingTime = Self.remaining(until: deadline) {
            let connections = min(lanes, remainingMiB)
            let size = min(nextSize, remainingMiB / connections)
            if successfulBatches >= 2 && size * 2 < nextSize && measured >= 2 { break }

            remainingMiB -= size * connections
            let bytes = size * SpeedBudget.bytesPerMiB
            let requestTimeout = min(remainingTime, 8)
            async let probe = loadedLatency(server.latencyURL, timeout: min(remainingTime, 1.6))
            let batch = await transfer(direction, server: server, bytes: bytes, connections: connections,
                                       payload: payload, timeout: requestTimeout)
            let overlapProbe = await probe

            result.transferredBytes += batch.responses.reduce(0) { $0 + $1.receivedBytes + $1.sentBytes }
            let failures = batch.responses.compactMap(\.failure).filter { $0.kind != .cancelled }
            result.failures += failures
            let protocols = batch.responses.compactMap(\.metrics.httpVersion)
            result.transportProtocols = Array(Set((result.transportProtocols ?? []) + protocols)).sorted()
            guard !Task.isCancelled else { break }

            let windows = batch.responses.compactMap { response -> DateInterval? in
                guard response.failure == nil, !response.metrics.cached,
                      response.status.map((200...299).contains) == true else { return nil }
                switch direction {
                case .download:
                    guard response.receivedBytes == batch.bytesPerRequest else { return nil }
                    return response.downloadWindow
                case .upload:
                    guard response.sentBytes == batch.bytesPerRequest else { return nil }
                    return response.uploadWindow
                }
            }
            guard windows.count == connections,
                  let interval = Self.combinedWindow(windows) else {
                if failures.isEmpty {
                    result.failures.append(.init(kind: .unexpected, domain: "MlemSpeed", code: 2))
                }
                break
            }

            measured += interval.duration
            successfulBatches += 1
            result.samples.append(ThroughputSample(direction: direction, connections: connections,
                elapsed: max(0, interval.start.timeIntervalSince(startDate)),
                duration: interval.duration, bytes: connections * bytes))
            if let overlapProbe, let value = overlapProbe.value,
               windows.contains(where: { $0.start <= overlapProbe.window.start && $0.end >= overlapProbe.window.end }) {
                result.loaded.append(value)
                if direction == .download { result.loadDownload = (result.loadDownload ?? []) + [value] }
                else { result.loadUpload = (result.loadUpload ?? []) + [value] }
            }
            result.duration = Self.seconds(start.duration(to: .now))
            await update(result)

            // Aim for transfers of about a second without jumping straight to the largest payload.
            let growth = min(4, max(0.5, 1.1 / interval.duration))
            nextSize = max(1, min(16, Int(ceil(Double(size) * growth))))
        }
    }

    private func transfer(_ direction: ThroughputSample.Direction, server: SpeedServer, bytes: Int,
                          connections: Int, payload: Data, timeout: Double) async -> Batch {
        let body = direction == .upload ? payload.prefix(bytes) : nil
        let limit = direction == .download ? bytes : 4096
        let method = direction == .download ? "GET" : "POST"
        let responses = await withTaskGroup(of: HTTPResult.self, returning: [HTTPResult].self) { group in
            for index in 0..<connections {
                let lane = server.connection(index)
                let url = direction == .download ? lane.downloadURL(bytes: bytes) : lane.uploadURL(bytes: bytes)
                group.addTask {
                    await transport.request(url, method: method, body: body, timeout: timeout,
                        limit: limit, cacheBust: true, identityEncoding: true)
                }
            }
            var completed: [HTTPResult] = []
            for await response in group { completed.append(response) }
            return completed
        }
        return Batch(responses: responses, bytesPerRequest: bytes)
    }

    private func measureEcho(allowed: Bool, target: String?) async -> EchoResult? {
        guard allowed, let target else { return nil }
        return await PacketLoss.measure(target)
    }

    private func loadedLatency(_ url: URL, timeout: Double) async -> Latency? {
        guard timeout > 0.25 else { return nil }
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
        return await latency(url, timeout: timeout - 0.15)
    }

    private func latency(_ url: URL, timeout: Double) async -> Latency {
        let start = Date()
        let result = await transport.request(url, timeout: timeout, limit: 512, cacheBust: true)
        let valid = result.status.map((200...299).contains) == true && result.failure == nil
        let failure = result.failure ?? (valid ? nil : .init(kind: .http, domain: "HTTP", code: result.status ?? 0))
        return Latency(value: valid ? result.metrics.ttfb : nil,
            window: DateInterval(start: start, end: max(start, Date())), failure: failure, received: result.receivedBytes)
    }

    static func combinedWindow(_ windows: [DateInterval]) -> DateInterval? {
        guard let start = windows.map(\.start).min(), let end = windows.map(\.end).max(), end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func remaining(until deadline: ContinuousClock.Instant) -> Double? {
        let seconds = seconds(ContinuousClock.now.duration(to: deadline))
        return seconds > 0.2 ? seconds : nil
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func payload(length: Int) -> Data {
        // The payload contains random bytes only, with no user or device data.
        var data = Data(count: length)
        data.withUnsafeMutableBytes { rawBuffer in
            guard let address = rawBuffer.baseAddress else { return }
            arc4random_buf(address, length)
        }
        return data
    }
}
