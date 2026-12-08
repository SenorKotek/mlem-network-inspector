import Charts
import SwiftUI

struct SpeedView: View {
    @Environment(AppModel.self) private var model
    let start: () -> Void
    private var l: Localization { model.l }

    var body: some View {
        WorkspacePage(section: .speed, description: l("speed.subtitle")) {
            Card(title: l("speed.server"), icon: "network") {
                KeyValue(name: l("speed.server"), value: model.preferences.speedServer.name)
                KeyValue(name: l("speed.trafficLimit"), value: l.count(model.preferences.speedMiB) + " MiB")
                KeyValue(name: l("speed.timeLimit"), value: l.seconds(Double(model.preferences.speedSeconds)))
                Button(l("speed.start"), action: start).buttonStyle(.borderedProminent)
                    .disabled(model.running).accessibilityIdentifier("speed-start")
            }
            if let speed = model.latestSpeed {
                SpeedResults(result: speed)
            } else {
                Card(title: l("speed.results"), icon: "speedometer") {
                    StatusNote(title: l("speed.empty"))
                    KeyValue(name: l("speed.packetLoss"), value: l("generic.na"))
                }
            }
        }
    }
}

struct SpeedResults: View {
    @Environment(AppModel.self) private var model
    let result: SpeedResult
    private var l: Localization { model.l }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                }
            }
            Card(title: l("speed.results"), icon: "speedometer") {
                KeyValue(name: l("speed.server"), value: result.server.name + " · " + (result.server.download.host() ?? ""))
                KeyValue(name: l("speed.traffic"), value: l.bytes(result.transferredBytes))
                KeyValue(name: l("speed.duration"), value: l.seconds(result.duration))
                KeyValue(name: l("speed.jitter"), value: l.ms(Statistics(result.idle).jitter))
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
