import CoreWLAN
import Darwin
import dnssd
import Foundation
import Network
import SystemConfiguration

struct PathState: Sendable {
    var connected: Bool?
    var wifi = false
    var ethernet = false
    var expensive = false
    var constrained = false
    var activeInterfaces: [String] = []

    init() {}

    init(_ path: NWPath) {
        connected = path.status == .satisfied
        wifi = path.usesInterfaceType(.wifi)
        ethernet = path.usesInterfaceType(.wiredEthernet)
        expensive = path.isExpensive
        constrained = path.isConstrained
        activeInterfaces = path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.name).sorted()
    }
}

final class NetworkInspector: Sendable {
    static let ip4 = URL(string: "https://api.ipify.org")!
    static let ip6 = URL(string: "https://api6.ipify.org")!
    static let geo = URL(string: "https://get.geojs.io/v1/ip/geo/")!
    static let observedResolverHost = "whoami.ds.akahelp.net"

    func updates() -> AsyncStream<PathState> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield(PathState($0)) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "MlemNetworkPath"))
        }
    }

    func configurationChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let subscription = ConfigurationSubscription(continuation: continuation)
            continuation.onTermination = { _ in subscription.stop() }
            subscription.start()
        }
    }

    func snapshot(_ path: PathState) async -> NetworkSnapshot {
        await Task.detached(priority: .utility) {
            let store = SCDynamicStoreCreate(nil, "Mlem" as CFString, nil, nil)
            func value(_ key: String) -> [String: Any] {
                SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] ?? [:]
            }
            let proxy = SCDynamicStoreCopyProxies(store) as? [String: Any] ?? [:]
            let systemProxy = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
                .contains { (proxy[$0] as? NSNumber)?.boolValue == true }
            let routes = Self.routes()
            let configuredDNS = Self.systemDNS()
            return NetworkSnapshot(
                date: Date(), connected: path.connected, wifi: path.wifi, ethernet: path.ethernet,
                expensive: path.expensive, constrained: path.constrained,
                interfaces: Self.interfaces(), activeInterfaces: path.activeInterfaces,
                dns: configuredDNS.isEmpty ? (value("State:/Network/Global/DNS")["ServerAddresses"] as? [String] ?? []) : configuredDNS,
                gateway4: (value("State:/Network/Global/IPv4")["Router"] as? String)
                    ?? routes.first { $0.destination == "default" && !$0.gateway.contains(":") }?.gateway,
                gateway6: (value("State:/Network/Global/IPv6")["Router"] as? String)
                    ?? routes.first { $0.destination == "default" && $0.gateway.contains(":") }?.gateway,
                routes: routes, networkName: CWWiFiClient.shared().interface()?.ssid(), systemProxy: systemProxy
            )
        }.value
    }

    func publicNetwork(transport: HTTPTransport, geoEnabled: Bool) async -> PublicNetwork {
        async let v4 = transport.request(Self.ip4, timeout: 5, limit: 256, storeBody: true)
        async let v6 = transport.request(Self.ip6, timeout: 5, limit: 256, storeBody: true)
        let (reply4, reply6) = await (v4, v6)
        var network = PublicNetwork()
        let raw4 = String(decoding: reply4.body, as: UTF8.self).trimmed
        let raw6 = String(decoding: reply6.body, as: UTF8.self).trimmed
        if reply4.status == 200, reply4.failure == nil, let address = IPv4Address(raw4) {
            network.ipv4 = address.debugDescription
        } else {
            network.failure4 = Self.failedLookup(reply4)
        }
        if reply6.status == 200, reply6.failure == nil, let address = IPv6Address(raw6) {
            network.ipv6 = address.debugDescription
        } else {
            network.failure6 = Self.failedLookup(reply6)
        }

        if geoEnabled, !Task.isCancelled, let ip = network.ipv4 ?? network.ipv6 {
            let url = Self.geo.appendingPathComponent(ip + ".json")
            let reply = await transport.request(url, timeout: 5, limit: 8192, storeBody: true)
            if reply.status == 200, reply.failure == nil,
               let data = try? JSONDecoder().decode(GeoResponse.self, from: reply.body),
               Self.equalIP(data.ip ?? "", ip) {
                network.geo = .init(country: data.country_code, city: data.city,
                    provider: data.organization_name == "Unknown" ? nil : data.organization_name,
                    asn: data.asn.flatMap { $0 == 64512 ? nil : "AS\($0)" })
            } else {
                network.geoFailure = Self.failedLookup(reply)
            }
        }
        return network
    }

    func observedDNS() async -> ObservedDNS {
        let reply = await DNSLookup().resolve(host: Self.observedResolverHost, query: .resolverTXT, timeout: 5)
        return ObservedDNS(date: Date(), address: reply?.address, failure: reply?.failure)
    }

    static func equalIP(_ a: String, _ b: String) -> Bool {
        if let address = IPv4Address(a) { return address == IPv4Address(b) }
        if let address = IPv6Address(a) { return address == IPv6Address(b) }
        return false
    }

    private static func failedLookup(_ reply: HTTPResult) -> DiagnosticFailure {
        reply.failure ?? .init(kind: reply.status == 200 ? .unexpected : .http, domain: "HTTP", code: reply.status ?? 0)
    }

    private struct GeoResponse: Decodable {
        var ip: String?
        var country_code: String?
        var city: String?
        var organization_name: String?
        var asn: Int?
    }

    private static func interfaces() -> [InterfaceAddress] {
        let services = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let kinds = services.reduce(into: [String: InterfaceAddress.Kind]()) { types, interface in
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String? else { return }
            switch SCNetworkInterfaceGetInterfaceType(interface) as String? {
            case "IEEE80211": types[name] = .wifi
            case "Ethernet": types[name] = .ethernet
            default: break
            }
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var devices: [String: InterfaceAddress] = [:]
        var node = head
        while let current = node?.pointee {
            node = current.ifa_next
            guard let rawName = current.ifa_name, let addr = current.ifa_addr else { continue }
            let name = String(cString: rawName)
            let family = Int32(addr.pointee.sa_family)
            let flags = Int32(current.ifa_flags)
            let kind: InterfaceAddress.Kind = kinds[name]
                ?? (flags & IFF_LOOPBACK != 0 ? .loopback : flags & IFF_POINTOPOINT != 0 ? .virtual : .other)
            let previous = devices[name]
            var addresses = previous?.addresses ?? []
            if [AF_INET, AF_INET6].contains(family), let address = numericAddress(addr) { addresses.append(address) }
            let mtu = family == AF_LINK ? current.ifa_data?.assumingMemoryBound(to: if_data.self).pointee.ifi_mtu : nil
            devices[name] = InterfaceAddress(name: name, kind: kind, up: flags & IFF_UP != 0,
                mtu: mtu.flatMap { $0 > 0 ? Int($0) : nil } ?? previous?.mtu, addresses: Array(Set(addresses)).sorted())
        }
        return devices.values.sorted { $0.name < $1.name }
    }

    private static func systemDNS() -> [String] {
        let output = command("/usr/sbin/scutil", ["--dns"])
        let servers = output.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[0].hasPrefix("nameserver["), fields[1] == ":" else { return nil }
            return String(fields[2])
        }
        var seen = Set<String>()
        return servers.filter { seen.insert($0).inserted }
    }

    private static func routes() -> [RouteEntry] {
        command("/usr/sbin/netstat", ["-rn"]).split(separator: "\n").compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 4, fields[2].first == "U", fields[3] != "Netif" else { return nil }
            return RouteEntry(destination: String(fields[0]), gateway: String(fields[1]), interface: String(fields[3]))
        }.sorted { ($0.destination, $0.gateway, $0.interface) < ($1.destination, $1.gateway, $1.interface) }
    }

    private static func command(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: output, as: UTF8.self) : ""
        } catch { return "" }
    }
}

private func numericAddress(_ address: UnsafePointer<sockaddr>) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
                      nil, 0, NI_NUMERICHOST) == 0 else { return nil }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

private final class DNSLookup: @unchecked Sendable {
    struct Value: Sendable {
        let address: String?
        let duration: Double?
        let failure: DiagnosticFailure?
    }

    private let queue = DispatchQueue(label: "MlemDNS")
    private var reference: DNSServiceRef?
    private let start = Date()
    private var continuation: AsyncStream<Value>.Continuation?
    private var isFinished = false

    enum Query: Sendable { case family(ipv6: Bool), resolverTXT }

    func resolve(host: String, query: Query, timeout: Double) async -> Value? {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { _ in
            self.queue.async { self.finish(nil) }
        }
        queue.async {
            guard !self.isFinished else { return }
            self.continuation = continuation
            let context = Unmanaged.passUnretained(self).toOpaque()
            var status: DNSServiceErrorType
            switch query {
            case .family(let ipv6):
                let proto = ipv6 ? kDNSServiceProtocol_IPv6 : kDNSServiceProtocol_IPv4
                status = DNSServiceGetAddrInfo(&self.reference, 0, 0, UInt32(proto), host, { _, flags, _, error, _, address, _, context in
                    guard let context else { return }
                    let lookup = Unmanaged<DNSLookup>.fromOpaque(context).takeUnretainedValue()
                    let result = address.flatMap { numericAddress($0) }
                    if error != 0 {
                        lookup.queue.async { lookup.finishFailure(Int(error)) }
                    } else if flags & UInt32(kDNSServiceFlagsAdd) != 0, let result {
                        lookup.queue.async { lookup.finishSuccess(result) }
                    }
                }, context)
            case .resolverTXT:
                status = DNSServiceQueryRecord(&self.reference, 0, 0, host, UInt16(kDNSServiceType_TXT),
                    UInt16(kDNSServiceClass_IN), { _, flags, _, error, _, _, _, count, bytes, _, context in
                        guard let context else { return }
                        let lookup = Unmanaged<DNSLookup>.fromOpaque(context).takeUnretainedValue()
                        if error != 0 {
                            lookup.queue.async { lookup.finishFailure(Int(error)) }
                        } else if flags & UInt32(kDNSServiceFlagsAdd) != 0, let bytes,
                                  let address = DNSLookup.resolverAddress(Data(bytes: bytes, count: Int(count))) {
                            lookup.queue.async { lookup.finishSuccess(address) }
                        }
                    }, context)
            }
            if status == 0, let reference = self.reference { status = DNSServiceSetDispatchQueue(reference, self.queue) }
            if status != 0 { self.finishFailure(Int(status)) }
        }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finishFailure(Int(kDNSServiceErr_Timeout)) }
        for await value in stream { return value }
        return nil
    }

    static func resolverAddress(_ data: Data) -> String? {
        var fields: [String] = []
        var cursor = 0
        while cursor < data.count {
            let length = Int(data[cursor])
            cursor += 1
            guard cursor + length <= data.count else { return nil }
            fields.append(String(decoding: data[cursor..<(cursor + length)], as: UTF8.self))
            cursor += length
        }
        guard fields.first == "ns", fields.count == 2,
              IPv4Address(fields[1]) != nil || IPv6Address(fields[1]) != nil else { return nil }
        return fields[1]
    }

    private func finishSuccess(_ address: String) {
        finish(Value(address: address, duration: Date().timeIntervalSince(start) * 1000, failure: nil))
    }

    private func finishFailure(_ code: Int) {
        let kind: FailureKind = switch code {
        case Int(kDNSServiceErr_Timeout): .dnsTimeout
        case Int(kDNSServiceErr_NoSuchRecord), Int(kDNSServiceErr_NoSuchName): .noAddress
        default: .dns
        }
        finish(Value(address: nil, duration: nil, failure: .init(kind: kind, domain: "DNSService", code: code)))
    }

    private func finish(_ value: Value?) {
        guard !isFinished else { return }
        isFinished = true
        if let reference { DNSServiceRefDeallocate(reference) }
        reference = nil
        if let value { continuation?.yield(value) }
        continuation?.finish()
        continuation = nil
    }
}

enum AddressFamilyProbe {
    static func check(host: String, port: UInt16, version: Int, timeout: Double) async -> FamilyCheck {
        let started = Date()
        let resolved: DNSLookup.Value?
        if (version == 4 && IPv4Address(host) != nil) || (version == 6 && IPv6Address(host) != nil) {
            resolved = .init(address: host, duration: nil, failure: nil)
        } else {
            resolved = await DNSLookup().resolve(host: host, query: .family(ipv6: version == 6), timeout: timeout)
        }
        var check = FamilyCheck(version: version, dns: resolved?.duration, address: resolved?.address,
                                failure: resolved?.failure)
        guard !Task.isCancelled, let address = resolved?.address, let port = NWEndpoint.Port(rawValue: port) else {
            return check
        }
        let remaining = max(0.1, timeout - Date().timeIntervalSince(started))
        let (values, continuation) = AsyncStream<Result<Double, DiagnosticFailure>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = version == 4 ? .v4 : .v6
        let connection = NWConnection(host: .init(address), port: port, using: parameters)
        let clock = ContinuousClock()
        let beginning = clock.now
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let duration = beginning.duration(to: clock.now).components
                continuation.yield(.success(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15))
                continuation.finish()
            case .failed(let error), .waiting(let error):
                let failure: DiagnosticFailure = switch error {
                case .posix(let code): DiagnosticEngine.posix(Int(code.rawValue))
                case .dns(let code): .init(kind: .dns, domain: "DNSService", code: Int(code))
                case .wifiAware(let code): .init(kind: .tcp, domain: "WiFiAware", code: Int(code))
                case .tls(let code): .init(kind: .tls, domain: NSOSStatusErrorDomain, code: Int(code))
                @unknown default: .init(kind: .tcp, domain: "NWConnection", code: 0)
                }
                continuation.yield(.failure(failure))
                continuation.finish()
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "MlemTCP"))
        let watchdog = Task {
            try await Task.sleep(for: .seconds(remaining))
            continuation.yield(.failure(DiagnosticEngine.posix(Int(ETIMEDOUT))))
            continuation.finish()
        }
        defer {
            watchdog.cancel()
            connection.cancel()
        }
        for await result in values {
            switch result {
            case .success(let ms): check.tcp = ms
            case .failure(let failure): check.failure = failure
            }
        }
        return check
    }
}

private final class ConfigurationSubscription: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MlemSystemConfiguration")
    private let continuation: AsyncStream<Void>.Continuation
    private var store: SCDynamicStore?

    init(continuation: AsyncStream<Void>.Continuation) {
        self.continuation = continuation
    }

    func start() {
        queue.async {
            var context = SCDynamicStoreContext(version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            guard let store = SCDynamicStoreCreate(nil, "Mlem" as CFString, { _, _, pointer in
                guard let pointer else { return }
                let subscription = Unmanaged<ConfigurationSubscription>.fromOpaque(pointer).takeUnretainedValue()
                subscription.continuation.yield(())
            }, &context) else {
                self.continuation.finish()
                return
            }
            let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6",
                "State:/Network/Global/DNS", "State:/Network/Global/Proxies"]
            let patterns = ["State:/Network/Service/[^/]+/(DNS|IPv4|IPv6|Proxies)",
                "State:/Network/Interface/[^/]+/(AirPort|Link|IPv4|IPv6)"]
            guard SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray),
                  SCDynamicStoreSetDispatchQueue(store, self.queue) else {
                self.continuation.finish()
                return
            }
            self.store = store
        }
    }

    func stop() {
        queue.async {
            if let store = self.store { SCDynamicStoreSetDispatchQueue(store, nil) }
            self.store = nil
        }
    }
}
