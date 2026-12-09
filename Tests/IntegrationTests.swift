import AppKit
import Foundation
import Network
import SwiftUI
import XCTest
@testable import MlemNetworkInspector

@MainActor
final class IntegrationTests: XCTestCase {
    func testHostedAppCreatesMainWindow() async throws {
        for _ in 0..<20 {
            if NSApp.windows.contains(where: { $0.title == "Mlem Network Inspector" && $0.isVisible }) {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let windowDescriptions = NSApp.windows.map { "\($0.title) (\($0.isVisible))" }
        XCTFail("Main window missing. App windows: \(windowDescriptions)")
    }

    func testBothSettingsLayoutsInCompactWindow() async throws {
        let model = AppModel(isolated: true)
        let bounds = NSRect(x: 0, y: 0, width: 545, height: 630)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var snapshots: [Data] = []

        for language in [AppLanguage.en, .ru] {
            model.preferences.language = language
            let content = SettingsView()
                .environment(model)
                .environment(\.locale, model.l.locale)
            let hosting = NSHostingView(rootView: content)
            hosting.frame = bounds
            window.contentView = hosting
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(150))
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let image = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: image)
            let bytes = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 10_000, "Expected window content in \(language.rawValue).")
            snapshots.append(bytes)
            let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.png")
            attachment.name = "Settings window (\(language.rawValue))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertNotEqual(snapshots.first, snapshots.last)
    }

    func testSlowSuccessfulResponseKeepsGreenStatus() {
        let model = AppModel(isolated: true)
        let service = Service(name: "Fixture", category: "dev", endpoints: [])
        let threshold = model.profile.monitor.latencyThreshold
        var probe = makeProbe()
        probe.statusCode = 302

        for (latency, expectedSlow) in [(threshold - 1, false), (threshold, true), (1022, true)] {
            probe.metrics.total = latency
            let status = model.displayStatus(for: service, summary: ServiceSummary(probes: [probe]))
            XCTAssertEqual(status.state, .ready)
            XCTAssertEqual(status.isSlow, expectedSlow)
        }

        probe.state = .partial
        let partial = model.displayStatus(for: service, summary: ServiceSummary(probes: [probe]))
        XCTAssertEqual(partial.state, .partial)
        XCTAssertFalse(partial.isSlow)
    }

    func testScopedHistoryPruneAndDelete() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let database = HistoryStorage(url: url)
        let probe = makeProbe()
        var current = makeRun(probes: [probe])
        current.started = .now
        current.finished = .now
        let aged = makeRun()
        let event = NetworkEvent(date: .now, kind: .woke)
        try await database.save(current)
        try await database.save(aged)
        try await database.saveEvent(event)
        let newer = try await database.runs(.init(since: .now.addingTimeInterval(-30), profile: current.profileID))
        XCTAssertEqual(newer.map(\.id), [current.id])
        let byService = try await database.runs(.init(service: probe.serviceID, mode: .mlem))
        XCTAssertEqual(byService.map(\.id), [current.id])
        current.baseline = true
        try await database.save(current)
        let baselines = try await database.runs(.init(service: probe.serviceID, baselineOnly: true))
        XCTAssertEqual(baselines.first?.baseline, true)
        let completed = try await database.runs(.init(mode: .mlem, completeMeasurementsOnly: true))
        XCTAssertEqual(completed.map(\.id), [current.id])
        let blocked = try await database.runs(.init(mode: .speed))
        XCTAssertTrue(blocked.isEmpty)
        let reloaded = try await HistoryStorage(url: url).events()
        XCTAssertEqual(reloaded.map(\.id), [event.id])
        try await database.prune(before: .now.addingTimeInterval(-30))
        let surviving = try await database.runs()
        XCTAssertEqual(surviving.map(\.id), [current.id])
        try await database.delete(current.id)
        let removed = try await database.runs()
        XCTAssertTrue(removed.isEmpty)
        try await database.clear()
        let cleared = try await database.events()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testHTTPSCollectorWithMockStatusAndBoundedBody() async throws {
        let transport = HTTPTransport(protocolClasses: [FixtureProtocol.self])
        let url = try XCTUnwrap(URL(string: "https://example.invalid/body"))
        let reply = await transport.request(url, limit: 32, storeBody: true)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.body.count, 32)
        XCTAssertEqual(reply.failure?.kind, .responseLimit)
        XCTAssertNil(reply.metrics.total)
        let head = await transport.request(url, method: "HEAD")
        XCTAssertEqual(head.status, 200)
        XCTAssertNil(head.failure)
        XCTAssertEqual(head.receivedBytes, 0)
    }

    func testHTTPSCollectorDNSAndTLSFailures() async throws {
        let transport = HTTPTransport(protocolClasses: [FixtureProtocol.self])
        for (path, expected) in [("dns", FailureKind.dns), ("tls", FailureKind.certificate)] {
            let reply = await transport.request(try XCTUnwrap(URL(string: "https://example.invalid/" + path)))
            XCTAssertNil(reply.status)
            XCTAssertEqual(reply.failure?.kind, expected)
        }
    }

    func testHTTPSCollectorTimeoutAndCancellation() async throws {
        let transport = HTTPTransport(protocolClasses: [FixtureProtocol.self])
        let url = try XCTUnwrap(URL(string: "https://example.invalid/never"))
        let timeout = await transport.request(url, timeout: 0.2)
        XCTAssertEqual(timeout.failure?.kind, .timeout)
        let start = ContinuousClock.now
        let task = Task { await transport.request(url, timeout: 10) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let cancelled = await task.value
        XCTAssertEqual(cancelled.failure?.kind, .cancelled)
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }

    func testLocalTCPAndSystemDNSResolution() async throws {
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { connection in connection.cancel() }
        let (states, continuation) = AsyncStream<Bool>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: continuation.yield(true); continuation.finish()
            case .failed, .cancelled: continuation.yield(false); continuation.finish()
            default: break
            }
        }
        listener.start(queue: DispatchQueue(label: "MlemTestsTCP"))
        let watchdog = Task {
            try await Task.sleep(for: .seconds(5))
            continuation.finish()
        }
        defer { watchdog.cancel(); listener.cancel() }
        var started = false
        for await state in states { started = state }
        XCTAssertTrue(started)
        let port = try XCTUnwrap(listener.port)
        let check = await AddressFamilyProbe.check(host: "localhost", port: port.rawValue, version: 4, timeout: 2)
        XCTAssertEqual(check.address, "127.0.0.1")
        XCTAssertNotNil(check.dns)
        XCTAssertNotNil(check.tcp)
        XCTAssertNil(check.failure)
    }

    func testSimulatedSleepAndWakeAreRecorded() async {
        let model = AppModel(isolated: true)
        model.setMonitoring(true)
        await model.handleSleep()
        await model.handleWake()
        let events = await model.networkEvents(since: Date.distantPast, until: Date.distantFuture)
        XCTAssertEqual(events.map(\.kind), [.woke, .slept])
        XCTAssertFalse(model.running)
        await model.erase(reset: true)
    }

    func testLiveHTTPSEndpointAndBoundedSpeedContract() async throws {
        guard ProcessInfo.processInfo.environment["MLEM_LIVE_SMOKE"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_MLEM_LIVE_SMOKE=1 to run the public HTTPS smoke test.")
        }
        let transport = HTTPTransport()
        let github = await transport.request(URL(string: "https://api.github.com/")!, method: "HEAD")
        XCTAssertTrue(github.status.map { (200...399).contains($0) } ?? false)
        XCTAssertNil(github.failure)
        XCTAssertNotNil(github.metrics.httpVersion)
        XCTAssertNotNil(github.metrics.tlsVersion)

        let server = SpeedServer()
        let url = URL(string: server.download.absoluteString + "?bytes=512")!
        let down = await transport.request(url, limit: 512, cacheBust: true)
        XCTAssertNil(down.failure)
        XCTAssertEqual(down.receivedBytes, 512)
        let up = await transport.request(server.upload, method: "POST",
            body: Data(repeating: 65, count: 512), limit: 512, cacheBust: true)
        XCTAssertTrue(up.status.map { (200...299).contains($0) } ?? false)
        XCTAssertNil(up.failure)
        XCTAssertEqual(up.sentBytes, 512)

        let result = await SpeedTester(transport: transport).measure(server: .cloudflare, mib: 4, seconds: 18) { _ in }
        XCTAssertEqual(result.methodVersion, 2)
        XCTAssertNil(result.phase)
        XCTAssertNotNil(result.average(.download))
        XCTAssertNotNil(result.average(.upload))
        XCTAssertTrue(result.samples.allSatisfy { $0.duration > 0 && $0.connections == 2 })
        XCTAssertLessThanOrEqual(result.transferredBytes, 4 * SpeedBudget.bytesPerMiB + 4096)
    }

    func testLoopbackICMPCounters() async throws {
        let result = try XCTUnwrap(PacketLoss.address("127.0.0.1"))
        let echo = await PacketLoss.measure(result)
        XCTAssertEqual(echo?.transmitted, 5)
        XCTAssertEqual(echo?.received, 5)
        XCTAssertEqual(echo?.loss, 0)
    }
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "example.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path() {
        case "/never": return
        case "/dns": client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        case "/tls": client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted))
        default:
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if request.httpMethod != "HEAD" { client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 512)) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
