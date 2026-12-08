import SwiftUI

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    private var l: Localization { model.l }
    @State private var showRoutes = false
    @State private var showInactive = false
    @State private var resolverConsent = false

    var body: some View {
        WorkspacePage(section: .diagnostics, description: l("diagnostics.subtitle")) {
            HStack {
                Button(l("network.refresh")) { model.start(.mlem, snapshotOnly: true) }
                    .buttonStyle(.borderedProminent).disabled(model.running)
                StatusNote(title: l("diagnostics.routeScope"))
            }
            if let snapshot = model.snapshot {
                Card(title: l("diagnostics.system"), icon: "network") {
                    KeyValue(name: l("network.path"), value: path(snapshot))
                    KeyValue(name: l("network.wifiName"), value: snapshot.networkName ?? l("generic.na"))
                    KeyValue(name: l("network.defaultIPv4"), value: snapshot.gateway4 ?? l("generic.na"))
                    KeyValue(name: l("network.defaultIPv6"), value: snapshot.gateway6 ?? l("generic.na"))
                    KeyValue(name: l("network.dns"), value: snapshot.dns.isEmpty ? l("generic.na") : snapshot.dns.joined(separator: ", "))
                    KeyValue(name: l("network.proxy"), value: l(snapshot.systemProxy ? "generic.enabled" : "generic.disabled"))
                    if snapshot.expensive { StatusNote(title: l("network.expensive"), icon: "antenna.radiowaves.left.and.right") }
                    if snapshot.constrained { StatusNote(title: l("network.constrained"), icon: "tortoise") }
                }
                Card(title: l("diagnostics.interfaces"), icon: "point.3.connected.trianglepath.dotted") {
                    Toggle(l("diagnostics.showInactive"), isOn: $showInactive)
                    ForEach(snapshot.interfaces.filter { showInactive || $0.up }, id: \.name) { item in
                        KeyValue(name: item.name + " · " + l("interface." + item.kind.rawValue),
                            value: (item.up ? l("network.active") : l("network.inactive"))
                                + (item.mtu.map { " · MTU " + l.count($0) } ?? ""))
                        if !item.addresses.isEmpty {
                            Text(item.addresses.joined(separator: "  ·  ")).font(.caption.monospaced())
                                .textSelection(.enabled).foregroundStyle(.secondary)
                        }
                        Divider()
                    }
                }
                Card(title: l("diagnostics.routes"), icon: "arrow.triangle.branch") {
                    DisclosureGroup(l("diagnostics.showRoutes"), isExpanded: $showRoutes) {
                        if snapshot.routes.isEmpty { Text(l("generic.na")) }
                        ForEach(Array(snapshot.routes.enumerated()), id: \.offset) { _, route in
                            KeyValue(name: route.destination,
                                value: route.gateway + "  ·  " + route.interface)
                        }
                    }
                }
            }
            Card(title: l("diagnostics.integrity"), icon: "checkmark.shield") {
                ForEach(model.integrity) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: icon(item.level)).foregroundStyle(color(item.level))
                                .accessibilityHidden(true)
                            Text(l(item.key)).font(.callout.weight(.medium))
                            Spacer()
                            Text(l("confidence." + item.level.rawValue)).font(.caption).foregroundStyle(.secondary)
                        }
                        if !item.details.isEmpty {
                            Text(item.details.joined(separator: " · ")).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    Divider()
                }
                Button(l("integrity.queryDNS")) { resolverConsent = true }.disabled(model.running)
                if let observation = model.observedDNS {
                    KeyValue(name: l("metric.time"), value: l.date(observation.date))
                    if let failure = observation.failure { StatusNote(title: l.failure(failure)) }
                }
                if let failure = model.publicNetwork?.geoFailure {
                    StatusNote(title: l("network.geolocationFailed") + " · " + l.failure(failure))
                }
            }
            if let geo = model.publicNetwork?.geo {
                Card(title: l("network.geoTitle"), icon: "globe") {
                    KeyValue(name: l("network.country"), value: l.country(geo.country))
                    KeyValue(name: l("network.city"), value: geo.city ?? l("generic.na"))
                    KeyValue(name: l("network.provider"), value: geo.provider ?? l("generic.na"))
                    KeyValue(name: "ASN", value: geo.asn ?? l("generic.na"))
                    StatusNote(title: l("network.geoEstimate"))
                }
            }
            if let run = model.lastRun {
                Card(title: l("diagnostics.lastFailures"), icon: "exclamationmark.triangle") {
                    let problems = run.probes.filter { $0.failure != nil }
                    if problems.isEmpty { StatusNote(title: l("diagnostics.noFailures")) }
                    ForEach(problems.prefix(30)) { ProbeCard(probe: $0) }
                }
            }
        }
        .confirmationDialog(l("integrity.queryDNS"), isPresented: $resolverConsent) {
            Button(l("integrity.queryDNS")) { model.start(.mlem, snapshotOnly: true, resolverConsent: true) }
        } message: {
            Text(l("integrity.resolverHelp"))
        }
    }

    private func path(_ snapshot: NetworkSnapshot) -> String {
        if snapshot.connected == false { return l("network.disconnected") }
        var values: [String] = []
        if snapshot.wifi { values.append("Wi-Fi") }
        if snapshot.ethernet { values.append("Ethernet") }
        values += snapshot.activeInterfaces
        return values.isEmpty ? l("generic.na") : values.joined(separator: " · ")
    }

    private func icon(_ level: IntegrityFinding.Level) -> String {
        switch level {
        case .confirmed: "checkmark.circle"
        case .possible: "exclamationmark.triangle"
        case .unavailable: "minus.circle"
        }
    }

    private func color(_ level: IntegrityFinding.Level) -> Color {
        switch level {
        case .confirmed: Palette.accent
        case .possible: Palette.caution
        case .unavailable: .secondary
        }
    }
}
