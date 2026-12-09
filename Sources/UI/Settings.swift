import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    var openHelp: (() -> Void)?
    @State private var editServer = false
    @State private var erase: Erase?
    enum Erase: String, Identifiable { case history, all; var id: Self { self } }
    private var l: Localization { model.l }

    var body: some View {
        @Bindable var model = model
        WorkspacePage(section: .settings, description: l("help.version") + " " + AppVersion.version) {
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
            Card(title: l("help.about"), icon: "info.circle") {
                if let openHelp { Button(l("section.help"), action: openHelp).buttonStyle(.link) }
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

struct SpeedServerEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var customOnly = false
    @State private var name = ""
    @State private var download = ""
    @State private var upload = ""
    @State private var baseURL = ""
    @State private var format = SpeedServer.Format.bytes
    @State private var echoTarget = ""
    @State private var mib = 256
    @State private var seconds = 30
    @State private var error = false
    private var l: Localization { model.l }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageTitle(title: l("settings.speedServer"))
            Form {
                Picker(l("speed.serverProtocol"), selection: $format) {
                    Text(l("speed.protocolBytes")).tag(SpeedServer.Format.bytes)
                    Text("LibreSpeed").tag(SpeedServer.Format.libreSpeed)
                }
                TextField(l("generic.name"), text: $name)
                if format == .libreSpeed {
                    TextField(l("speed.libreSpeedURL"), text: $baseURL)
                    StatusNote(title: l("speed.libreSpeedHelp"))
                } else {
                    TextField(l("speed.downloadURL"), text: $download)
                    TextField(l("speed.uploadURL"), text: $upload)
                    StatusNote(title: l("speed.serverContract"))
                }
                TextField(l("speed.echoTarget"), text: $echoTarget)
                StatusNote(title: l("speed.echoHelp"))
                TextField(l("speed.trafficMiB"), value: $mib, format: .number)
                TextField(l("speed.timeSeconds"), value: $seconds, format: .number)
            }
            .formStyle(.grouped)

            if error { StatusNote(title: l("error.invalidSpeedSettings"), icon: "exclamationmark.triangle") }
            HStack {
                if !customOnly { Button(l("speed.restoreServer")) { assign(.cloudflare) } }
                Spacer()
                Button(l("generic.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("generic.save")) { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 580, height: 525)
        .onAppear {
            let selected = customOnly ? model.preferences.alternateSpeedServer : model.preferences.speedServer
            if let selected { assign(selected) }
            mib = model.preferences.speedMiB
            seconds = model.preferences.speedSeconds
        }
    }

    private func save() {
        let target = echoTarget.trimmed.isEmpty ? nil : echoTarget.trimmed
        let server: SpeedServer?
        if format == .libreSpeed, let base = URL(string: baseURL.trimmed) {
            server = SpeedServer.libreSpeed(name: name.trimmed, base: base, echoTarget: target)
        } else if format == .bytes, let down = URL(string: download.trimmed), let up = URL(string: upload.trimmed) {
            server = SpeedServer(name: name.trimmed, download: down, upload: up, echoTarget: target)
        } else {
            server = nil
        }
        guard let server, server.isValid, SpeedBudget.supportedMiB.contains(mib),
              SpeedBudget.supportedSeconds.contains(seconds), !model.running else {
            error = true
            return
        }
        model.useSpeedServer(server)
        model.preferences.speedMiB = mib
        model.preferences.speedSeconds = seconds
        dismiss()
    }

    private func assign(_ server: SpeedServer) {
        name = server.name
        download = server.download.absoluteString
        upload = server.upload.absoluteString
        baseURL = server.format == .libreSpeed ? server.download.deletingLastPathComponent().absoluteString : ""
        format = server.format ?? .bytes
        echoTarget = server.echoTarget ?? ""
        error = false
    }
}
