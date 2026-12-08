import Foundation

enum ExportFormat: String, CaseIterable, Identifiable {
    case json, csv, txt
    var id: Self { self }
}

enum ExportManager {
    struct Envelope: Encodable {
        let schemaVersion = 1
        let redacted: Bool
        let runs: [Run]
        let events: [NetworkEvent]
    }

    static func encode(_ runs: [Run], events: [NetworkEvent], format: ExportFormat, redacted: Bool,
                       localization: Localization) throws -> Data {
        if format == .txt {
            return Data(report(runs, events: events, redacted: redacted, localization: localization).utf8)
        }
        if redacted {
            let data = Redacted(runs, events: events)
            return format == .json ? try json(data) : Data(csv(data.rows).utf8)
        }
        if format == .json { return try json(Envelope(redacted: false, runs: runs, events: events)) }
        let rows = runs.flatMap { run in
            probeRows(run, profile: run.profileName, includeEndpoint: true)
                 + speedRows(run, profile: run.profileName, includeServer: true)
                 + [snapshotRow(run)]
                 + run.events.map { eventRow($0, runID: run.id.uuidString, profile: run.profileName, includeName: true) }
        } + events.map { eventRow($0, includeName: true) }
        return Data(csv(rows).utf8)
    }

    static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private struct Redacted: Encodable {
        let schemaVersion = 1
        let redacted = true
        let runs: [AnonymousRun]
        let events: [AnonymousEvent]

        init(_ runs: [Run], events: [NetworkEvent]) {
            self.runs = runs.map(AnonymousRun.init)
            self.events = events.map(AnonymousEvent.init)
        }

        var rows: [[String]] {
            runs.flatMap { run in
                run.probes.map {
                    columns("probe", run.date, "", "", run.mode.rawValue, "", "", $0.state.rawValue,
                        $0.status, $0.dns, $0.tcp, $0.tls, $0.ttfb, $0.total, http: $0.http, tls: $0.tlsVersion,
                        byteCount: $0.bytes, failure: $0.failure)
                } + run.speed.map { sample in
                    columns("speed", run.date, "", "", run.mode.rawValue, "", "", sample.direction.rawValue,
                         byteCount: sample.bytes, mbps: sample.mbps, duration: sample.duration)
                } + run.events.map { columns("event", $0.date, "", "", run.mode.rawValue, "", "", $0.kind.rawValue) }
            } + events.map { columns("event", $0.date, "", "", "", "", "", $0.kind.rawValue) }
        }
    }

    private struct AnonymousRun: Encodable {
        let date: Date
        let mode: TestMode
        let cancelled: Bool
        let online: Bool?
        let probes: [AnonymousProbe]
        let speed: [ThroughputSample]
        let idle: [Double]?
        let loaded: [Double]?
        let events: [AnonymousEvent]

        init(_ run: Run) {
            date = run.started
            mode = run.mode
            cancelled = run.cancelled
            online = run.snapshot?.connected
            probes = run.probes.map(AnonymousProbe.init)
            speed = run.speed?.samples ?? []
            idle = run.speed?.idle
            loaded = run.speed?.loaded
            events = run.events.map(AnonymousEvent.init)
        }
    }

    private struct AnonymousProbe: Encodable {
        let state: ServiceState
        let status: Int?
        let dns: Double?
        let tcp: Double?
        let tls: Double?
        let ttfb: Double?
        let total: Double?
        let http: String?
        let tlsVersion: String?
        let bytes: Int?
        let failure: FailureKind?

        init(_ probe: Probe) {
            state = probe.state
            status = probe.statusCode
            dns = probe.metrics.dns
            tcp = probe.metrics.tcp
            tls = probe.metrics.tls
            ttfb = probe.metrics.ttfb
            total = probe.metrics.total
            http = probe.metrics.httpVersion
            tlsVersion = probe.metrics.tlsVersion
            bytes = probe.metrics.bytes
            failure = probe.failure?.kind
        }
    }

    private struct AnonymousEvent: Encodable {
        let date: Date
        let kind: NetworkEvent.Kind
        init(_ event: NetworkEvent) { date = event.date; kind = event.kind }
    }

    private static func probeRows(_ run: Run, profile: String, includeEndpoint: Bool) -> [[String]] {
        run.probes.map {
            columns("probe", $0.date, run.id.uuidString, profile, run.mode.rawValue, $0.serviceName,
                includeEndpoint ? $0.url.absoluteString : "", $0.state.rawValue, $0.statusCode, $0.metrics.dns,
                $0.metrics.tcp, $0.metrics.tls, $0.metrics.ttfb, $0.metrics.total, http: $0.metrics.httpVersion,
                tls: $0.metrics.tlsVersion, byteCount: $0.metrics.bytes, failure: $0.failure?.kind,
                detail: $0.metrics.remoteIP, errorDomain: $0.failure?.domain, errorCode: $0.failure?.code)
        }
    }

    private static func speedRows(_ run: Run, profile: String, includeServer: Bool) -> [[String]] {
        guard let speed = run.speed else { return [] }
        return speed.samples.map {
            columns("speed", run.started, run.id.uuidString, profile, run.mode.rawValue, includeServer ? speed.server.name : "",
                includeServer ? ($0.direction == .download ? speed.server.download : speed.server.upload).absoluteString : "",
                $0.direction.rawValue, byteCount: $0.bytes, mbps: $0.mbps, duration: $0.duration)
        }
    }

    private static func snapshotRow(_ run: Run) -> [String] {
        let status = run.snapshot?.connected.map { $0 ? "online" : "offline" } ?? ""
        return columns("snapshot", run.started, run.id.uuidString, run.profileName, run.mode.rawValue, "", "", status,
            detail: [run.publicNetwork?.ipv4, run.publicNetwork?.ipv6].compactMap { $0 }.joined(separator: " "))
    }

    private static func eventRow(_ event: NetworkEvent, runID: String = "", profile: String = "", includeName: Bool) -> [String] {
        columns("event", event.date, runID, profile, "", includeName ? event.serviceName ?? "" : "", "", event.kind.rawValue)
    }

    private static func columns(_ kind: String, _ date: Date, _ id: String, _ profile: String, _ mode: String,
                                _ service: String, _ endpoint: String, _ status: String, _ code: Int? = nil,
                                _ dns: Double? = nil, _ tcp: Double? = nil, _ tlsMS: Double? = nil,
                                _ ttfb: Double? = nil, _ total: Double? = nil, http: String? = nil, tls: String? = nil,
                                byteCount: Int? = nil, failure: FailureKind? = nil, mbps: Double? = nil,
                                duration: Double? = nil, detail: String? = nil, errorDomain: String? = nil,
                                errorCode: Int? = nil) -> [String] {
        func string<T: LosslessStringConvertible>(_ value: T?) -> String { value.map { String($0) } ?? "" }
        return [kind, date.ISO8601Format(), id, profile, mode, service, endpoint, status, string(code), string(dns),
                string(tcp), string(tlsMS), string(ttfb), string(total), http ?? "", tls ?? "", string(byteCount),
                failure?.rawValue ?? "", string(mbps), string(duration), detail ?? "", errorDomain ?? "", string(errorCode)]
    }

    private static func csv(_ rows: [[String]]) -> String {
        let headers = ["type", "timestamp", "run_id", "profile", "mode", "service", "endpoint", "status", "http_status",
            "dns_ms", "tcp_ms", "tls_ms", "ttfb_ms", "elapsed_ms", "http_version", "tls_version", "bytes",
            "failure", "mbps", "duration_s", "detail", "error_domain", "error_code"]
        return ([headers] + rows).map { row in
            row.enumerated().map { index, value in
                var safe = value
                if [3, 5, 6, 14, 15, 20, 21].contains(index),
                   let first = value.drop(while: \.isWhitespace).first, "=+-@".contains(first) { safe = "'" + value }
                return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: ",")
        }.joined(separator: "\r\n") + "\r\n"
    }

    private static func report(_ runs: [Run], events: [NetworkEvent], redacted: Bool,
                               localization l: Localization) -> String {
        var lines = [l("report.title"), l(redacted ? "report.redacted" : "report.local"), ""]
        for run in runs {
            lines += ["\(l.date(run.started)) · \(run.mode == .speed ? l("section.speed") : run.mode.name)"
                + (redacted ? "" : " · " + (run.profileName.isEmpty ? l("profile.system") : run.profileName)),
                l("metric.samples") + "  " + l.count(run.probes.count)]
            if run.cancelled { lines.append(l("run.cancelled")) }
            if !redacted, let snapshot = run.snapshot {
                lines.append(l("network.dns") + "  " + snapshot.dns.joined(separator: ", "))
            }
            if !redacted, let network = run.publicNetwork {
                lines.append("IPv4  " + (network.ipv4 ?? l("generic.na")) + " · IPv6  " + (network.ipv6 ?? l("generic.na")))
            }
            for probe in run.probes {
                let name = redacted ? l("generic.endpoint") : "\(probe.serviceName) · \(probe.url.absoluteString)"
                lines.append("\(name) · \(l("state." + probe.state.rawValue)) · \(l.ms(probe.metrics.total))"
                    + (probe.statusCode.map { " · HTTP \($0)" } ?? ""))
                lines.append("  DNS \(l.ms(probe.metrics.dns)) · TCP \(l.ms(probe.metrics.tcp)) · TLS \(l.ms(probe.metrics.tls)) · TTFB \(l.ms(probe.metrics.ttfb))")
                if let failure = probe.failure { lines.append("  " + l.failure(failure, diagnosticCode: !redacted)) }
                for family in probe.families {
                    lines.append("  IPv\(family.version) · DNS \(l.ms(family.dns)) · TCP \(l.ms(family.tcp))"
                        + (family.failure.map { " · " + l.failure($0, diagnosticCode: !redacted) } ?? ""))
                }
            }
            if let speed = run.speed {
                if !redacted { lines.append(l("speed.server") + "  " + speed.server.name) }
                for direction in ThroughputSample.Direction.allCases {
                    lines.append(l("speed." + direction.rawValue) + "  " + l.rate(speed.average(direction)))
                }
                lines.append(l("speed.unloaded") + "  " + l.ms(Statistics(speed.idle).median))
                lines.append(l("speed.loaded") + "  " + l.ms(Statistics(speed.loaded).median))
                lines.append(l("speed.packetLoss") + "  " + l.percent(speed.echo?.loss))
                if !redacted, let target = speed.echo?.target {
                    lines.append(l("speed.echoTarget") + "  " + target)
                }
            }
            for event in run.events { lines.append(l.date(event.date) + " · " + l("event." + event.kind.rawValue)) }
            lines.append("")
        }
        for event in events {
            lines.append(l.date(event.date) + " · " + l("event." + event.kind.rawValue)
                + (redacted ? "" : event.serviceName.map { " · " + $0 } ?? ""))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
