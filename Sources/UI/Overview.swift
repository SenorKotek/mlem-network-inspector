import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Binding var section: AppSection
    @Binding var speedPrompt: TestMode?
    private var l: Localization { model.l }

    var body: some View {
        WorkspacePage(section: .overview) {
            hero
            modes
            stats
            if let run = model.liveRun, run.mode == .derp { RunTimeline(probes: run.probes) }
            HStack(alignment: .top, spacing: 14) {
                activity
                lastSpeed
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 9) {
                    let connected = model.snapshot?.connected
                    Label(l(connected == true ? "network.connected" :
                        connected == false ? "network.disconnected" : "network.detecting"),
                        systemImage: connected == false ? "network.slash" : "network")
                        .font(.system(size: 24, weight: .semibold))
                    Text(l.profile(model.profile)).font(.callout).foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Button {
                    model.start(.mlem, snapshotOnly: true)
                } label: {
                    Label(l("network.refresh"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .tint(.white).foregroundStyle(.white)
                .disabled(model.running)
            }
            Divider().overlay(.white.opacity(0.18))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 18, alignment: .leading)], spacing: 16) {
                heroValue("network.publicIPv4", model.publicNetwork?.ipv4)
                heroValue("network.publicIPv6", model.publicNetwork?.ipv6)
                heroValue("network.region", model.publicNetwork?.geo?.mapRegion(l))
                heroValue("network.provider", model.publicNetwork?.geo?.provider)
            }
        }
        .padding(22)
        .foregroundStyle(.white)
        .background {
            RoundedRectangle(cornerRadius: 16).fill(LinearGradient(
                colors: [Palette.graphite, Color(red: 0.18, green: 0.21, blue: 0.45)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private func heroValue(_ key: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(l(key)).font(.caption).foregroundStyle(.white.opacity(0.67))
            Text(value ?? l("generic.na")).font(.system(.callout, design: .monospaced).weight(.medium))
                .textSelection(.enabled).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private var modes: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 11)], spacing: 11) {
            mode(.mlem, symbol: "bolt.fill") { model.start(.mlem) }
            mode(.blep, symbol: "waveform.path.ecg") { speedPrompt = .blep }
            mode(.derp, symbol: "timer") { model.start(.derp) }
        }
    }

    private func mode(_ mode: TestMode, symbol: String, onClick: @escaping () -> Void) -> some View {
        Button(action: onClick) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 27)
                    .foregroundStyle(mode == .mlem ? .white : Palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.name).font(.headline)
                    Text(l("mode." + mode.rawValue)).font(.caption)
                        .foregroundStyle(mode == .mlem ? .white.opacity(0.83) : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").font(.caption.weight(.medium)).accessibilityHidden(true)
            }
            .padding(12)
            .foregroundStyle(mode == .mlem ? .white : .primary)
            .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
            .background(mode == .mlem ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.background),
                in: .rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.085))
            }
        }
        .buttonStyle(.plain)
        .disabled(model.running)
        .accessibilityIdentifier("run-" + mode.rawValue)
    }

    private var stats: some View {
        let run = model.liveRun?.probes.isEmpty == false ? model.liveRun : model.lastRun
        let counts = Dictionary(grouping: run?.probes ?? [], by: \.serviceID).mapValues { ServiceSummary(probes: $0).state }
        let healthy = counts.values.count { $0 == .ready }
        let summary = ServiceSummary(probes: run?.probes ?? [])
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
            MetricTile(name: l("overview.serviceHealth"), value: counts.isEmpty ? l("generic.na") : "\(healthy) / \(counts.count)",
                hint: l.services(model.catalog.services.count(where: \.enabled)), icon: "checkmark.shield")
            MetricTile(name: l("metric.median"), value: l.ms(summary.latency.median), icon: "clock")
            MetricTile(name: l("metric.success"), value: l.percent(summary.success), icon: "chart.bar")
            MetricTile(name: l("metric.jitter"), value: l.ms(summary.jitter), icon: "waveform")
        }
    }

    private var activity: some View {
        let points = model.runs.filter { $0.profileID == model.profile.id && !$0.cancelled }.prefix(16).reversed().compactMap { run in
            ServiceSummary(probes: run.probes).latency.median.map { ChartPoint(time: run.started, value: $0) }
        }
        return Card(title: l("overview.latencyHistory"), icon: "chart.xyaxis.line") {
            TimeChart(points: points, name: l("metric.median"), units: l("unit.ms"))
            Button(l("menu.results")) { section = .history }.buttonStyle(.link)
        }
    }

    private var lastSpeed: some View {
        let result = model.latestSpeed
        return Card(title: l("overview.lastSpeed"), icon: "speedometer") {
            KeyValue(name: l("speed.download"), value: l.rate(result?.average(.download)))
            KeyValue(name: l("speed.upload"), value: l.rate(result?.average(.upload)))
            KeyValue(name: l("speed.server"), value: result?.server.name ?? l("generic.na"))
            Button(l("section.speed")) { section = .speed }.buttonStyle(.link)
        }
        .frame(minWidth: 170)
    }
}

private extension PublicNetwork.Geo {
    func mapRegion(_ l: Localization) -> String {
        [city, country.map { l.country($0) }].compactMap { $0 }.joined(separator: ", ")
    }
}
