import SwiftUI
import UniformTypeIdentifiers

@MainActor
func saveFile(_ data: Data, name: String, format: ExportFormat, model: AppModel) throws {
    let panel = NSSavePanel()
    let contentType: UTType = switch format {
    case .csv: .commaSeparatedText
    case .json: .json
    case .txt: .plainText
    }
    panel.allowedContentTypes = [contentType]
    panel.nameFieldStringValue = name
    panel.prompt = model.l("generic.export")
    panel.canCreateDirectories = true
    panel.begin { response in
        guard response == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) }
        catch { model.report(error, key: "error.export") }
    }
}

struct DateRange: Hashable {
    var from = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
    var through = Date.now

    var start: Date { Calendar.current.startOfDay(for: from) }
    var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: through)) ?? through }
}

struct RangeFields: View {
    @Environment(AppModel.self) private var model
    @Binding var range: DateRange

    var body: some View {
        let l = model.l
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { from; through }
            VStack(alignment: .leading) { from; through }
        }
        .onChange(of: range.from) { _, value in
            if value > range.through { range.through = value }
        }
        .onChange(of: range.through) { _, value in
            if value < range.from { range.from = value }
        }
        .accessibilityLabel(l("history.period"))
    }

    private var from: some View {
        DatePicker(model.l("history.from"), selection: $range.from, displayedComponents: .date).fixedSize()
    }

    private var through: some View {
        DatePicker(model.l("history.to"), selection: $range.through, displayedComponents: .date).fixedSize()
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var range = DateRange()
    @State private var profile: UUID?
    @State private var service: UUID?
    @State private var runs: [Run] = []
    @State private var events: [NetworkEvent] = []
    @State private var selected: Run?
    @State private var removing: Run?
    @State private var offset = 0
    @State private var loaded = false
    @State private var exporting = false
    @State private var redacted = true
    @State private var format = ExportFormat.json
    @State private var revision = 0
    private var l: Localization { model.l }
    private let pageSize = 100

    struct Query: Hashable {
        var range: DateRange
        var profile: UUID?
        var service: UUID?
        var offset: Int
        var revision: Int
        var lastRun: UUID?
        var lastEvent: UUID?
    }

    private var profiles: [Profile] {
        let known = Set(model.profiles.map(\.id))
        let archived = Dictionary(grouping: model.runs.filter { !known.contains($0.profileID) }, by: \.profileID)
        return model.profiles + archived.compactMap { id, runs in runs.first.map { Profile(id: id, name: $0.profileName) } }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        WorkspacePage(section: .history) {
            if let selected {
                HistoryRunDetail(run: selected, serviceFilter: service) { self.selected = nil }
            } else {
                historyContents
            }
        }
        .id(selected?.id)
        .task(id: Query(range: range, profile: profile, service: service, offset: offset,
            revision: revision, lastRun: model.runs.first?.id, lastEvent: model.events.first?.id)) {
                let found = await model.history(.init(since: range.start, until: range.end, profile: profile,
                    service: service, limit: pageSize, offset: offset))
                let responses = await model.networkEvents(since: range.start, until: range.end)
                guard !Task.isCancelled else { return }
                runs = found
                events = responses
                loaded = true
            }
        .onChange(of: range) { _, _ in offset = 0 }
        .onChange(of: profile) { _, _ in offset = 0 }
        .onChange(of: service) { _, _ in offset = 0 }
        .sheet(isPresented: $exporting) { exportSheet }
        .confirmationDialog(l("history.removeConfirm"), isPresented: Binding(get: { removing != nil },
            set: { if !$0 { removing = nil } }), presenting: removing) { run in
                Button(l("generic.delete"), role: .destructive) {
                    Task { await model.deleteRun(run); revision += 1 }
                }
            }
    }

    @ViewBuilder private var historyContents: some View {
        Card(title: l("history.period"), icon: "calendar") {
            RangeFields(range: $range)
            ViewThatFits(in: .horizontal) {
                HStack { profilePicker; servicePicker; Spacer(); exportButton }
                VStack(alignment: .leading) { profilePicker; servicePicker; exportButton }
            }
        }
        if !loaded {
            ProgressView().accessibilityLabel(l("history.loading"))
        } else {
            results
            chartCards
            eventCard
        }
    }

    private var profilePicker: some View {
        Picker(l("section.profiles"), selection: $profile) {
            Text(l("history.allProfiles")).tag(nil as UUID?)
            ForEach(profiles) { profile in Text(l.profile(profile)).tag(profile.id as UUID?) }
        }
        .fixedSize()
    }

    private var servicePicker: some View {
        let current = Dictionary(grouping: model.profiles.compactMap(\.catalog).flatMap(\.services) + model.globalCatalog.services, by: \.id)
        let past = Dictionary(grouping: model.runs.flatMap(\.probes), by: \.serviceID)
        let ids = Set(current.keys).union(past.keys)
        let options: [(UUID, String)] = ids.compactMap { id in
            if let name = current[id]?.first?.name ?? past[id]?.first?.serviceName { return (id, name) }
            return nil
        }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        return Picker(l("section.services"), selection: $service) {
            Text(l("history.allServices")).tag(nil as UUID?)
            ForEach(options, id: \.0) { item in Text(item.1).tag(item.0 as UUID?) }
        }
        .fixedSize()
    }

    private var exportButton: some View {
        Button { exporting = true } label: { Label(l("generic.export"), systemImage: "square.and.arrow.up") }
            .disabled(runs.isEmpty && events.isEmpty)
    }

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: 15) {
            PageTitle(title: l("history.export"))
            Picker(l("history.format"), selection: $format) {
                Text("JSON").tag(ExportFormat.json)
                Text("CSV").tag(ExportFormat.csv)
                Text(l("history.textReport")).tag(ExportFormat.txt)
            }
            Toggle(l("history.redact"), isOn: $redacted)
            StatusNote(title: l(redacted ? "history.redactHelp" : "history.fullHelp"))
            HStack {
                Spacer()
                Button(l("generic.cancel")) { exporting = false }.keyboardShortcut(.cancelAction)
                Button(l("generic.export")) {
                    exporting = false
                    Task { await exportRange() }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 490)
    }

    private func exportRange() async {
        let matching = await model.history(.init(since: range.start, until: range.end,
            profile: profile, service: service, limit: 5001))
        guard matching.count <= 5000 else {
            model.notice = .init(key: "history.exportLimit")
            return
        }
        let visible = matching.map { run in
            var run = run
            if let service {
                run.probes = run.probes.filter { $0.serviceID == service }
                run.events = run.events.filter { $0.serviceID == service }
            }
            return run
        }
        do {
            let format = self.format
            let redacted = self.redacted
            let localization = self.l
            let runEventIDs = Set(visible.flatMap(\.events).map(\.id))
            let events = filteredEvents.filter { !runEventIDs.contains($0.id) }
            let data = try await Task.detached {
                try ExportManager.encode(visible, events: events, format: format, redacted: redacted, localization: localization)
            }.value
            try saveFile(data, name: "mlem-history." + format.rawValue, format: format, model: model)
        } catch { model.report(error, key: "error.export") }
    }

    private var chartCards: some View {
        let past = runs.filter { !$0.cancelled }.reversed().map { run in (run, summary(run)) }
        let median = past.compactMap { run, stats in stats.latency.median.map { ChartPoint(time: run.started, value: $0) } }
        let success = past.compactMap { run, stats in stats.success.map { ChartPoint(time: run.started, value: $0 * 100) } }
        let speed = past.compactMap { run, _ in run.speed?.average(.download).map { ChartPoint(time: run.started, value: $0) } }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
            Card(title: l("metric.median")) { TimeChart(points: median, name: l("metric.median"), units: l("unit.ms")) }
            Card(title: l("metric.success")) { TimeChart(points: success, name: l("metric.success"), units: "%", color: Palette.ok, ceiling: 100) }
            Card(title: l("speed.download")) { TimeChart(points: speed, name: l("speed.download"), units: l("unit.mbps"), color: .orange) }
        }
    }

    private var results: some View {
        Card(title: l("history.runs"), icon: "clock") {
            if runs.isEmpty { StatusNote(title: l("history.noMeasurements")) }
            ForEach(runs) { run in
                let stats = summary(run)
                HStack {
                    Button {
                        selected = run
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(runName(run)).font(.callout.weight(.semibold))
                            Text(l.date(run.started)).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l("history.openRun"))
                    if run.baseline { Image(systemName: "flag.fill").foregroundStyle(Palette.accent).help(l("compare.baseline")) }
                    if run.cancelled { Text(l("run.cancelled")).font(.caption).foregroundStyle(.secondary) }
                    if !stats.probes.isEmpty { StatusLabel(state: stats.state) }
                    if let speed = run.speed {
                        Text(l.rate(speed.average(.download))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else {
                        Text(l.ms(stats.latency.median)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Menu {
                        Button(l(run.baseline ? "compare.unmark" : "compare.mark")) {
                            Task { await model.markBaseline(run); revision += 1 }
                        }.disabled(run.cancelled)
                        Button(l("generic.delete"), role: .destructive) { removing = run }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel(l("history.runActions")) }
                    .fixedSize()
                    Button { selected = run } label: {
                        Image(systemName: "chevron.right").accessibilityLabel(l("history.openRun"))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                Divider()
            }
            HStack {
                Button(l("history.newer")) { offset = max(0, offset - pageSize) }.disabled(offset == 0)
                Spacer()
                Button(l("history.older")) { offset += pageSize }.disabled(runs.count < pageSize)
            }
        }
    }

    private var filteredEvents: [NetworkEvent] {
        let fromRuns = runs.flatMap(\.events)
        let visible = events.filter { profile == nil || $0.profileID == profile }
        let unique = Dictionary(grouping: visible + fromRuns, by: \.id)
        return unique.values.compactMap(\.first)
            .filter { item in service == nil || item.serviceID == service }
            .sorted { $0.date > $1.date }
    }

    private var eventCard: some View {
        Card(title: l("history.events"), icon: "waveform.path.ecg") {
            if filteredEvents.isEmpty { StatusNote(title: l("history.noEvents")) }
            ForEach(filteredEvents.prefix(150)) { event in
                KeyValue(name: l("event." + event.kind.rawValue) + (event.serviceName.map { " · " + $0 } ?? ""),
                    value: l.date(event.date))
            }
        }
    }

    private func runName(_ run: Run) -> String {
        let mode = run.mode == .speed ? l("section.speed") : run.mode.name
        let name = run.profileName.isEmpty ? l("profile.system") : run.profileName
        return mode + " · " + name
    }

    private func summary(_ run: Run) -> ServiceSummary {
        ServiceSummary(probes: run.probes.filter { service == nil || $0.serviceID == service })
    }
}

private struct HistoryRunDetail: View {
    @Environment(AppModel.self) private var model
    let run: Run
    let serviceFilter: UUID?
    let back: () -> Void
    @State private var search = ""
    @State private var showNetwork = false
    private var l: Localization { model.l }

    var body: some View {
        let probes = run.probes.filter { serviceFilter == nil || serviceFilter == $0.serviceID }
        let profileName = run.profileName.isEmpty ? l("profile.system") : run.profileName
        let mode = run.mode == .speed ? l("section.speed") : run.mode.name
        Button(action: back) {
            Label(l("history.back"), systemImage: "chevron.left")
        }
        .accessibilityIdentifier("history-back")
        PageTitle(title: mode + " · " + l.date(run.started), detail: profileName)
        if run.cancelled { StatusNote(title: l("run.cancelled")) }
        if let result = run.speed { SpeedResults(result: result) }
        if !probes.isEmpty {
            ServiceMetricsBlock(summary: ServiceSummary(probes: probes))
            if run.mode == .derp { RunTimeline(probes: probes) }
            serviceResults(probes)
        }
        if let snapshot = run.snapshot {
            Card {
                DisclosureGroup(l("diagnostics.system"), isExpanded: $showNetwork) {
                    networkDetails(snapshot)
                }
            }
        }
        if !run.events.isEmpty {
            Card(title: l("history.events")) {
                ForEach(run.events) { event in
                    let name = l("event." + event.kind.rawValue) + (event.serviceName.map { " · " + $0 } ?? "")
                    KeyValue(name: name, value: l.date(event.date))
                }
            }
        }
    }

    private func serviceResults(_ probes: [Probe]) -> some View {
        let filtered = search.trimmed.isEmpty ? probes : probes.filter {
            $0.serviceName.localizedStandardContains(search) || $0.url.absoluteString.localizedStandardContains(search)
        }
        let groups = Dictionary(grouping: filtered, by: \.serviceID).sorted {
            ($0.value.first?.serviceName ?? "").localizedStandardCompare($1.value.first?.serviceName ?? "") == .orderedAscending
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text(l("history.serviceResults")).font(.headline).accessibilityAddTraits(.isHeader)
            TextField(l("services.search"), text: $search).textFieldStyle(.roundedBorder)
            if groups.isEmpty { StatusNote(title: l("history.noMatchingServices")) }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(groups, id: \.key) { group in
                    HistoryServiceGroup(probes: group.value)
                }
            }
        }
    }

    private func networkDetails(_ snapshot: NetworkSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            KeyValue(name: l("network.path"), value: l(snapshot.connected == true ? "network.connected" :
                snapshot.connected == false ? "network.disconnected" : "network.detecting"))
            KeyValue(name: l("network.publicIPv4"), value: run.publicNetwork?.ipv4 ?? l("generic.na"))
            KeyValue(name: l("network.publicIPv6"), value: run.publicNetwork?.ipv6 ?? l("generic.na"))
            KeyValue(name: l("network.dns"), value: snapshot.dns.isEmpty ? l("generic.na") : snapshot.dns.joined(separator: ", "))
            KeyValue(name: l("diagnostics.interfaces"), value: snapshot.activeInterfaces.joined(separator: ", "))
            if let resolver = run.observedDNS?.address { KeyValue(name: l("integrity.resolverObserved"), value: resolver) }
        }
        .padding(.top, 8)
    }
}

private struct HistoryServiceGroup: View {
    @Environment(AppModel.self) private var model
    let probes: [Probe]
    @State private var expanded = false
    @State private var samplesShown = 20

    var body: some View {
        let summary = ServiceSummary(probes: probes)
        Card {
            DisclosureGroup(isExpanded: $expanded) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(probes.prefix(samplesShown)) { ProbeCard(probe: $0) }
                    if samplesShown < probes.count {
                        Button(model.l("history.moreSamples")) { samplesShown += 20 }
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack {
                    Text(probes.first?.serviceName ?? "").font(.callout.weight(.medium))
                    Spacer()
                    Text(model.l.ms(summary.latency.median)).foregroundStyle(.secondary).font(.caption.monospacedDigit())
                    StatusLabel(state: summary.state)
                }
            }
        }
    }
}
