import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var editServer = false
    @State private var erase: Erase?
    enum Erase: String, Identifiable { case history, all; var id: Self { self } }
    private var l: Localization { model.l }

    var body: some View {
        @Bindable var model = model
        WorkspacePage(section: .settings) {
            Card(title: l("settings.appearance"), icon: "macwindow") {
                Picker(l("settings.language"), selection: $model.preferences.language) {
                    Text(l("language.system")).tag(AppLanguage.system)
                    Text("English").tag(AppLanguage.en).accessibilityIdentifier("language-en")
                    Text("Русский").tag(AppLanguage.ru).accessibilityIdentifier("language-ru")
                }
                .pickerStyle(.segmented).accessibilityIdentifier("language-picker")
                Picker(l("settings.theme"), selection: $model.preferences.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { Text(l("theme." + $0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle(l("settings.login"), isOn: Binding(
                    get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                    set: { model.setLogin($0) }))
                if model.loginStatus == .requiresApproval {
                    StatusNote(title: l("settings.loginApproval"))
                }
            }
            Card(title: l("settings.privacy"), icon: "lock.shield") {
                Toggle(l("settings.externalIP"), isOn: $model.preferences.externalIP)
                    .onChange(of: model.preferences.externalIP) { _, _ in model.refreshPrivacy() }
                    .disabled(model.running)
                Toggle(l("settings.geo"), isOn: $model.preferences.geolocation).disabled(!model.preferences.externalIP || model.running)
                StatusNote(title: l("settings.externalHelp"))
                StatusNote(title: l("settings.geoHelp"))
                StatusNote(title: l("settings.local"))
            }
            Card(title: l("settings.testing"), icon: "waveform.path.ecg") {
                Toggle(l("settings.recognize"), isOn: $model.preferences.recognizeProfile)
                StatusNote(title: l("settings.recognizeHelp"))
                Stepper(l("settings.derpDuration") + "  " + l.count(model.preferences.derpMinutes) + " " + l("unit.minutes"),
                    value: $model.preferences.derpMinutes, in: 1...360)
                Stepper(l("settings.derpInterval") + "  " + l.seconds(Double(model.preferences.derpIntervalSeconds)),
                    value: $model.preferences.derpIntervalSeconds, in: 10...300, step: 5)
                Button(l("settings.speedServer")) { editServer = true }.disabled(model.running)
            }
            Card(title: l("monitor.title"), icon: "timer") {
                KeyValue(name: l("profile.active"), value: l.profile(model.profile))
                Toggle(l("monitor.enabled"), isOn: Binding(
                    get: { model.profile.monitor.enabled },
                    set: { model.setMonitoring($0) }))
                StatusNote(title: l("monitor.profileHelp"))
                if model.profile.monitor.notifications && !model.notificationsAllowed {
                    Button(l("monitor.enableNotifications")) { model.requestNotifications() }
                }
            }
            Card(title: l("settings.retention"), icon: "internaldrive") {
                Stepper(l("settings.retainDays") + "  " + l.count(model.preferences.retainDays),
                    value: $model.preferences.retainDays, in: 1...3650)
                    .onChange(of: model.preferences.retainDays) { _, _ in Task { await model.prune() } }
                HStack {
                    Button(l("settings.eraseHistory"), role: .destructive) { erase = .history }
                    Button(l("settings.eraseAll"), role: .destructive) { erase = .all }
                }
            }
            Card(title: l("settings.help"), icon: "questionmark.circle") {
                Text(l("help.modes"))
                Text(l("help.scope"))
                Text(l("help.export"))
                Button(l("settings.showWelcome")) { model.preferences.onboarding = true }
            }
        }
        .sheet(isPresented: $editServer) { SpeedServerEditor() }
        .confirmationDialog(l("settings.eraseConfirm"), isPresented: Binding(get: { erase != nil },
            set: { if !$0 { erase = nil } }), presenting: erase) { item in
                Button(l("settings.erase." + item.rawValue), role: .destructive) {
                    Task { await model.erase(reset: item == .all) }
                }
            }
    }
}

private struct SpeedServerEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var download = ""
    @State private var upload = ""
    @State private var echoTarget = ""
    @State private var mib = 24
    @State private var seconds = 20
    @State private var error = false
    private var l: Localization { model.l }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            PageTitle(title: l("settings.speedServer"))
            Text(l("speed.serverContract")).font(.callout).foregroundStyle(.secondary)
            Form {
                TextField(l("generic.name"), text: $name)
                TextField(l("speed.downloadURL"), text: $download)
                TextField(l("speed.uploadURL"), text: $upload)
                TextField(l("speed.echoTarget"), text: $echoTarget)
                StatusNote(title: l("speed.echoHelp"))
                Stepper(l("speed.trafficLimit") + "  " + l.count(mib) + " MiB",
                    value: $mib, in: 4...64, step: 4)
                Stepper(l("speed.timeLimit") + "  " + l.seconds(Double(seconds)),
                    value: $seconds, in: 8...60)
            }
            .formStyle(.grouped)
            if error { StatusNote(title: l("error.invalidSpeedServer"), icon: "exclamationmark.triangle") }
            HStack {
                Button(l("speed.restoreServer")) { assign(SpeedServer()) }
                Spacer()
                Button(l("generic.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("generic.save")) {
                    guard let down = URL(string: download.trimmed), let up = URL(string: upload.trimmed) else {
                        error = true; return
                    }
                    let address = echoTarget.trimmed
                    let server = SpeedServer(name: name.trimmed, download: down, upload: up, echoTarget: address.isEmpty ? nil : address)
                    guard server.isValid else { error = true; return }
                    model.preferences.speedServer = server
                    model.preferences.speedMiB = mib
                    model.preferences.speedSeconds = seconds
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 560, height: 500)
        .onAppear {
            assign(model.preferences.speedServer)
            mib = model.preferences.speedMiB
            seconds = model.preferences.speedSeconds
        }
    }

    private func assign(_ server: SpeedServer) {
        name = server.name
        download = server.download.absoluteString
        upload = server.upload.absoluteString
        echoTarget = server.echoTarget ?? ""
        error = false
    }
}
