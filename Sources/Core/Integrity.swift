import Foundation
import Network

struct IntegrityFinding: Identifiable {
    let key: String
    let level: Level
    let details: [String]
    var id: String { key }
    enum Level: String { case confirmed, possible, unavailable }
}

enum ConnectionIntegrity {
    static func findings(snapshot: NetworkSnapshot?, publicNetwork: PublicNetwork?, profile: Profile?,
                         previous: PublicNetwork?, detectsPublicIP: Bool, observedDNS: ObservedDNS? = nil) -> [IntegrityFinding] {
        var result: [IntegrityFinding] = []
        func add(_ key: String, _ level: IntegrityFinding.Level, _ details: [String] = []) {
            result.append(.init(key: key, level: level, details: details))
        }
        if let snapshot {
            if let connected = snapshot.connected {
                add(connected ? "integrity.routeAvailable" : "integrity.noRoute", .confirmed)
            }
            add("integrity.configuredDNS", snapshot.dns.isEmpty ? .unavailable : .confirmed, snapshot.dns)
            if let profile, !profile.expectedDNS.isEmpty, !snapshot.dns.isEmpty {
                let missing = profile.expectedDNS.filter { item in
                    !snapshot.dns.contains { NetworkInspector.equalIP(item, $0.components(separatedBy: "%")[0]) }
                }
                add(missing.isEmpty ? "integrity.dnsMatched" : "integrity.dnsMismatch", .confirmed, missing)
            }
            if let profile, !profile.expectedInterfaces.isEmpty {
                let unexpected = snapshot.interfaces.filter { $0.up && !$0.addresses.isEmpty && $0.kind != .loopback
                    && !profile.expectedInterfaces.contains($0.name) }.map(\.name)
                let missing = profile.expectedInterfaces.filter { name in
                    !snapshot.interfaces.contains { $0.name == name && $0.up && !$0.addresses.isEmpty }
                }
                if !unexpected.isEmpty { add("integrity.unexpectedInterfaces", .confirmed, unexpected) }
                if !missing.isEmpty { add("integrity.missingInterfaces", .confirmed, missing) }
                if unexpected.isEmpty && missing.isEmpty { add("integrity.interfacesMatched", .confirmed) }
            }
            let nonstandard = snapshot.interfaces.filter { $0.up && $0.kind != .loopback && !$0.addresses.isEmpty
                && ($0.mtu ?? 1500) < ($0.addresses.contains { $0.contains(":") } ? 1280 : 576) }
            if !nonstandard.isEmpty {
                add("integrity.mtu", .possible, nonstandard.compactMap { iface in iface.mtu.map { "\(iface.name) · \($0)" } })
            }
            if snapshot.connected == true && snapshot.gateway4 == nil && snapshot.gateway6 == nil {
                add("integrity.routing", .possible)
            }
        }
        if let observedDNS, let address = observedDNS.address {
            add("integrity.resolverObserved", .confirmed, [address])
        } else {
            add("integrity.observedDNS", .unavailable)
        }
        guard detectsPublicIP else {
            add("integrity.ipDisabled", .unavailable)
            return result
        }
        for (ver, address, error, expected, last) in [
            ("4", publicNetwork?.ipv4, publicNetwork?.failure4, profile?.expectedIPv4, previous?.ipv4),
            ("6", publicNetwork?.ipv6, publicNetwork?.failure6, profile?.expectedIPv6, previous?.ipv6)
        ] {
            if let address {
                add("integrity.ip\(ver)", .confirmed, [address])
                if let expected, !expected.isEmpty {
                    add("integrity.ip\(ver)." + (NetworkInspector.equalIP(address, expected) ? "matched" : "mismatch"),
                        .confirmed, [expected])
                }
                if let last, !NetworkInspector.equalIP(address, last) {
                    add("integrity.ip\(ver).changed", .confirmed, [last, address])
                }
            } else {
                add("integrity.ip\(ver)Unavailable", error == nil ? .unavailable : .possible,
                    error.map { ["\($0.domain) \($0.code)"] } ?? [])
            }
        }
        if let expected = profile?.expectedCountry, !expected.isEmpty {
            if let country = publicNetwork?.geo?.country {
                add(country == expected ? "integrity.regionMatched" : "integrity.regionMismatch", .possible, [country, expected])
            } else {
                add("integrity.regionUnavailable", .unavailable, [expected])
            }
        }
        return result
    }

    static func recognize(_ profiles: [Profile], snapshot: NetworkSnapshot?, network: PublicNetwork?,
                          current: Profile) -> Profile? {
        let matches = profiles.filter { profile in
            // Explicit transport identity can't be inferred from system-wide observations.
            guard profile.proxy == current.proxy else { return false }
            var observations: [Bool] = []
            if !profile.expectedIPv4.isEmpty {
                observations.append(network?.ipv4.map { NetworkInspector.equalIP($0, profile.expectedIPv4) } == true)
            }
            if !profile.expectedIPv6.isEmpty {
                observations.append(network?.ipv6.map { NetworkInspector.equalIP($0, profile.expectedIPv6) } == true)
            }
            if !profile.expectedCountry.isEmpty { observations.append(network?.geo?.country == profile.expectedCountry) }
            if !profile.expectedDNS.isEmpty {
                observations.append(profile.expectedDNS.allSatisfy { expected in
                    snapshot?.dns.contains { NetworkInspector.equalIP($0.components(separatedBy: "%")[0], expected) } == true
                })
            }
            if !profile.expectedInterfaces.isEmpty {
                observations.append(profile.expectedInterfaces.allSatisfy { expected in
                    snapshot?.interfaces.contains { $0.name == expected && $0.up && !$0.addresses.isEmpty } == true
                })
            }
            return !observations.isEmpty && observations.allSatisfy { $0 }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

enum ComparisonEngine {
    struct Signature: Hashable {
        var url: URL
        var method: Endpoint.HTTPMethod
        var expectedCodes: [Int]
        var timeout: Double
        var followsRedirects: Bool
    }

    static func comparableProbes(_ groups: [[Probe]]) -> [[Probe]] {
        guard let first = groups.first else { return [] }
        func signature(_ probe: Probe) -> Signature {
            Signature(url: probe.url, method: probe.method, expectedCodes: probe.expectedCodes,
                timeout: probe.timeout, followsRedirects: probe.followsRedirects)
        }
        let common = groups.dropFirst().reduce(Set(first.map(signature))) { matches, probes in
            matches.intersection(probes.map(signature))
        }
        return groups.map { probes in probes.filter { common.contains(signature($0)) } }
    }

    static func comparableSpeed(_ results: [SpeedResult?]) -> Bool {
        guard let first = results.first ?? nil else { return false }
        return results.allSatisfy { item in
            guard let item, item.server.download == first.server.download, item.server.upload == first.server.upload,
                  item.server.format == first.server.format, item.methodVersion == first.methodVersion,
                  item.plannedMiB == first.plannedMiB, item.limitSeconds == first.limitSeconds else { return false }
            if item.methodVersion == 2 {
                return item.transportProtocols == first.transportProtocols
                    && ThroughputSample.Direction.allCases.allSatisfy {
                        item.measuredSeconds($0) >= 2 && first.measuredSeconds($0) >= 2
                    }
            }
            return item.samples.map(\.bytes) == first.samples.map(\.bytes)
        }
    }
}
