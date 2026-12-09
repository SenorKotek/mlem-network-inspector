import Charts
import SwiftUI

enum Palette {
    static let accent = Color(red: 0.26, green: 0.32, blue: 0.83)
    static let graphite = Color(red: 0.10, green: 0.13, blue: 0.25)
    static let blue = Color(red: 0.54, green: 0.61, blue: 1.0)
    static let ok = Color(nsColor: .systemGreen)
    static let bad = Color(nsColor: .systemRed)
    static let caution = Color(nsColor: .systemOrange)

    static func color(_ state: ServiceState) -> Color {
        switch state {
        case .ready: ok
        case .partial: caution
        case .down: bad
        case .untested: .secondary
        case .checking: .blue
        }
    }

    static func symbol(_ state: ServiceState) -> String {
        switch state {
        case .ready: "checkmark.circle.fill"
        case .partial: "exclamationmark.triangle.fill"
        case .down: "xmark.circle.fill"
        case .untested: "minus.circle"
        case .checking: "arrow.clockwise"
        }
    }
}

struct WorkspacePage<Content: View>: View {
    @Environment(AppModel.self) private var model
    var section: AppSection
    var description: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageTitle(title: model.l("section." + section.rawValue), detail: description)
                    .accessibilityIdentifier("page-" + section.rawValue)
                content
            }
            .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: 1340).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Palette.accent)
    }
}

struct PageTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 32, weight: .bold)).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Card<Content: View>: View {
    var title: String?
    var icon: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let title {
                if let icon {
                    Label(title, systemImage: icon).foregroundStyle(.primary)
                        .font(.headline).accessibilityAddTraits(.isHeader)
                } else {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.075), lineWidth: 1)
        }
    }
}

struct StatusLabel: View {
    @Environment(AppModel.self) private var model
    let state: ServiceState

    var body: some View {
        Label {
            Text(model.l("state." + state.rawValue))
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: Palette.symbol(state))
                .foregroundStyle(Palette.color(state))
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(Palette.color(state).opacity(0.09), in: .capsule)
    }
}

struct MetricTile: View {
    let name: String
    let value: String
    var hint: String?
    var icon: String?

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let icon { Image(systemName: icon).foregroundStyle(Palette.accent).accessibilityHidden(true) }
                Text(name).foregroundStyle(.secondary).font(.callout)
            }
            Text(value).font(.system(size: 23, weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.57)
                .contentTransition(.numericText())
                .textSelection(.enabled)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct KeyValue: View {
    let name: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(value).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).foregroundStyle(.secondary)
                Text(value).fontWeight(.medium).textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StatusNote: View {
    let title: String
    var icon = "info.circle"

    var body: some View {
        Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ChartPoint: Identifiable {
    var id = UUID()
    var time: Date
    var value: Double
}

struct TimeChart: View {
    let points: [ChartPoint]
    let name: String
    let units: String
    var color = Palette.accent
    var ceiling: Double?
    @Environment(AppModel.self) private var model

    var body: some View {
        if points.isEmpty {
            StatusNote(title: model.l("history.noMeasurements"), icon: "chart.xyaxis.line")
        } else {
            let maxValue = ceiling ?? max(1, (points.map(\.value).max() ?? 1) * 1.10)
            Chart(points) { point in
                LineMark(x: .value(model.l("metric.time"), point.time),
                    y: .value(name, point.value)).foregroundStyle(color)
                PointMark(x: .value(model.l("metric.time"), point.time),
                    y: .value(name, point.value)).foregroundStyle(color).symbolSize(19)
            }
            .chartYScale(domain: 0...maxValue)
            .chartYAxisLabel(units)
            .frame(height: 155)
            .accessibilityLabel(name)
        }
    }
}

struct RunTimeline: View {
    @Environment(AppModel.self) private var model
    let probes: [Probe]
    private var l: Localization { model.l }

    var body: some View {
        let rounds = Dictionary(grouping: probes.filter { $0.round != nil }, by: { $0.round ?? 0 })
        let summaries = rounds.sorted { $0.key < $1.key }.compactMap { _, probes in
            probes.map(\.date).min().map { ($0, ServiceSummary(probes: probes)) }
        }
        let medians = summaries.compactMap { time, stats in
            stats.latency.median.map { ChartPoint(time: time, value: $0) }
        }
        let availability = summaries.compactMap { time, stats in
            stats.success.map { ChartPoint(time: time, value: 100 * $0) }
        }
        return Card(title: l("history.runTimeline"), icon: "waveform.path.ecg") {
            if summaries.isEmpty {
                StatusNote(title: l("history.noMeasurements"))
            } else {
                Text(l("metric.median")).font(.callout.weight(.medium))
                TimeChart(points: medians, name: l("metric.median"), units: l("unit.ms"))
                Text(l("metric.success")).font(.callout.weight(.medium))
                TimeChart(points: availability, name: l("metric.success"), units: "%", color: Palette.ok, ceiling: 100)
            }
        }
    }
}
