import AppKit
import Charts
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case overview, services, speed, diagnostics, profiles, comparison, history, settings
    var id: Self { self }

    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .services: "point.3.connected.trianglepath.dotted"
        case .speed: "speedometer"
        case .diagnostics: "stethoscope"
        case .profiles: "person.crop.rectangle.stack"
        case .comparison: "chart.bar.xaxis"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

@main
struct MlemApplication: App {
    @State private var model = AppModel()
    @State private var section = AppSection.overview

    var body: some Scene {
        WindowGroup("Mlem Network Inspector", id: "main") {
            MainWindow(section: $section)
                .environment(model)
                .environment(\.locale, model.l.locale)
                .preferredColorScheme(scheme)
                .task { model.startApplication() }
        }
        .defaultSize(width: 1100, height: 730)
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appSettings) {
                Button(model.l("section.settings")) { section = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu(model.l("generic.tests")) {
                Button("Mlem") { model.start(.mlem) }.keyboardShortcut("r", modifiers: .command)
                    .disabled(model.running)
                Button(model.l("cancel.test")) { model.cancel() }.disabled(!model.running)
            }
        }

        MenuBarExtra {
            MenuBarContent(section: $section)
                .environment(model)
                .environment(\.locale, model.l.locale)
        } label: {
            Image(systemName: model.running ? "waveform.path" : model.snapshot?.connected == false ? "network.slash" : "network")
                .accessibilityLabel(model.l("menu.label"))
        }
        .menuBarExtraStyle(.menu)
    }

    private var scheme: ColorScheme? {
        switch model.preferences.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

private struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Binding var section: AppSection
    @State private var speedPrompt: TestMode?
    @State private var onboarding = false
    private var l: Localization { model.l }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Image(systemName: "cat.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                            .accessibilityHidden(true)
                        Text("Mlem").font(.title2.weight(.semibold))
                    }
                    .padding(.horizontal, 12).padding(.bottom, 20).padding(.top, 12)
                    ForEach(AppSection.allCases) { item in
                        Button {
                            section = item
                        } label: {
                            Label(l("section." + item.rawValue), systemImage: item.icon)
                                .font(.system(size: 13, weight: section == item ? .semibold : .regular))
                                .labelStyle(.titleAndIcon)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 9)
                                .background(section == item ? Palette.accent.opacity(0.13) : Color.clear,
                                    in: .rect(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("nav-" + item.rawValue)
                        .accessibilityAddTraits(section == item ? .isSelected : [])
                    }
                }
                .padding(12)
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 7) {
                    Circle().fill(model.snapshot?.connected == true ? Palette.ok :
                        model.snapshot?.connected == false ? Palette.bad : Color.secondary).frame(width: 7, height: 7)
                    Text(l(model.snapshot?.connected == true ? "network.connected" :
                        model.snapshot?.connected == false ? "network.disconnected" : "network.detecting"))
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 218, max: 285)
        } detail: {
            VStack(spacing: 0) {
                if let run = model.liveRun {
                    RunBanner(run: run)
                }
                Group {
                    switch section {
                    case .overview: OverviewView(section: $section, speedPrompt: $speedPrompt)
                    case .services: ServicesView()
                    case .speed: SpeedView { speedPrompt = .speed }
                    case .diagnostics: DiagnosticsView()
                    case .profiles: ProfilesView()
                    case .comparison: ComparisonView()
                    case .history: HistoryView()
                    case .settings: SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(section)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(model.profiles) { profile in
                            Button {
                                model.changeProfile(profile.id)
                            } label: {
                                if profile.id == model.profile.id {
                                    Label(l.profile(profile), systemImage: "checkmark")
                                } else {
                                    Text(l.profile(profile))
                                }
                            }
                        }
                    } label: {
                        Label(l.profile(model.profile), systemImage: "person.crop.circle")
                    }
                    .help(l("profile.active"))
                    .disabled(model.running)
                }
            }
        }
        .frame(minWidth: 700, minHeight: 530)
        .alert(item: $model.notice) { notice in
            Alert(title: Text(l(notice.key)), message: notice.code.map { Text(verbatim: $0) },
                dismissButton: .default(Text(l("generic.ok"))))
        }
        .sheet(isPresented: $onboarding) {
            OnboardingView {
                model.preferences.onboarding = false
                onboarding = false
            }
        }
        .onAppear { onboarding = model.preferences.onboarding }
        .onChange(of: model.preferences.onboarding) { _, value in onboarding = value }
        .confirmationDialog(l("speed.consentTitle"), isPresented: Binding(
            get: { speedPrompt != nil }, set: { if !$0 { speedPrompt = nil } }),
            titleVisibility: .visible, presenting: speedPrompt) { mode in
                Button(l("speed.start")) { model.start(mode, speedConsent: true) }
                if mode == .blep { Button(l("speed.skip")) { model.start(.blep) } }
                Button(l("generic.cancel"), role: .cancel) {}
            } message: { _ in
                Text(speedConsentMessage)
            }
    }

    private var speedConsentMessage: String {
        let preferences = model.preferences
        let host = preferences.speedServer.upload.host() ?? l("generic.na")
        let budget = l.count(preferences.speedMiB) + " MiB"
        let duration = l.seconds(Double(preferences.speedSeconds))
        var lines = [l("speed.consent"), [host, budget, duration].joined(separator: " · ")]
        if let echoTarget = preferences.speedServer.echoTarget {
            lines.append("ICMP · " + echoTarget)
        }
        return lines.joined(separator: "\n")
    }
}

private struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Binding var section: AppSection
    private var l: Localization { model.l }

    var body: some View {
        let run = model.lastRun
        Text(l(model.snapshot?.connected == true ? "network.connected" :
            model.snapshot?.connected == false ? "network.disconnected" : "network.detecting"))
        Text(l.profile(model.profile))
        if let run {
            let summary = ServiceSummary(probes: run.probes)
            Text(l("metric.success") + "  " + l.percent(summary.success) + " · " + l.ms(summary.latency.median))
            Text(l("metric.failed") + "  " + l.count(summary.failed) + " · " + l.date(run.finished))
        } else {
            Text(l("state.untested"))
        }
        Divider()
        Button("Mlem") { model.start(.mlem) }.disabled(model.running)
        Button("Blep") { model.start(.blep) }.disabled(model.running)
        Button("Derp") { model.start(.derp) }.disabled(model.running)
        if model.running { Button(l("cancel.test")) { model.cancel() }.disabled(model.cancelling) }
        Button(l(model.profile.monitor.enabled ? "monitor.pause" : "monitor.resume")) {
            model.setMonitoring(!model.profile.monitor.enabled)
        }
        Divider()
        Button(l("menu.results")) { show(.history) }
        Button(l("menu.open")) { show(.overview) }
        Button(l("menu.quit")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }

    private func show(_ destination: AppSection) {
        model.startApplication()
        section = destination
        if let window = NSApp.windows.first(where: { $0.title == "Mlem Network Inspector" && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate()
    }
}

private struct RunBanner: View {
    @Environment(AppModel.self) private var model
    let run: Run
    private var l: Localization { model.l }

    var body: some View {
        HStack(spacing: 12) {
            if model.expectedProbes > 0 && run.mode != .derp && run.speed == nil && run.probes.count < model.expectedProbes {
                ProgressView(value: Double(run.probes.count), total: Double(model.expectedProbes)).frame(width: 65)
                    .accessibilityLabel(l("state.checking"))
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(l("state.checking"))
            }
            Text(model.cancelling ? l("run.cancelling") : (run.mode == .speed ? l("section.speed") : run.mode.name))
                .font(.subheadline.weight(.semibold))
            if !run.probes.isEmpty { Text(l("metric.samples") + "  " + l.count(run.probes.count)).foregroundStyle(.secondary) }
            Spacer()
            Button(l("cancel.test")) { model.cancel() }.disabled(model.cancelling)
        }
        .padding(.horizontal, 24).padding(.vertical, 10)
        .background(Palette.accent.opacity(0.07))
    }
}

private struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    let finish: () -> Void
    private var l: Localization { model.l }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "cat.fill").font(.system(size: 35)).foregroundStyle(Palette.accent).accessibilityHidden(true)
            Text(l("welcome.title")).font(.largeTitle.bold())
            Text(l("welcome.intro")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker(l("settings.language"), selection: $model.preferences.language) {
                Text(l("language.system")).tag(AppLanguage.system)
                Text("English").tag(AppLanguage.en)
                Text("Русский").tag(AppLanguage.ru)
            }
            Toggle(l("settings.externalIP"), isOn: $model.preferences.externalIP)
            Text(l("settings.externalHelp")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(l("welcome.continue"), action: finish).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("welcome-continue")
        }
        .padding(32)
        .frame(width: 480)
        .tint(Palette.accent)
        .interactiveDismissDisabled()
    }
}
