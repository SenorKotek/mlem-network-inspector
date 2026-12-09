import Charts
import SwiftUI

struct SpeedView: View {
    @Environment(AppModel.self) private var model
    @State private var editsServer = false
    @State private var customOnly = false
    let start: () -> Void
    private var l: Localization { model.l }

    var body: some View {
        WorkspacePage(section: .speed, description: l("speed.subtitle")) {
            Card(title: l("speed.measurement"), icon: "speedometer") {
                serverMenu
                budgetPicker
                KeyValue(name: l("speed.trafficLimit"), value: l.count(model.preferences.speedMiB) + " MiB")
                KeyValue(name: l("speed.timeLimit"), value: l.seconds(Double(model.preferences.speedSeconds)))
                StatusNote(title: l("speed.methodHelp"))
                HStack {
                    Button(l("speed.start"), action: start).buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("speed-start")
                    Button(l("speed.configure")) {
                        customOnly = false
                        editsServer = true
                    }
                }
                .disabled(model.running)
            }
            if let speed = model.latestSpeed {
                SpeedResults(result: speed)
            } else if !model.running {
                StatusNote(title: l("speed.empty"), icon: "speedometer")
            }
            Card(title: l("speed.external"), icon: "arrow.up.right.square") {
                Text(l("speed.externalHelp")).foregroundStyle(.secondary)
                Link("Cloudflare Speed Test", destination: URL(string: "https://speed.cloudflare.com/")!)
                Link("Ookla Speedtest", destination: URL(string: "https://www.speedtest.net/")!)
                Link("LibreSpeed", destination: URL(string: "https://librespeed.org/")!)
            }
        }
        .sheet(isPresented: $editsServer) { SpeedServerEditor(customOnly: customOnly) }
    }

    private var serverMenu: some View {
        HStack {
            Text(l("speed.server"))
            Menu(model.preferences.speedServer.name) {
                serverButton(.cloudflare)
                serverButton(.cloudflareH3)
                if let custom = model.preferences.alternateSpeedServer { serverButton(custom) }
                Divider()
                Button(l("speed.customServer")) {
                    customOnly = true
                    editsServer = true
                }
            }
            .accessibilityIdentifier("speed-server")
            if model.preferences.speedServer == .cloudflareH3 {
                Text(l("speed.h3Hint")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(model.running)
    }

    private func serverButton(_ server: SpeedServer) -> some View {
        Button {
            model.useSpeedServer(server)
        } label: {
            if model.preferences.speedServer == server { Label(server.name, systemImage: "checkmark") }
            else { Text(server.name) }
        }
    }

    private var budgetPicker: some View {
        Picker(l("speed.plan"), selection: Binding(
            get: { SpeedBudget.selection(mib: model.preferences.speedMiB, seconds: model.preferences.speedSeconds) },
            set: { choice in
                if let limits = choice.limits {
                    model.preferences.speedMiB = limits.mib
                    model.preferences.speedSeconds = limits.seconds
                } else {
                    customOnly = false
                    editsServer = true
                }
            })) {
                ForEach(SpeedBudget.allCases) { choice in
                    let size = choice.limits.map { " · " + l.count($0.mib) + " MiB" } ?? ""
                    Text(l("speed.plan." + choice.rawValue) + size).tag(choice)
                }
            }
            .accessibilityIdentifier("speed-budget")
            .disabled(model.running)
    }
}

struct SpeedResults: View {
    @Environment(AppModel.self) private var model
    let result: SpeedResult
    private var l: Localization { model.l }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let phase = result.phase {
                Label(l("speed.phase." + phase.rawValue), systemImage: "waveform.path")
                    .font(.headline)
            } else if result.methodVersion == nil {
                StatusNote(title: l("speed.legacy"))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 12)], spacing: 12) {
                MetricTile(name: l("speed.download"), value: l.rate(result.average(.download)), icon: "arrow.down")
                MetricTile(name: l("speed.upload"), value: l.rate(result.average(.upload)), icon: "arrow.up")
                MetricTile(name: l("speed.unloaded"), value: l.ms(Statistics(result.idle).median), icon: "clock")
                MetricTile(name: l("speed.loaded"), value: l.ms(Statistics(result.loaded).median), icon: "clock.badge.exclamationmark")
            }
            Card(title: l("speed.throughput"), icon: "chart.xyaxis.line") {
                if result.samples.isEmpty {
                    StatusNote(title: l("history.noMeasurements"))
                } else {
                    Chart {
                        ForEach(result.samples) { sample in
                            let direction = l("speed." + sample.direction.rawValue)
                            LineMark(x: .value(l("metric.time"), sample.elapsed),
                                y: .value(l("speed.throughput"), sample.mbps))
                                .foregroundStyle(by: .value(l("speed.direction"), direction))
                            PointMark(x: .value(l("metric.time"), sample.elapsed),
                                y: .value(l("speed.throughput"), sample.mbps))
                                .foregroundStyle(by: .value(l("speed.direction"), direction))
                                .symbol(by: .value(l("speed.direction"), direction))
                        }
                    }
                    .chartYAxisLabel(l("unit.mbps"))
                    .chartXAxisLabel(l("unit.seconds"))
                    .frame(height: 185)
                }
                ForEach(ThroughputSample.Direction.allCases, id: \.self) { direction in
                    Divider()
                    Text(l("speed." + direction.rawValue)).font(.subheadline.weight(.semibold))
                    KeyValue(name: l("speed.latest"), value: l.rate(result.samples.last { $0.direction == direction }?.mbps))
                    KeyValue(name: l("speed.average"), value: l.rate(result.average(direction)))
                    KeyValue(name: l("speed.peak"), value: l.rate(result.peak(direction)))
                    KeyValue(name: l("speed.variation"), value: l.percent(result.stability(direction)))
                    if result.methodVersion == 2, result.average(direction) != nil {
                        KeyValue(name: l("speed.activeTime"), value: l.seconds(result.measuredSeconds(direction)))
                        if result.isBrief(direction), result.phase == nil {
                            StatusNote(title: l("speed.shortSample"))
                        }
                    }
                }
            }
            Card(title: l("speed.results"), icon: "speedometer") {
                KeyValue(name: l("speed.server"), value: result.server.name + " · " + (result.server.download.host() ?? ""))
                KeyValue(name: l("speed.traffic"), value: l.bytes(result.transferredBytes))
                KeyValue(name: l("speed.duration"), value: l.seconds(result.duration))
                KeyValue(name: l("speed.jitter"), value: l.ms(Statistics(result.idle).jitter))
                if result.methodVersion == 2 {
                    KeyValue(name: l("speed.loadedDownload"), value: l.ms(Statistics(result.loadDownload ?? []).median))
                    KeyValue(name: l("speed.loadedUpload"), value: l.ms(Statistics(result.loadUpload ?? []).median))
                }
                if let protocols = result.transportProtocols, !protocols.isEmpty {
                    KeyValue(name: l("metric.protocol"), value: protocols.joined(separator: " / "))
                }
                KeyValue(name: l("speed.packetLoss"), value: l.percent(result.echo?.loss))
                if let echo = result.echo {
                    KeyValue(name: l("speed.echoTarget"), value: echo.target)
                    KeyValue(name: l("speed.echoReplies"), value: l.count(echo.received) + " / " + l.count(echo.transmitted))
                }
                StatusNote(title: l("speed.lossScope"))
                ForEach(Array(result.failures.enumerated()), id: \.offset) { _, failure in
                    StatusNote(title: l.failure(failure), icon: "exclamationmark.circle")
                }
            }
        }
    }
}
