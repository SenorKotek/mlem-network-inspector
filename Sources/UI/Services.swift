import SwiftUI

struct ServicesView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: UUID?
    @State private var search = ""
    @State private var category = ""
    @State private var status: ServiceState?
    @State private var sort = Sort.name
    @State private var editor: Service?
    @State private var deleting: Service?
    @State private var resetting = false
    private var l: Localization { model.l }

    enum Sort: String, CaseIterable { case name, status, latency }

    private var categories: [String] {
        Array(Set(model.catalog.services.map(\.category))).sorted { l.category($0) < l.category($1) }
    }

    private var filtered: [Service] {
        var states: [UUID: ServiceState] = [:]
        var latencies: [UUID: Double] = [:]
        for service in model.catalog.services {
            let summary = model.state(for: service)
            states[service.id] = model.displayStatus(for: service, summary: summary).state
            latencies[service.id] = summary.latency.median
        }
        return model.catalog.services.filter { service in
            (category.isEmpty || service.category == category)
                && (status == nil || states[service.id] == status)
                && (search.trimmed.isEmpty || service.name.localizedStandardContains(search)
                    || l.category(service.category).localizedStandardContains(search)
                    || service.endpoints.contains { $0.url.absoluteString.localizedStandardContains(search) })
        }.sorted { a, b in
            if sort == .latency, latencies[a.id] != latencies[b.id] {
                return (latencies[a.id] ?? .infinity) < (latencies[b.id] ?? .infinity)
            }
            if sort == .status, states[a.id] != states[b.id] {
                return (states[a.id]?.rawValue ?? "") < (states[b.id]?.rawValue ?? "")
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageTitle(title: l("section.services"))
                .accessibilityIdentifier("page-services")
                .padding(.horizontal, 24).padding(.top, 20)
            controls.padding(.horizontal, 24)
            HSplitView {
                List(selection: $selected) {
                    ForEach(filtered) { service in
                        serviceRow(service).tag(service.id)
                            .contextMenu { serviceActions(service) }
                    }
                }
                .listStyle(.inset)
                .frame(minWidth: 210, idealWidth: 305)
                .accessibilityIdentifier("service-list")
                if let service = model.catalog.services.first(where: { $0.id == selected }) {
                    ScrollView {
                        ServiceDetail(service: service) { editor = service }
                            .padding(17)
                    }
                    .frame(minWidth: 220, maxWidth: .infinity)
                } else {
                    ContentUnavailableView(l("services.select"), systemImage: "point.3.connected.trianglepath.dotted",
                        description: Text(l("services.endpointScope")))
                    .frame(minWidth: 220, maxWidth: .infinity)
                }
            }
        }
        .tint(Palette.accent)
        .sheet(item: $editor) { service in
            ServiceEditor(service: service, categories: categories) { entry in
                var catalog = model.catalog
                if let index = catalog.services.firstIndex(where: { $0.id == entry.id }) { catalog.services[index] = entry }
                else { catalog.services.append(entry) }
                try model.saveCatalog(catalog)
                selected = entry.id
            }
        }
        .confirmationDialog(l("services.delete"), isPresented: Binding(get: { deleting != nil },
            set: { if !$0 { deleting = nil } }), presenting: deleting) { service in
                Button(l("generic.delete"), role: .destructive) {
                    var catalog = model.catalog
                    catalog.services.removeAll { $0.id == service.id }
                    do { try model.saveCatalog(catalog); if selected == service.id { selected = nil } }
                    catch { model.report(error, key: "error.settings") }
                }
            } message: { service in Text(service.name) }
        .confirmationDialog(l("services.restoreConfirm"), isPresented: $resetting) {
            Button(l("services.restore"), role: .destructive) {
                do { try model.resetCatalog() } catch { model.report(error, key: "error.settings") }
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack { searchField; selectors; catalogButtons }.fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading) {
                searchField
                HStack { selectors; Spacer(); catalogButtons }
            }
        }
    }

    private var searchField: some View {
        TextField(l("services.search"), text: $search)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("service-search")
    }

    private var selectors: some View {
        HStack {
            Picker(l("services.category"), selection: $category) {
                Text(l("services.allCategories")).tag("")
                ForEach(categories, id: \.self) { Text(l.category($0)).tag($0) }
            }
            .labelsHidden()
            .help(l("services.category"))
            Picker(l("services.status"), selection: $status) {
                Text(l("services.allStatuses")).tag(nil as ServiceState?)
                ForEach(ServiceState.allCases, id: \.self) { Text(l("state." + $0.rawValue)).tag($0 as ServiceState?) }
            }
            .labelsHidden()
            .help(l("services.status"))
            Menu {
                Picker(l("services.sort"), selection: $sort) {
                    ForEach(Sort.allCases, id: \.self) { Text(l("sort." + $0.rawValue)).tag($0) }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down").accessibilityLabel(l("services.sort"))
            }
            .fixedSize()
        }
        .fixedSize()
    }

    private var catalogButtons: some View {
        HStack {
            Button {
                editor = Service(name: "", category: "dev", endpoints: [])
            } label: {
                Label(l("generic.add"), systemImage: "plus")
            }
            .disabled(model.running)
            .accessibilityIdentifier("service-add")
            Menu {
                Button(l("services.checkAll")) { model.start(.mlem) }.disabled(model.running)
                Divider()
                Button(l("services.import")) { importCatalog() }.disabled(model.running)
                Button(l("services.export")) { exportCatalog() }
                Button(l("services.restore"), role: .destructive) { resetting = true }.disabled(model.running)
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel(l("services.catalog"))
            }
            .fixedSize()
        }
        .fixedSize()
    }

    private func serviceRow(_ service: Service) -> some View {
        let summary = model.state(for: service)
        let status = model.displayStatus(for: service, summary: summary)
        return HStack(spacing: 10) {
            Image(systemName: icon(service.category))
                .foregroundStyle(Palette.accent).frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(service.name).font(.callout.weight(.semibold))
                Text(l.category(service.category)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 3) {
                if service.enabled {
                    StatusLabel(state: status.state)
                    if status.isSlow {
                        Label(l("services.slowResponse"), systemImage: "clock")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(l("services.disabled")).font(.caption).foregroundStyle(.secondary)
                }
                if let ms = summary.latency.median { Text(l.ms(ms)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func serviceActions(_ service: Service) -> some View {
        Button(l("services.check")) { model.start(.mlem, services: [service.id]) }
            .disabled(model.running || !service.enabled)
        Button(l("generic.edit")) { editor = service }.disabled(model.running)
        Button(l(service.enabled ? "services.disable" : "services.enable")) {
            var nextCatalog = model.catalog
            if let index = nextCatalog.services.firstIndex(where: { $0.id == service.id }) {
                nextCatalog.services[index].enabled.toggle()
                do { try model.saveCatalog(nextCatalog) } catch { model.report(error, key: "error.settings") }
            }
        }.disabled(model.running)
        Button(l("generic.delete"), role: .destructive) { deleting = service }.disabled(model.running)
    }

    private func importCatalog() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = l("services.import")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 2_000_000 else {
                    throw InputError.invalidCatalog
                }
                let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
                try model.saveCatalog(catalog)
                selected = nil
            } catch { model.report(error, key: "error.invalidCatalog") }
        }
    }

    private func exportCatalog() {
        do { try saveFile(ExportManager.json(model.catalog), name: "mlem-services.json", format: .json, model: model) }
        catch { model.report(error, key: "error.export") }
    }

    private func icon(_ category: String) -> String {
        switch category {
        case "ai": "sparkles"
        case "social": "bubble.left.and.bubble.right"
        case "media": "play.rectangle"
        case "games": "gamecontroller"
        case "dev": "chevron.left.forwardslash.chevron.right"
        case "regional": "globe.europe.africa"
        default: "network"
        }
    }
}

private struct ServiceEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var categories: [String]
    var save: (Service) throws -> Void
    @State private var service: Service
    @State private var endpoints: [DraftEndpoint]
    @State private var error: String?
    private var l: Localization { model.l }

    struct DraftEndpoint: Identifiable {
        var id = UUID()
        var url = ""
        var method = Endpoint.HTTPMethod.head
        var codes = "200, 204, 301, 302, 307, 308"
        var timeout = 8.0
        var redirects = false

        init(_ value: Endpoint? = nil) {
            guard let value else { return }
            id = value.id; url = value.url.absoluteString; method = value.method
            codes = value.expected.map(String.init).joined(separator: ", ")
            timeout = value.timeout; redirects = value.followRedirects
        }

        func endpoint() throws -> Endpoint {
            guard let url = URL(string: url.trimmed), url.isDiagnosticHTTPS else { throw InputError.invalidURL }
            let parts = codes.split { $0 == "," || $0.isWhitespace }
            let codes = parts.compactMap { Int($0) }
            let endpoint = Endpoint(id: id, url: url, expected: codes, timeout: timeout, method: method, followRedirects: redirects)
            guard parts.count == codes.count, endpoint.isValid else { throw InputError.invalidValue }
            return endpoint
        }
    }

    init(service: Service, categories: [String], save: @escaping (Service) throws -> Void) {
        _service = State(initialValue: service)
        _endpoints = State(initialValue: service.endpoints.isEmpty ? [DraftEndpoint()] : service.endpoints.map(DraftEndpoint.init))
        self.categories = categories
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageTitle(title: l(service.name.isEmpty ? "services.add" : "services.edit"))
            Form {
                TextField(l("generic.name"), text: $service.name).accessibilityIdentifier("service-name")
                HStack {
                    TextField(l("services.category"), text: $service.category)
                    Menu {
                        ForEach(categories, id: \.self) { category in
                            Button(l.category(category)) { service.category = l.category(category) }
                        }
                    } label: { Image(systemName: "list.bullet").accessibilityLabel(l("services.category")) }
                    .fixedSize()
                }
                Toggle(l("services.enabled"), isOn: $service.enabled)
                    .accessibilityIdentifier("service-enabled")
                ForEach($endpoints) { $draft in
                    Section {
                        TextField(l("services.url"), text: $draft.url).accessibilityIdentifier("endpoint-url")
                        Picker(l("services.method"), selection: $draft.method) {
                            ForEach(Endpoint.HTTPMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        TextField(l("services.expected"), text: $draft.codes)
                        Stepper(l("services.timeout") + "  " + l.seconds(draft.timeout), value: $draft.timeout, in: 1...30)
                        Toggle(l("services.redirects"), isOn: $draft.redirects)
                        Button(l("services.removeEndpoint"), role: .destructive) {
                            endpoints.removeAll { $0.id == draft.id }
                        }.disabled(endpoints.count == 1)
                    } header: {
                        Text(l("generic.endpoint"))
                    }
                }
                Button(l("services.addEndpoint")) { endpoints.append(DraftEndpoint()) }.disabled(endpoints.count >= 8)
            }
            .formStyle(.grouped)
            if let error { StatusNote(title: l(error), icon: "exclamationmark.triangle") }
            HStack {
                Spacer()
                Button(l("generic.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("generic.save")) { commit() }.keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("service-save")
            }
        }
        .padding(22)
        .frame(width: 560, height: 525)
        .tint(Palette.accent)
        .onAppear { service.category = l.category(service.category) }
    }

    private func commit() {
        do {
            service.name = service.name.trimmed
            let category = service.category.trimmed
            service.category = categories.first { l.category($0) == category } ?? category
            service.endpoints = try endpoints.map { try $0.endpoint() }
            try save(service)
            dismiss()
        } catch let input as InputError { error = "error." + String(describing: input) }
        catch { self.error = "error.settings" }
    }
}

struct ServiceDetail: View {
    @Environment(AppModel.self) private var model
    let service: Service
    let edit: () -> Void
    private var l: Localization { model.l }

    var body: some View {
        let summary = model.state(for: service)
        let status = model.displayStatus(for: service, summary: summary)
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: service.name, detail: l.category(service.category))
            HStack {
                StatusLabel(state: status.state)
                Spacer()
                Button(l("generic.edit"), action: edit).disabled(model.running)
                    .accessibilityIdentifier("service-edit")
                Button(l("services.check")) { model.start(.mlem, services: [service.id]) }
                    .buttonStyle(.borderedProminent).disabled(model.running || !service.enabled)
            }
            if summary.probes.isEmpty {
                Card(title: l("generic.endpoints")) {
                    ForEach(service.endpoints) { item in KeyValue(name: item.method.rawValue, value: item.url.absoluteString) }
                }
            } else {
                if service.enabled && status.isSlow {
                    StatusNote(title: l("services.slowResponse") + ". "
                        + l("services.slowResponses") + " (" + l.ms(model.profile.monitor.latencyThreshold) + ").",
                        icon: "clock")
                }
                ServiceMetricsBlock(summary: summary)
                ForEach(summary.probes.suffix(24).reversed()) { ProbeCard(probe: $0) }
            }
            let history = model.runs.reversed().compactMap { run in
                let samples = run.probes.filter { $0.serviceID == service.id }
                return ServiceSummary(probes: samples).latency.median.map { ChartPoint(time: run.started, value: $0) }
            }
            Card(title: l("overview.latencyHistory"), icon: "chart.xyaxis.line") {
                TimeChart(points: history, name: l("metric.median"), units: l("unit.ms"))
            }
            StatusNote(title: l("services.endpointScope"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ServiceMetricsBlock: View {
    @Environment(AppModel.self) private var model
    let summary: ServiceSummary
    private var l: Localization { model.l }

    var body: some View {
        Card(title: l("metric.summary")) {
            KeyValue(name: l("metric.success"), value: l.percent(summary.success))
            KeyValue(name: l("metric.failed"), value: l.count(summary.failed))
            KeyValue(name: l("metric.partial"), value: l.count(summary.partial))
            KeyValue(name: l("metric.samples"), value: l.count(summary.probes.count))
            KeyValue(name: l("metric.range"), value: [
                summary.latency.min, summary.latency.mean, summary.latency.max
            ].map(l.ms).joined(separator: " / "))
            KeyValue(name: l("metric.median"), value: l.ms(summary.latency.median))
            KeyValue(name: "P95", value: l.ms(summary.latency.p95))
            KeyValue(name: l("metric.jitter"), value: l.ms(summary.jitter))
        }
    }
}

struct ProbeCard: View {
    @Environment(AppModel.self) private var model
    let probe: Probe
    private var l: Localization { model.l }

    var body: some View {
        Card {
            HStack {
                Text(probe.serviceName).font(.headline)
                Spacer()
                StatusLabel(state: probe.state)
            }
            Text(probe.url.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            KeyValue(name: l("metric.http"), value: probe.statusCode.map { "HTTP \($0)" } ?? l("generic.na"))
            KeyValue(name: l("metric.protocol"), value: [probe.metrics.httpVersion, probe.metrics.tlsVersion]
                .map { $0 ?? l("generic.na") }.joined(separator: " / "))
            KeyValue(name: l(probe.metrics.proxied ? "metric.peer" : "metric.remote"),
                value: probe.metrics.remoteIP ?? l("generic.na"))
            KeyValue(name: l("metric.bytes"), value: l.bytes(probe.metrics.bytes))
            KeyValue(name: "DNS / TCP / TLS", value: [probe.metrics.dns, probe.metrics.tcp, probe.metrics.tls]
                .map(l.ms).joined(separator: " / "))
            KeyValue(name: "TTFB", value: l.ms(probe.metrics.ttfb))
            KeyValue(name: l("metric.total"), value: l.ms(probe.metrics.total))
            if probe.metrics.truncated == true { StatusNote(title: l("metric.truncated")) }
            if probe.metrics.cached { StatusNote(title: l("metric.cached")) }
            if probe.metrics.reused { StatusNote(title: l("metric.reused")) }
            if probe.metrics.redirected > 0 {
                KeyValue(name: l("services.redirects"), value: l.count(probe.metrics.redirected))
            }
            if let failure = probe.failure {
                StatusNote(title: l.failure(failure), icon: "exclamationmark.circle")
                if let hint = advice(failure.kind) { StatusNote(title: l(hint)) }
            }
            ForEach(probe.families, id: \.version) { family in
                Divider()
                KeyValue(name: "IPv\(family.version)", value: family.address ?? l("generic.na"))
                KeyValue(name: "DNS / TCP", value: l.ms(family.dns) + " / " + l.ms(family.tcp))
                if let failure = family.failure { StatusNote(title: l.failure(failure), icon: "exclamationmark.circle") }
            }
        }
    }

    private func advice(_ kind: FailureKind) -> String? {
        switch kind {
        case .dns, .dnsTimeout, .noAddress: "advice.dns"
        case .refused, .reset, .tcp, .tcpTimeout, .timeout: "advice.tcp"
        case .tls, .certificate: "advice.tls"
        case .networkUnreachable, .hostUnreachable, .offline: "advice.route"
        case .http, .unexpected, .redirects: "advice.http"
        default: nil
        }
    }
}
