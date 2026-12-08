import Charts
import SwiftUI

struct ComparisonView: View {
    @Environment(AppModel.self) private var model
    @State private var range = DateRange()
    @State private var mode = TestMode.mlem
    @State private var selection: Set<UUID> = []
    @State private var reference = Reference.latest
    @State private var candidates: [Run] = []
    @State private var isLoading = true
    private var l: Localization { model.l }

    enum Reference: String, CaseIterable { case latest, baseline, prior }

    struct Query: Hashable {
        var range: DateRange
        var mode: TestMode
        var selection: Set<UUID>
        var reference: Reference
        var lastRun: UUID?
        var baseline: [UUID]
    }

    private struct Result: Identifiable {
        let run: Run
        let stats: ServiceSummary
        var id: UUID { run.id }
    }

    private var choices: [(id: UUID, name: String)] {
        let known = Set(model.profiles.map(\.id))
        let archived = Dictionary(grouping: model.runs.filter { !known.contains($0.profileID) }, by: \.profileID)
        return model.profiles.map { ($0.id, l.profile($0)) } + archived.compactMap { id, runs in
            runs.first.map { (id, name($0)) }
        }
    }

    var body: some View {
        WorkspacePage(section: .comparison, description: l("compare.subtitle")) {
            Card(title: l("compare.filters"), icon: "slider.horizontal.3") {
                RangeFields(range: $range)
                Picker(l("compare.reference"), selection: $reference) {
                    ForEach(Reference.allCases, id: \.self) { Text(l("compare." + $0.rawValue)).tag($0) }
                }
                Picker(l("monitor.mode"), selection: $mode) {
                    ForEach(TestMode.allCases) { mode in
                        Text(mode == .speed ? l("section.speed") : mode.name).tag(mode)
                    }
                }
                if reference == .latest {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading) {
                        ForEach(choices, id: \.id) { profile in
                            Toggle(profile.name, isOn: Binding(get: { selection.contains(profile.id) }, set: {
                                if $0 { selection.insert(profile.id) } else { selection.remove(profile.id) }
                            }))
                        }
                    }
                } else {
                    Picker(l("profile.active"), selection: Binding(
                        get: { selection.first(where: { $0 == model.profile.id }) ?? selection.first ?? model.profile.id },
                        set: { selection = [$0] })) {
                            ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
                        }
                }
            }
            if isLoading {
                ProgressView().accessibilityLabel(l("history.loading"))
            } else if candidates.count < 2 {
                Card(title: l("compare.results"), icon: "chart.bar.xaxis") {
                    StatusNote(title: l(reference == .latest ? "compare.chooseTwo" :
                        reference == .baseline ? "compare.needBaseline" : "compare.needPrior"))
                }
            } else {
                results
                serviceTable
            }
        }
        .onAppear { if selection.isEmpty { selection = Set(model.profiles.map(\.id)) } }
        .onChange(of: reference) { _, value in
            if value != .latest { selection = [model.profile.id] }
            else if selection.count < 2 { selection = Set(model.profiles.map(\.id)) }
        }
        .task(id: Query(range: range, mode: mode, selection: selection, reference: reference,
            lastRun: model.runs.first?.id, baseline: model.runs.filter(\.baseline).map(\.id))) { await load() }
    }

    private func load() async {
        isLoading = true
        let ids = choices.map(\.id).filter { selection.contains($0) }
        var result: [Run] = []
        for id in ids {
            let recent = await model.history(.init(since: range.start, until: range.end, profile: id,
                mode: mode, limit: 3))
                .filter { !$0.cancelled && (mode == .speed ? $0.speed != nil : !$0.probes.isEmpty) }
            guard !Task.isCancelled else { return }
            if reference == .latest {
                if let first = recent.first { result.append(first) }
            } else if reference == .prior {
                if recent.count >= 2 { result = Array(recent.prefix(2).reversed()) }
            } else if let current = recent.first {
                let older = await model.history(.init(since: range.start, until: min(current.started, range.end), profile: id,
                    mode: mode, baselineOnly: true, limit: 1))
                if let baseline = older.first { result = [baseline, current] }
            }
        }
        guard !Task.isCancelled else { return }
        candidates = result
        isLoading = false
    }

    private var comparable: [Result] {
        zip(candidates, ComparisonEngine.comparableProbes(candidates.map(\.probes))).map {
            Result(run: $0, stats: ServiceSummary(probes: $1))
        }
    }

    private var results: some View {
        let items = comparable
        let speedComparable = ComparisonEngine.comparableSpeed(items.map { $0.run.speed })
        let first = items.first
        return VStack(spacing: 14) {
            Card(title: l("compare.results"), icon: "chart.bar.xaxis") {
                StatusNote(title: l("compare.conditions"))
                if items.allSatisfy({ $0.stats.probes.isEmpty }) && mode != .speed {
                    StatusNote(title: l("compare.noOverlap"), icon: "exclamationmark.triangle")
                }
                if mode != .speed && items.contains(where: { $0.stats.probes.count < $0.run.probes.count }) {
                    StatusNote(title: l("compare.filtered"))
                }
                if items.contains(where: { $0.run.speed != nil }) && !speedComparable {
                    StatusNote(title: l("compare.speedMismatch"))
                }
                if mode != .speed {
                    bars(title: l("metric.median"), unit: l("unit.ms"),
                        values: items.map { ($0.run, $0.stats.latency.median) })
                } else {
                    bars(title: l("speed.download"), unit: l("unit.mbps"),
                        values: items.map { ($0.run, $0.run.speed?.average(.download)) })
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 216), spacing: 12)], spacing: 12) {
                ForEach(items) { item in
                    Card(title: name(item.run)) {
                        Text(l.date(item.run.started)).foregroundStyle(.secondary).font(.caption)
                        if item.run.baseline { Label(l("compare.baseline"), systemImage: "flag.fill").font(.caption) }
                        if mode != .speed {
                            relative(l("metric.success"), current: item.stats.success, reference: first?.stats.success,
                                showDelta: item.id != first?.id, lower: false, format: l.percent)
                            relative(l("metric.median"), current: item.stats.latency.median, reference: first?.stats.latency.median,
                                showDelta: item.id != first?.id, lower: true, format: l.ms)
                            relative(l("metric.jitter"), current: item.stats.jitter, reference: first?.stats.jitter,
                                showDelta: item.id != first?.id, lower: true, format: l.ms)
                            relative("P95", current: item.stats.latency.p95, reference: first?.stats.latency.p95,
                                showDelta: item.id != first?.id, lower: true, format: l.ms)
                            KeyValue(name: l("metric.samples"), value: l.count(item.stats.probes.count))
                        }
                        if let speed = item.run.speed {
                            Divider()
                            relative(l("speed.download"), current: speed.average(.download),
                                reference: first?.run.speed?.average(.download),
                                showDelta: speedComparable && item.id != first?.id, lower: false, format: l.rate)
                            relative(l("speed.upload"), current: speed.average(.upload),
                                reference: first?.run.speed?.average(.upload),
                                showDelta: speedComparable && item.id != first?.id, lower: false, format: l.rate)
                            KeyValue(name: l("speed.server"), value: speed.server.name)
                        }
                        Divider()
                        KeyValue(name: l("network.publicIPv4"), value: item.run.publicNetwork?.ipv4 ?? l("generic.na"))
                        KeyValue(name: l("network.publicIPv6"), value: item.run.publicNetwork?.ipv6 ?? l("generic.na"))
                        KeyValue(name: l("network.country"), value: l.country(item.run.publicNetwork?.geo?.country))
                        KeyValue(name: l("network.provider"), value: item.run.publicNetwork?.geo?.provider ?? l("generic.na"))
                        KeyValue(name: l("network.dns"), value: item.run.snapshot?.dns.joined(separator: ", ") ?? l("generic.na"))
                    }
                }
            }
        }
    }

    private func bars(title: String, unit: String, values: [(Run, Double?)]) -> some View {
        let points = values.enumerated().compactMap { index, item in
            item.1.map { (index, l.count(index + 1) + ". " + name(item.0), $0) }
        }
        return Chart(points, id: \.0) { item in
            BarMark(x: .value(title, item.2), y: .value(l("section.profiles"), item.1))
                .foregroundStyle(Palette.accent.gradient)
        }
        .chartXAxisLabel(unit)
        .frame(height: Double(max(2, points.count) * 29 + 32))
        .accessibilityLabel(title)
    }

    @ViewBuilder private var serviceTable: some View {
        let items = comparable
        let common = items.map { result in Dictionary(grouping: result.stats.probes, by: normalizedIdentifier) }
        let keys = common.first?.keys.sorted { $0.url.absoluteString < $1.url.absoluteString } ?? []
        if !keys.isEmpty {
            Card(title: l("compare.endpoints"), icon: "point.3.connected.trianglepath.dotted") {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 10) {
                        GridRow {
                            Text(l("generic.endpoint")).font(.headline)
                            ForEach(items) { Text(name($0.run)).font(.headline).frame(minWidth: 120, alignment: .leading) }
                        }
                        Divider()
                        ForEach(keys, id: \.self) { signature in
                            GridRow {
                                let reference = ServiceSummary(probes: common.first?[signature] ?? [])
                                VStack(alignment: .leading) {
                                    Text(reference.probes.first?.serviceName ?? l("generic.endpoint")).font(.callout)
                                    Text(signature.method.rawValue + " · " + (signature.url.host() ?? signature.url.absoluteString))
                                        .font(.caption).foregroundStyle(.secondary)
                                }.help(signature.url.absoluteString)
                                ForEach(Array(common.enumerated()), id: \.offset) { index, probes in
                                    let summary = ServiceSummary(probes: probes[signature] ?? [])
                                    VStack(alignment: .leading, spacing: 4) {
                                        StatusLabel(state: summary.state)
                                        relative(l("metric.median"), current: summary.latency.median, reference: reference.latency.median,
                                            showDelta: index > 0, lower: true, format: l.ms)
                                    }
                                    .frame(minWidth: 120, alignment: .leading)
                                }
                            }
                            Divider()
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private func normalizedIdentifier(_ probe: Probe) -> ComparisonEngine.Signature {
        .init(url: probe.url, method: probe.method, expectedCodes: probe.expectedCodes,
            timeout: probe.timeout, followsRedirects: probe.followsRedirects)
    }

    private func name(_ run: Run) -> String {
        run.profileName.isEmpty ? l("profile.system") : run.profileName
    }

    @ViewBuilder private func relative(_ name: String, current: Double?, reference: Double?, showDelta: Bool, lower: Bool,
                                       format: (Double?) -> String) -> some View {
        if let current, let reference, showDelta, abs(current - reference) > 0.0001 {
            let better = lower ? current < reference : current > reference
            KeyValue(name: name, value: format(current))
            Label(format(abs(current - reference)), systemImage: current > reference ? "arrow.up" : "arrow.down")
                .font(.caption.weight(.medium)).foregroundStyle(better ? Palette.ok : Palette.bad)
                .accessibilityLabel(l(better ? "compare.improved" : "compare.worsened") + " " + format(abs(current - reference)))
        } else {
            KeyValue(name: name, value: format(current))
        }
    }
}
