import Foundation
import XCTest
@testable import MlemNetworkInspector

final class CoreTests: XCTestCase {
    func testBuiltInCatalogAndValidation() throws {
        let catalog = try Catalog.bundled()
        XCTAssertEqual(catalog.services.count, 39)
        XCTAssertTrue(Set(catalog.services.map(\.id)).isDisjoint(with: Catalog.retiredServiceIDs))
        XCTAssertEqual(Set(catalog.services.map(\.category)), Set(["ai", "social", "media", "games", "dev", "regional"]))
        XCTAssertTrue(catalog.services.contains { $0.endpoints.count > 1 })
        XCTAssertTrue(catalog.services.allSatisfy(\.enabled))
        var invalid = catalog
        invalid.services[0].endpoints[0].url = try XCTUnwrap(URL(string: "https://user:password@example.invalid"))
        XCTAssertThrowsError(try invalid.validated())
        invalid = catalog
        invalid.services[0].endpoints[0].expected = [600]
        XCTAssertThrowsError(try invalid.validated())
        invalid = catalog
        invalid.services.append(invalid.services[0])
        XCTAssertThrowsError(try invalid.validated())
    }

    func testCatalogUpgradeDropsOnlyRetiredEntriesAndPreservesMonitorIntent() throws {
        let catalog = try Catalog.bundled()
        let retiredID = try XCTUnwrap(Catalog.retiredServiceIDs.first)
        let retained = try XCTUnwrap(catalog.services.first)
        var renamed = retained
        renamed.id = retiredID
        renamed.name = "Renamed retired entry"
        let legacy = Catalog(services: [renamed, retained])

        var profile = Profile(name: "Fixture profile", catalog: legacy)
        profile.monitor.enabled = true
        profile.monitor.serviceIDs = [retiredID, retained.id]
        let migrated = profile.removingRetiredServices()
        XCTAssertEqual(migrated.catalog?.services.map(\.id), [retained.id])
        XCTAssertEqual(migrated.monitor.serviceIDs, [retained.id])
        XCTAssertTrue(migrated.monitor.enabled)

        profile.monitor.serviceIDs = [retiredID]
        let removed = profile.removingRetiredServices()
        XCTAssertTrue(removed.monitor.serviceIDs.isEmpty)
        XCTAssertFalse(removed.monitor.enabled)
    }

    func testSpeedProtocolsUseTheDocumentedParametersAndMeasureSharedTime() throws {
        let server = try XCTUnwrap(SpeedServer.libreSpeed(name: "Fixture",
            base: URL(string: "https://example.invalid/backend/")!, echoTarget: nil))
        XCTAssertEqual(server.downloadURL(bytes: 3 * SpeedBudget.bytesPerMiB).absoluteString,
            "https://example.invalid/backend/garbage.php?ckSize=3")
        XCTAssertEqual(server.latencyURL.absoluteString, "https://example.invalid/backend/empty.php")
        XCTAssertEqual(server.uploadURL(bytes: 512), server.latencyURL)

        let lane = SpeedServer.cloudflare.connection(1)
        XCTAssertEqual(lane.uploadURL(bytes: 512).absoluteString, "https://t1.speed.cloudflare.com/__up?bytes=512")
        XCTAssertEqual(SpeedBudget.selection(mib: 256, seconds: 30), .standard)
        XCTAssertEqual(SpeedBudget.selection(mib: 128, seconds: 25), .custom)

        let start = Date(timeIntervalSince1970: 100)
        let window = SpeedTester.combinedWindow([
            DateInterval(start: start, duration: 1.5),
            DateInterval(start: start.addingTimeInterval(0.5), duration: 1.5),
        ])
        XCTAssertEqual(window?.duration, 2)
        XCTAssertNil(SpeedTester.combinedWindow([]))
    }

    func testSummariesDistinguishIncompleteAndFailedChecks() {
        let stats = Statistics([5, 15, 25, 100])
        XCTAssertEqual(stats.min, 5)
        XCTAssertEqual(stats.max, 100)
        XCTAssertEqual(stats.mean, 36.25)
        XCTAssertEqual(stats.median, 20)
        XCTAssertEqual(stats.p95 ?? 0, 88.75, accuracy: 0.0001)
        XCTAssertEqual(stats.jitter ?? 0, 95.0 / 3, accuracy: 0.0001)
        XCTAssertNil(Statistics([]).median)
        XCTAssertNil(Statistics([5]).jitter)
        XCTAssertEqual(ServiceSummary(probes: []).state, .untested)
        XCTAssertEqual(ServiceSummary(probes: [makeProbe(state: .partial)]).state, .partial)
        XCTAssertEqual(ServiceSummary(probes: [makeProbe(state: .ready), makeProbe(state: .down)]).success, 0.5)
    }

    func testDiagnosticClassificationKeepsSystemCode() {
        let cases: [(NSError, FailureKind)] = [
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost), .dns),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed), .tls),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted), .certificate),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorHTTPTooManyRedirects), .redirects),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut), .timeout),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet), .offline),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNREFUSED)), .refused),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET)), .reset),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(ENETUNREACH)), .networkUnreachable),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(EHOSTUNREACH)), .hostUnreachable),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT)), .tcpTimeout)
        ]
        for (error, kind) in cases {
            let failure = DiagnosticEngine.classify(error)
            XCTAssertEqual(failure.kind, kind)
            XCTAssertEqual(failure.code, error.code)
            XCTAssertEqual(failure.domain, error.domain)
        }
        let wrapped = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET))])
        XCTAssertEqual(DiagnosticEngine.classify(wrapped).kind, .reset)
    }

    func testHTTPRestrictionsAreReachable() {
        for code in [401, 403, 429, 500] {
            let outcome = DiagnosticEngine.outcome(HTTPResult(status: code), expected: [200])
            XCTAssertEqual(outcome.0, .partial)
            XCTAssertEqual(outcome.1?.code, code)
        }
        XCTAssertEqual(DiagnosticEngine.outcome(HTTPResult(status: 403), expected: [403]).0, .ready)
        XCTAssertEqual(DiagnosticEngine.outcome(HTTPResult(status: 302), expected: [200]).1?.kind, .unexpected)
    }

    func testProfileRecognitionUsesObservedFieldsAndUniqueMatch() {
        let system = Profile(id: Profile.systemID)
        var profile = Profile(name: "Test", expectedIPv6: "2001:0db8::1", expectedDNS: ["192.0.2.1"])
        var snapshot = NetworkSnapshot(date: .now, connected: true)
        snapshot.dns = ["192.0.2.1"]
        let network = PublicNetwork(ipv6: "2001:db8:0:0::1")
        XCTAssertEqual(ConnectionIntegrity.recognize([system, profile], snapshot: snapshot, network: network,
            current: system)?.id, profile.id)
        var duplicate = profile
        duplicate.id = UUID()
        XCTAssertNil(ConnectionIntegrity.recognize([profile, duplicate], snapshot: snapshot, network: network, current: system))
        profile.proxy = Proxy(kind: .socks, host: "localhost", port: 1080)
        XCTAssertNil(ConnectionIntegrity.recognize([profile], snapshot: snapshot, network: network, current: system))
        XCTAssertNil(ConnectionIntegrity.recognize([system], snapshot: snapshot, network: network, current: system))
    }

    func testIntegritySeparatesSnapshotFromInferences() {
        var before = NetworkSnapshot(date: .now, connected: true)
        before.interfaces = [InterfaceAddress(name: "en0", kind: .wifi, up: true, mtu: 1200, addresses: ["2001:db8::1"])]
        var after = before
        after.connected = false
        XCTAssertFalse(before.matchesConfiguration(after))
        after.connected = true
        after = NetworkSnapshot(date: before.date.addingTimeInterval(30), connected: true, interfaces: before.interfaces)
        XCTAssertTrue(before.matchesConfiguration(after))
        let profile = Profile(name: "Test", expectedIPv4: "192.0.2.1", expectedInterfaces: ["en1"])
        let findings = ConnectionIntegrity.findings(snapshot: before, publicNetwork: PublicNetwork(ipv4: "192.0.2.2"),
            profile: profile, previous: PublicNetwork(ipv4: "192.0.2.3"), detectsPublicIP: true)
        let levels = Dictionary(uniqueKeysWithValues: findings.map { ($0.key, $0.level) })
        XCTAssertEqual(levels["integrity.ip4.mismatch"], .confirmed)
        XCTAssertEqual(levels["integrity.ip4.changed"], .confirmed)
        XCTAssertEqual(levels["integrity.missingInterfaces"], .confirmed)
        XCTAssertEqual(levels["integrity.mtu"], .possible)
        XCTAssertEqual(levels["integrity.observedDNS"], .unavailable)
    }

    func testComparisonRequiresEquivalentEndpointsAndSpeedRuns() {
        let base = makeProbe()
        var changed = base
        changed.timeout *= 2
        XCTAssertEqual(ComparisonEngine.comparableProbes([[base], [changed]]).map(\.count), [0, 0])
        XCTAssertEqual(ComparisonEngine.comparableProbes([[base], [base, changed]]).map(\.count), [1, 1])
        let first = SpeedResult(server: SpeedServer(), plannedMiB: 4, limitSeconds: 8, samples: [], idle: [], loaded: [],
            transferredBytes: 0, duration: 0, failures: [])
        var second = first
        second.plannedMiB = 8
        XCTAssertTrue(ComparisonEngine.comparableSpeed([first, first]))
        XCTAssertFalse(ComparisonEngine.comparableSpeed([first, second]))
        XCTAssertFalse(ComparisonEngine.comparableSpeed([first, nil]))
    }

    func testExportAndRedactionInBothLanguages() throws {
        let probe = makeProbe()
        var run = makeRun(probes: [probe])
        run.profileName = "=1234"
        run.publicNetwork = .init(ipv4: "192.0.2.15")
        run.observedDNS = .init(date: .now, address: "192.0.2.16", failure: nil)
        let localized = Localization(.ru)
        for format in ExportFormat.allCases {
            let data = try ExportManager.encode([run], events: [], format: format, redacted: true, localization: localized)
            let output = String(decoding: data, as: UTF8.self)
            for privateValue in ["192.0.2.15", "192.0.2.16", "192.0.2.19", "example.invalid", "Тестовый сервис", "=1234"] {
                XCTAssertFalse(output.contains(privateValue), "\(format): \(privateValue)")
            }
        }
        let en = try ExportManager.encode([run], events: [], format: .json, redacted: false, localization: .init(.en))
        let ru = try ExportManager.encode([run], events: [], format: .json, redacted: false, localization: localized)
        XCTAssertEqual(en, ru)
        let full = String(decoding: en, as: UTF8.self)
        XCTAssertTrue(full.contains("192.0.2.15"))
        XCTAssertTrue(full.contains("Тестовый сервис"))
        let csv = try ExportManager.encode([run], events: [], format: .csv, redacted: false, localization: .init(.en))
        XCTAssertTrue(String(decoding: csv, as: UTF8.self).contains("'=1234"))
    }

    func testLocalizationUsesSelectedBundleAndPluralForms() {
        let en = Localization(.en)
        let ru = Localization(.ru)
        XCTAssertEqual(en("section.settings"), "Settings")
        XCTAssertEqual(ru("section.settings"), "Настройки")
        XCTAssertEqual(Localization(.system, preferredLanguages: ["ru-RU"]).code, "ru")
        XCTAssertEqual(Localization(.system, preferredLanguages: ["de-DE"]).code, "en")
        XCTAssertEqual(en.services(1), "1 service")
        XCTAssertEqual(en.services(2), "2 services")
        XCTAssertEqual(ru.services(1), "1 сервис")
        XCTAssertEqual(ru.services(2), "2 сервиса")
        XCTAssertEqual(ru.services(5), "5 сервисов")
        XCTAssertTrue(ru.ms(10.5).contains("10,5"))
        XCTAssertTrue(en.ms(10.5).contains("10.5"))
        XCTAssertNotEqual(en.date(Date(timeIntervalSince1970: 0)), ru.date(Date(timeIntervalSince1970: 0)))
    }

    func testEchoParsingAndTargetValidation() {
        let result = PacketLoss.parse("5 packets transmitted, 4 packets received, 20.0% packet loss", target: "192.0.2.1")
        XCTAssertEqual(result?.loss, 0.2)
        XCTAssertEqual(PacketLoss.parse("5 packets transmitted, 0 received, 100.0% packet loss", target: "::1")?.loss, 1)
        XCTAssertNil(PacketLoss.parse("6 packets transmitted, 0 received,", target: "::1"))
        XCTAssertNil(PacketLoss.address("224.0.0.1"))
        XCTAssertNil(PacketLoss.address("ff02::1"))
        XCTAssertNil(PacketLoss.address("--flood"))
    }
}

func makeProbe(state: ServiceState = .ready) -> Probe {
    Probe(date: .now, serviceID: UUID(), serviceName: "Тестовый сервис", endpointID: UUID(),
        url: URL(string: "https://example.invalid/fixture")!, method: .head, expectedCodes: [200],
        timeout: 5, followsRedirects: false, state: state, statusCode: state == .down ? nil : 200,
        metrics: .init(total: 30, remoteIP: "192.0.2.19"))
}

func makeRun(probes: [Probe] = []) -> Run {
    Run(started: Date(timeIntervalSince1970: 100), finished: Date(timeIntervalSince1970: 101),
        mode: .mlem, profileID: Profile.systemID, profileName: "System", probes: probes)
}
