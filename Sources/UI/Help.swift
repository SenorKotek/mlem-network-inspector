import SwiftUI

enum AppVersion {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
}

struct ProfileControl: View {
    @Environment(AppModel.self) private var model
    @State private var showing = false
    let manage: () -> Void
    private var l: Localization { model.l }

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle")
                Text(l.profile(model.profile)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption)
            }
        }
        .accessibilityIdentifier("profile-control")
        .help(l("profile.controlHint"))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text(l("profile.active")).font(.caption).foregroundStyle(.secondary)
                Text(l.profile(model.profile)).font(.headline)
                Text(l(model.profile.proxy == nil ? "profile.systemHelp" : "profile.proxyHelp"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile-explanation")
                if model.profiles.count > 1 {
                    Divider()
                    Text(l("profile.choose")).font(.subheadline.weight(.medium))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(model.profiles) { profile in
                                profileButton(profile)
                            }
                        }
                    }
                    .frame(maxHeight: 140)
                }
                Divider()
                Button(l("profile.manage")) {
                    showing = false
                    manage()
                }
            }
            .padding(16)
            .frame(width: 350)
        }
    }

    private func profileButton(_ profile: Profile) -> some View {
        let active = profile.id == model.profile.id
        return Button {
            model.changeProfile(profile.id)
            showing = false
        } label: {
            Label(l.profile(profile), systemImage: active ? "checkmark.circle.fill" : "circle")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(active || model.running)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct HelpView: View {
    @Environment(AppModel.self) private var model
    let navigate: (AppSection) -> Void
    private var l: Localization { model.l }

    var body: some View {
        WorkspacePage(section: .help, description: "Mlem Network Inspector · " + l("help.version") + " " + AppVersion.version) {
            Card(title: l("help.start"), icon: "bolt") {
                Text(l("help.workflow"))
                Button(l("section.overview")) { navigate(.overview) }.buttonStyle(.link)
            }
            Card(title: l("section.profiles"), icon: "person.crop.rectangle.stack") {
                Text(l("profile.systemHelp"))
                Text(l("profile.proxyHelp"))
                Button(l("profile.manage")) { navigate(.profiles) }.buttonStyle(.link)
            }
            Card(title: l("help.reading"), icon: "waveform.path.ecg") {
                Text(l("help.modes"))
                Text(l("help.availability"))
                Text(l("help.latency"))
                Button(l("section.history")) { navigate(.history) }.buttonStyle(.link)
            }
            Card(title: l("section.speed"), icon: "speedometer") {
                Text(l("help.speed"))
                Text(l("speed.methodHelp"))
                Button(l("section.speed")) { navigate(.speed) }.buttonStyle(.link)
            }
            Card(title: l("settings.privacy"), icon: "lock.shield") {
                Text(l("settings.local"))
                Text(l("help.export"))
            }
            Card(title: l("help.about"), icon: "info.circle") {
                KeyValue(name: l("help.build"), value: AppVersion.build)
            }
        }
    }
}
