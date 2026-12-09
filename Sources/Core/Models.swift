import Foundation
import Network

enum AppLanguage: String, Codable, CaseIterable {
    case system, en, ru
}

enum Appearance: String, Codable, CaseIterable {
    case system, light, dark
}

enum TestMode: String, Codable, CaseIterable, Identifiable {
    case mlem, blep, derp, speed
    var id: Self { self }
    var name: String { rawValue.capitalized }
}

enum ServiceState: String, Codable, CaseIterable {
    case ready, partial, down, untested, checking
}

enum InputError: Error, Equatable {
    case invalidURL, invalidCatalog, duplicateName, invalidValue, invalidSpeedServer
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension URL {
    var isDiagnosticHTTPS: Bool {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https"
            && components.host?.isEmpty == false
            && components.user == nil && components.password == nil && components.fragment == nil
            && (components.port.map { (1...65535).contains($0) } ?? true)
    }
}

struct Endpoint: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var url: URL
    var expected = [200, 204, 301, 302, 307, 308]
    var timeout = 8.0
    var method = HTTPMethod.head
    var followRedirects = false

    enum HTTPMethod: String, Codable, CaseIterable, Sendable {
        case head = "HEAD", get = "GET"
    }

    var isValid: Bool {
        url.isDiagnosticHTTPS && (1...30).contains(timeout)
            && !expected.isEmpty && expected.allSatisfy((100...599).contains)
    }
}

struct Service: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var category: String
    var enabled = true
    var endpoints: [Endpoint]
}

struct Catalog: Codable, Sendable {
    var version = 1
    var services: [Service]

    static let retiredServiceIDs: Set<UUID> = Set([
        "63D497A5-7EC7-52B9-BD0A-E2CBF5A8EC1F",
        "E524C6DC-E780-586B-95B6-B1A40B96E6D5",
        "E7CCC7F8-E8D9-598D-9826-DB60218D0DE6",
        "5CBAEBB5-D4BD-59D9-96EE-AAF7E63BFE3E"
    ].compactMap(UUID.init(uuidString:)))

    func removingRetiredServices() -> Self {
        var catalog = self
        catalog.services.removeAll { Self.retiredServiceIDs.contains($0.id) }
        return catalog
    }

    func validated() throws -> Self {
        guard version == 1, services.count <= 250,
              Set(services.map(\.id)).count == services.count,
              services.allSatisfy({
                  !$0.name.trimmed.isEmpty && $0.name.count <= 100
                      && !$0.category.trimmed.isEmpty && $0.category.count <= 100
                      && (1...8).contains($0.endpoints.count)
                      && $0.endpoints.allSatisfy(\.isValid)
              }) else { throw InputError.invalidCatalog }
        let endpoints = services.flatMap(\.endpoints)
        guard Set(endpoints.map(\.id)).count == endpoints.count else { throw InputError.invalidCatalog }
        return self
    }

    static func bundled(in bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "ServiceCatalog", withExtension: "json") else {
            throw InputError.invalidCatalog
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)).validated()
    }
}

struct Proxy: Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case http, https, socks
    }

    var kind: Kind
    var host: String
    var port: UInt16

    var isValid: Bool {
        !host.isEmpty && port > 0 && !host.contains(where: {
            $0.isWhitespace || $0.isNewline || "/@?#".contains($0)
        })
    }
}

struct Profile: Codable, Identifiable, Sendable {
    static let systemID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    var id = UUID()
    var name = ""
    var notes = ""
    var expectedIPv4 = ""
    var expectedIPv6 = ""
    var expectedCountry = ""
    var expectedDNS: [String] = []
    var expectedInterfaces: [String] = []
    var proxy: Proxy?
    var catalog: Catalog?
    var monitor = MonitorOptions()

    func removingRetiredServices() -> Self {
        var profile = self
        profile.catalog = catalog?.removingRetiredServices()
        let previous = monitor.serviceIDs
        profile.monitor.serviceIDs.subtract(Catalog.retiredServiceIDs)
        if !previous.isEmpty && profile.monitor.serviceIDs.isEmpty {
            profile.monitor.enabled = false
        }
        return profile
    }

    var usesDefaultName: Bool { id == Self.systemID && name.isEmpty }

    var isValid: Bool {
        (usesDefaultName || (!name.trimmed.isEmpty && name.count <= 100))
            && (expectedIPv4.isEmpty || IPv4Address(expectedIPv4) != nil)
            && (expectedIPv6.isEmpty || IPv6Address(expectedIPv6) != nil)
            && (expectedCountry.isEmpty || Locale.Region.isoRegions.contains(Locale.Region(expectedCountry)))
            && expectedDNS.allSatisfy { IPv4Address($0) != nil || IPv6Address($0) != nil }
            && (proxy?.isValid ?? true)
    }
}

struct Credentials: Codable, Sendable {
    let username: String
    let password: String
}

struct MonitorOptions: Codable, Sendable {
    var enabled = false
    var intervalMinutes = 5
    var mode: TestMode = .mlem
    var serviceIDs: Set<UUID> = []
    var latencyThreshold = 500.0
    var notifications = false
}

struct SpeedServer: Codable, Hashable, Sendable {
    enum Format: String, Codable, CaseIterable {
        case bytes, libreSpeed
    }

    var name = "Cloudflare"
    var download = URL(string: "https://speed.cloudflare.com/__down")!
    var upload = URL(string: "https://speed.cloudflare.com/__up")!
    var echoTarget: String?
    var format: Format?

    static let cloudflare = Self()
    static let cloudflareH3 = Self(name: "Cloudflare h3", download: URL(string: "https://h3.speed.cloudflare.com/__down")!,
        upload: URL(string: "https://h3.speed.cloudflare.com/__up")!)

    static func libreSpeed(name: String, base: URL, echoTarget: String?) -> Self? {
        guard base.isDiagnosticHTTPS, base.query() == nil else { return nil }
        return Self(name: name, download: base.appendingPathComponent("garbage.php"),
            upload: base.appendingPathComponent("empty.php"), echoTarget: echoTarget, format: .libreSpeed)
    }

    var isValid: Bool {
        !name.trimmed.isEmpty && download.isDiagnosticHTTPS && upload.isDiagnosticHTTPS
            && (echoTarget == nil || echoTarget.flatMap(PacketLoss.address) != nil)
    }

    func downloadURL(bytes: Int) -> URL {
        query(download, name: format == .libreSpeed ? "ckSize" : "bytes",
              value: format == .libreSpeed ? bytes / SpeedBudget.bytesPerMiB : bytes)
    }

    var latencyURL: URL { format == .libreSpeed ? upload : downloadURL(bytes: 0) }

    func uploadURL(bytes: Int) -> URL {
        guard format != .libreSpeed, upload.path() == "/__up",
              let host = upload.host(), host.hasSuffix(".speed.cloudflare.com") || host == "speed.cloudflare.com"
        else { return upload }
        return query(upload, name: "bytes", value: bytes)
    }

    func connection(_ index: Int) -> Self {
        guard self == .cloudflare, (0..<4).contains(index) else { return self }
        var lane = self
        let host = "https://t\(index).speed.cloudflare.com"
        lane.download = URL(string: host + "/__down")!
        lane.upload = URL(string: host + "/__up")!
        return lane
    }

    private func query(_ url: URL, name: String, value: Int) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let existing = (components.queryItems ?? []).filter { $0.name != name }
        components.queryItems = existing + [URLQueryItem(name: name, value: String(value))]
        return components.url ?? url
    }
}

enum SpeedBudget: String, CaseIterable, Identifiable {
    case quick, standard, fast, custom

    static let bytesPerMiB = 1_048_576
    static let supportedMiB = 4...1024
    static let supportedSeconds = 8...60
    var id: Self { self }

    var limits: (mib: Int, seconds: Int)? {
        switch self {
        case .quick: (32, 18)
        case .standard: (256, 30)
        case .fast: (1024, 45)
        case .custom: nil
        }
    }

    static func selection(mib: Int, seconds: Int) -> Self {
        allCases.first { $0.limits?.mib == mib && $0.limits?.seconds == seconds } ?? .custom
    }
}

struct Preferences: Codable {
    var language: AppLanguage = .en
    var appearance: Appearance = .system
    var externalIP = false
    var geolocation = false
    var retainDays = 30
    var recognizeProfile = false
    var onboarding = true
    var derpMinutes = 15
    var derpIntervalSeconds = 30
    var speedServer = SpeedServer()
    var alternateSpeedServer: SpeedServer?
    var speedMiB = 256
    var speedSeconds = 30
    var speedDefaultsUpdated: Bool?
    var activeProfileID = Profile.systemID
}

struct InterfaceAddress: Codable, Hashable, Sendable {
    let name: String
    let kind: Kind
    let up: Bool
    let mtu: Int?
    let addresses: [String]

    enum Kind: String, Codable, Sendable { case wifi, ethernet, loopback, virtual, other }
}

struct RouteEntry: Codable, Hashable, Sendable {
    let destination: String
    let gateway: String
    let interface: String
}

struct NetworkSnapshot: Codable, Equatable, Sendable {
    let date: Date
    var connected: Bool?
    var wifi = false
    var ethernet = false
    var expensive = false
    var constrained = false
    var interfaces: [InterfaceAddress] = []
    var activeInterfaces: [String] = []
    var dns: [String] = []
    var gateway4: String?
    var gateway6: String?
    var routes: [RouteEntry] = []
    var networkName: String?
    var systemProxy = false

    func matchesConfiguration(_ other: Self) -> Bool {
        connected == other.connected && wifi == other.wifi && ethernet == other.ethernet
            && expensive == other.expensive && constrained == other.constrained
            && interfaces == other.interfaces && dns == other.dns && gateway4 == other.gateway4
            && gateway6 == other.gateway6 && networkName == other.networkName
            && activeInterfaces == other.activeInterfaces && routes == other.routes && systemProxy == other.systemProxy
    }
}

struct ObservedDNS: Codable, Equatable, Sendable {
    let date: Date
    let address: String?
    let failure: DiagnosticFailure?
}

struct PublicNetwork: Codable, Equatable, Sendable {
    var ipv4: String?
    var ipv6: String?
    var geo: Geo?
    var failure4: DiagnosticFailure?
    var failure6: DiagnosticFailure?
    var geoFailure: DiagnosticFailure?

    struct Geo: Codable, Equatable, Sendable {
        var country: String?
        var city: String?
        var provider: String?
        var asn: String?
    }
}

enum FailureKind: String, Codable, Sendable {
    case dns, dnsTimeout, noAddress, tcp, tcpTimeout, refused, reset, tls,
         certificate, http, timeout, networkUnreachable, hostUnreachable,
         unexpected, redirects, offline, responseLimit, cancelled, other
}

struct DiagnosticFailure: Error, Codable, Equatable, Sendable {
    var kind: FailureKind
    var domain: String
    var code: Int
    var systemMessage: String?
}

struct HTTPMetrics: Codable, Equatable, Sendable {
    var dns: Double?
    var tcp: Double?
    var tls: Double?
    var ttfb: Double?
    var total: Double?
    var httpVersion: String?
    var tlsVersion: String?
    var remoteIP: String?
    var bytes: Int?
    var reused = false
    var cached = false
    var proxied = false
    var redirected = 0
    var truncated: Bool?
}

struct FamilyCheck: Codable, Sendable {
    var version: Int
    var dns: Double?
    var address: String?
    var tcp: Double?
    var failure: DiagnosticFailure?
}

struct Probe: Codable, Identifiable, Sendable {
    var id = UUID()
    var date: Date
    var serviceID: UUID
    var serviceName: String
    var endpointID: UUID
    var url: URL
    var method: Endpoint.HTTPMethod
    var expectedCodes: [Int]
    var timeout: Double
    var followsRedirects: Bool
    var state: ServiceState
    var statusCode: Int?
    var metrics: HTTPMetrics
    var failure: DiagnosticFailure?
    var families: [FamilyCheck] = []
    var round: Int?
}

struct ThroughputSample: Codable, Identifiable, Sendable {
    var id = UUID()
    var direction: Direction
    var connections: Int?
    var elapsed: Double
    var duration: Double
    var bytes: Int
    var mbps: Double { Double(bytes) * 8 / duration / 1_000_000 }

    enum Direction: String, Codable, CaseIterable, Sendable { case download, upload }
}

struct SpeedResult: Codable, Sendable {
    var server: SpeedServer
    var plannedMiB: Int
    var limitSeconds: Int
    var samples: [ThroughputSample]
    var idle: [Double]
    var loaded: [Double]
    var transferredBytes: Int
    var duration: Double
    var failures: [DiagnosticFailure]
    var echo: EchoResult?
    var methodVersion: Int?
    var phase: Phase?
    var loadDownload: [Double]?
    var loadUpload: [Double]?
    var transportProtocols: [String]?

    enum Phase: String, Codable, Sendable { case latency, download, upload }

    func measuredSeconds(_ direction: ThroughputSample.Direction) -> Double {
        samples.filter { $0.direction == direction }.reduce(0) { $0 + $1.duration }
    }

    func isBrief(_ direction: ThroughputSample.Direction) -> Bool {
        methodVersion == 2 && average(direction) != nil && measuredSeconds(direction) < 2
    }

    func average(_ direction: ThroughputSample.Direction) -> Double? {
        let matching = samples.filter { $0.direction == direction }
        let time = matching.reduce(0) { $0 + $1.duration }
        guard time > 0 else { return nil }
        return Double(matching.reduce(0) { $0 + $1.bytes }) * 8 / time / 1_000_000
    }

    func peak(_ direction: ThroughputSample.Direction) -> Double? {
        samples.filter { $0.direction == direction }.map(\.mbps).max()
    }

    func stability(_ direction: ThroughputSample.Direction) -> Double? {
        let rates = samples.filter { $0.direction == direction }.map(\.mbps)
        guard rates.count >= 2, let mean = Statistics(rates).mean, mean > 0 else { return nil }
        let variance = rates.reduce(0) { $0 + pow($1 - mean, 2) } / Double(rates.count)
        return sqrt(variance) / mean
    }
}

struct Statistics: Sendable {
    let values: [Double]
    init(_ values: [Double]) { self.values = values }
    var mean: Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
    var min: Double? { values.min() }
    var max: Double? { values.max() }
    var median: Double? { percentile(0.5) }
    var p95: Double? { percentile(0.95) }
    var jitter: Double? {
        Statistics(zip(values, values.dropFirst()).map { abs($1 - $0) }).mean
    }

    private func percentile(_ fraction: Double) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        let position = Double(sorted.count - 1) * fraction
        let lower = Int(position.rounded(.down))
        let upper = Int(position.rounded(.up))
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
}

struct ServiceSummary {
    var probes: [Probe]
    var state: ServiceState {
        guard !probes.isEmpty else { return .untested }
        if probes.allSatisfy({ $0.state == .ready }) { return .ready }
        if probes.allSatisfy({ $0.state == .down }) { return .down }
        return .partial
    }
    var ready: Int { probes.count { $0.state == .ready } }
    var failed: Int { probes.count { $0.state == .down } }
    var partial: Int { probes.count { $0.state == .partial } }
    var success: Double? { probes.isEmpty ? nil : Double(ready) / Double(probes.count) }
    var jitter: Double? {
        let series = Dictionary(grouping: probes, by: \.endpointID).values.flatMap { group in
            let times = group.sorted { $0.date < $1.date }.filter { $0.statusCode != nil }.compactMap { $0.metrics.total }
            return zip(times, times.dropFirst()).map { abs($1 - $0) }
        }
        return Statistics(series).mean
    }

    var latency: Statistics {
        Statistics(probes.sorted { $0.date < $1.date }.filter { $0.statusCode != nil }.compactMap { $0.metrics.total })
    }
}

struct NetworkEvent: Codable, Identifiable, Sendable {
    var id = UUID()
    var date: Date
    var kind: Kind
    var serviceID: UUID?
    var serviceName: String?
    var profileID: UUID?
    enum Kind: String, Codable, Sendable {
        case configuration, ipChanged, wentDown, recovered, slow, normalLatency, slept, woke
    }
}

struct Run: Codable, Identifiable, Sendable {
    var id = UUID()
    var started: Date
    var finished: Date
    var mode: TestMode
    var profileID: UUID
    var profileName: String
    var automatic = false
    var cancelled = false
    var baseline = false
    var snapshot: NetworkSnapshot?
    var publicNetwork: PublicNetwork?
    var observedDNS: ObservedDNS?
    var probes: [Probe] = []
    var speed: SpeedResult?
    var events: [NetworkEvent] = []
}
