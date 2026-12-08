import SwiftUI

struct ProfilesView: View {
    @Environment(AppModel.self) private var model
    @State private var edit: Profile?
    @State private var delete: Profile?
    private var l: Localization { model.l }

    var body: some View {
        WorkspacePage(section: .profiles, description: l("profile.subtitle")) {
            Button { edit = Profile() } label: { Label(l("profile.add"), systemImage: "plus") }
                .buttonStyle(.borderedProminent).disabled(model.running).accessibilityIdentifier("profile-add")
            ForEach(model.profiles) { profile in
                Card {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(l.profile(profile)).font(.headline)
                            if !profile.notes.isEmpty { Text(profile.notes).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if profile.id == model.profile.id {
                            Label(l("profile.active"), systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(Palette.accent)
                        } else {
                            Button(l("profile.use")) { model.changeProfile(profile.id) }.disabled(model.running)
                        }
                        Menu {
                            Button(l("generic.edit")) { edit = profile }
                            Button(l("generic.delete"), role: .destructive) { delete = profile }
                                .disabled(profile.id == Profile.systemID)
                        } label: {
                            Image(systemName: "ellipsis.circle").accessibilityLabel(l("profile.actions"))
                        }
                        .fixedSize().disabled(model.running)
                    }
                    KeyValue(name: l("profile.transport"), value: profile.proxy.map {
                        l("proxy." + $0.kind.rawValue) + " · " + $0.host + ":" + String($0.port)
                    } ?? l("profile.system"))
                    KeyValue(name: l("profile.catalog"), value: l(profile.catalog == nil ? "profile.shared" : "profile.own"))
                    KeyValue(name: l("monitor.title"), value: l(profile.monitor.enabled ? "generic.enabled" : "generic.disabled"))
                }
            }
        }
        .sheet(item: $edit) { ProfileEditor(profile: $0) }
        .confirmationDialog(l("profile.deleteConfirm"), isPresented: Binding(get: { delete != nil },
            set: { if !$0 { delete = nil } }), presenting: delete) { item in
                Button(l("generic.delete"), role: .destructive) { model.deleteProfile(item) }
            } message: { item in Text(item.name) }
    }
}

private struct ProfileEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var profile: Profile
    @State private var kind: Proxy.Kind?
    @State private var host: String
    @State private var port: Int
    @State private var username = ""
    @State private var password = ""
    @State private var credentialAction = CredentialAction.keep
    @State private var dns: String
    @State private var interfaces: String
    @State private var ownCatalog: Bool
    @State private var error: String?
    enum CredentialAction: String, CaseIterable { case keep, replace, remove }
    private var l: Localization { model.l }

    init(profile: Profile) {
        _profile = State(initialValue: profile)
        _kind = State(initialValue: profile.proxy?.kind)
        _host = State(initialValue: profile.proxy?.host ?? "")
        _port = State(initialValue: profile.proxy.map { Int($0.port) } ?? 8080)
        _dns = State(initialValue: profile.expectedDNS.joined(separator: ", "))
        _interfaces = State(initialValue: profile.expectedInterfaces.joined(separator: ", "))
        _ownCatalog = State(initialValue: profile.catalog != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageTitle(title: l("profile.edit"))
            Form {
                Section(l("profile.details")) {
                    TextField(l("generic.name"), text: $profile.name).accessibilityIdentifier("profile-name")
                    TextField(l("profile.description"), text: $profile.notes, axis: .vertical).lineLimit(2...4)
                    Toggle(l("profile.own"), isOn: $ownCatalog)
                }
                Section(l("profile.expectations")) {
                    TextField(l("profile.expectedIPv4"), text: $profile.expectedIPv4)
                    TextField(l("profile.expectedIPv6"), text: $profile.expectedIPv6)
                    TextField(l("profile.expectedCountry"), text: $profile.expectedCountry)
                    TextField(l("profile.expectedDNS"), text: $dns)
                    TextField(l("profile.expectedInterfaces"), text: $interfaces)
                }
                Section(l("profile.transport")) {
                    Picker(l("profile.transport"), selection: $kind) {
                        Text(l("profile.system")).tag(nil as Proxy.Kind?)
                        ForEach(Proxy.Kind.allCases, id: \.self) { Text(l("proxy." + $0.rawValue)).tag($0 as Proxy.Kind?) }
                    }
                    .disabled(profile.id == Profile.systemID)
                    if kind != nil {
                        TextField(l("proxy.host"), text: $host)
                        TextField(l("proxy.port"), value: $port, format: .number.grouping(.never))
                        Picker(l("proxy.credentials"), selection: $credentialAction) {
                            ForEach(CredentialAction.allCases, id: \.self) {
                                Text(l("proxy." + $0.rawValue)).tag($0)
                            }
                        }
                        if credentialAction == .replace {
                            TextField(l("proxy.user"), text: $username)
                            SecureField(l("proxy.password"), text: $password)
                        }
                    }
                }
                Section(l("monitor.title")) {
                    MonitorFields(options: $profile.monitor, services: (profile.catalog ?? model.globalCatalog).services)
                }
            }
            .formStyle(.grouped)
            if let error { StatusNote(title: l(error), icon: "exclamationmark.triangle") }
            HStack {
                Spacer()
                Button(l("generic.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("generic.save")) { save() }.keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("profile-save")
            }
        }
        .padding(22)
        .frame(width: 610, height: 610)
        .tint(Palette.accent)
    }

    private func save() {
        do {
            profile.name = profile.name.trimmed
            profile.expectedIPv4 = profile.expectedIPv4.trimmed
            profile.expectedIPv6 = profile.expectedIPv6.trimmed
            profile.expectedCountry = profile.expectedCountry.trimmed.uppercased()
            profile.expectedDNS = fields(dns)
            profile.expectedInterfaces = fields(interfaces)
            profile.catalog = ownCatalog ? (profile.catalog ?? model.globalCatalog) : nil
            if let kind {
                guard let port = UInt16(exactly: port), port > 0 else { throw InputError.invalidValue }
                profile.proxy = Proxy(kind: kind, host: host.trimmed, port: port)
            } else { profile.proxy = nil }
            let update: AppModel.CredentialsUpdate
            switch credentialAction {
            case .keep: update = .unchanged
            case .remove: update = .remove
            case .replace:
                guard !username.isEmpty, !password.isEmpty else { throw InputError.invalidValue }
                update = .replace(Credentials(username: username, password: password))
            }
            try model.saveProfile(profile, credentials: update)
            dismiss()
        } catch let input as InputError { error = "error." + String(describing: input) }
        catch { self.error = "error.keychain" }
    }

    private func fields(_ string: String) -> [String] {
        string.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }
}

struct MonitorFields: View {
    @Environment(AppModel.self) private var model
    @Binding var options: MonitorOptions
    let services: [Service]
    @State private var selectServices = false
    private var l: Localization { model.l }

    var body: some View {
        Toggle(l("monitor.enabled"), isOn: $options.enabled)
        Picker(l("monitor.interval"), selection: Binding(
            get: { [1, 5, 15, 30, 60].contains(options.intervalMinutes) ? options.intervalMinutes : 0 },
            set: { options.intervalMinutes = $0 == 0 ? 10 : $0 })) {
                ForEach([1, 5, 15, 30, 60], id: \.self) { value in
                    Text(l.count(value) + " " + l("unit.minutes")).tag(value)
                }
                Text(l("monitor.custom")).tag(0)
            }
        if ![1, 5, 15, 30, 60].contains(options.intervalMinutes) {
            TextField(l("monitor.minutes"), value: $options.intervalMinutes, format: .number)
        }
        Picker(l("monitor.mode"), selection: $options.mode) {
            Text("Mlem").tag(TestMode.mlem)
            Text("Blep").tag(TestMode.blep)
        }
        TextField(l("monitor.latency"), value: $options.latencyThreshold, format: .number)
        Toggle(l("monitor.notifications"), isOn: $options.notifications)
        if options.notifications && !model.notificationsAllowed {
            Button(l("monitor.enableNotifications")) { model.requestNotifications() }
        }
        DisclosureGroup(isExpanded: $selectServices) {
            HStack {
                Button(l("monitor.defaultServices")) { options.serviceIDs = [] }
                Text(l.services(options.serviceIDs.count)).foregroundStyle(.secondary)
            }
            ForEach(services.filter(\.enabled)) { service in
                Toggle(service.name, isOn: Binding(
                    get: { options.serviceIDs.contains(service.id) },
                    set: { checked in
                        if checked { options.serviceIDs.insert(service.id) }
                        else { options.serviceIDs.remove(service.id) }
                    }))
                .disabled(options.serviceIDs.count >= 20 && !options.serviceIDs.contains(service.id))
            }
        } label: {
            Text(l("monitor.services"))
        }
        StatusNote(title: l("monitor.limit"))
    }
}
