import Charts
import DarwinScopeAppCore
import SwiftUI

/// One measured series over time, with a crosshair on hover. Missing data is a gap.
struct TimeSeriesChart: View {
    let name: String
    let points: [TimePoint]
    /// Starts at zero, where the filled area starts too.
    let yDomain: ClosedRange<Double>
    var color: Color = Theme.blue
    let format: (Double) -> String
    /// Narrow charts label only the start and end, because a third time would overlap.
    var isCompact = false
    /// For series longer than a day, where a time alone is ambiguous.
    var showsDates = false
    /// Each point costs time to redraw. Extremes stay whatever the limit is.
    var drawnPoints = Self.maximumDrawnPoints
    /// Extra tooltip text for the point with this id.
    var detail: (Int) -> String? = { _ in nil }

    /// More points than this cannot be told apart at the widths the app draws.
    static let maximumDrawnPoints = 600

    /// From the top of the plot, 1, to its bottom.
    private static let gridPositions = [1, 0.75, 0.5, 0.25, 0]

    /// Where the pointer is, from 0, the first point, to 1, the last one.
    @State var hoverPosition: Double?

    var body: some View {
        if points.isEmpty {
            ContentUnavailableView("Waiting for data", systemImage: "chart.xyaxis.line")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            chart
        }
    }

    /// The labels and grid lines are views of our own. With the axes of Swift Charts, a chart in a
    /// shown window kept a little memory for good with every update.
    private var chart: some View {
        let axis = TimeAxis(points)
        let scale = ValueScale(yDomain)
        return Grid(horizontalSpacing: 5, verticalSpacing: 4) {
            GridRow {
                valueLabels(scale)
                plot(axis, scale).background { gridLines }
            }
            GridRow {
                Color.clear.frame(width: 0, height: 0)
                timeLabels(axis)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) over time")
        .accessibilityValue(summary)
    }

    /// Without height of their own, so that each label is centered on its grid line.
    private func valueLabels(_ scale: ValueScale) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(Self.gridPositions, id: \.self) { position in
                if position < 1 { Spacer(minLength: 0) }
                Text(format(scale.value(at: position)))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1).fixedSize().frame(height: 0)
            }
        }
    }

    private var gridLines: some View {
        VStack(spacing: 0) {
            ForEach(Self.gridPositions, id: \.self) { position in
                if position < 1 { Spacer(minLength: 0) }
                Rectangle().fill(Theme.grid).frame(height: 0.5).frame(height: 0)
            }
        }
    }

    /// Start, middle and end, none of them beyond the plot.
    private func timeLabels(_ axis: TimeAxis) -> some View {
        ZStack {
            timeLabel(axis, at: 0, .leading)
            if !axis.isInstant {
                if !isCompact { timeLabel(axis, at: 0.5, .center) }
                timeLabel(axis, at: 1, .trailing)
            }
        }
        .padding(.horizontal, 4)
    }

    private func timeLabel(_ axis: TimeAxis, at position: Double, _ alignment: Alignment) -> some View {
        Text(axis.date(at: position), format: timeFormat)
            .font(.subheadline).foregroundStyle(Theme.secondaryInk).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func plot(_ axis: TimeAxis, _ scale: ValueScale) -> some View {
        let drawn = Downsampling.minMax(points, limit: drawnPoints).map { point in
            ChartPoint(
                id: point.id, x: axis.position(of: point.x), y: scale.position(of: point.y), segment: point.segment
            )
        }
        let sizes = Dictionary(grouping: drawn, by: \.segment).mapValues(\.count)
        let hovered = hoverPosition.flatMap { points.nearest(to: axis.date(at: $0)) }
        return Chart {
            // Whole-series plots: one mark per point costs far more to redraw.
            AreaPlot(
                drawn, x: .value("Time", \.x), y: .value(name, \.y), series: .value("Segment", \.segment)
            )
            .foregroundStyle(color.opacity(0.1))
            LinePlot(
                drawn, x: .value("Time", \.x), y: .value(name, \.y), series: .value("Segment", \.segment)
            )
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // A line needs two points, so a lone one would be invisible.
            ForEach(drawn.filter { sizes[$0.segment] == 1 }) { point in
                PointMark(x: .value("Time", point.x), y: .value(name, point.y))
                    .foregroundStyle(color)
            }
            if let hovered {
                // First, so that the label lies over the dot near the top of the plot.
                PointMark(
                    x: .value("Time", axis.position(of: hovered.x)), y: .value(name, scale.position(of: hovered.y))
                )
                .foregroundStyle(color)
                .symbolSize(64)
                RuleMark(x: .value("Time", axis.position(of: hovered.x)))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: .top, spacing: 0,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) { tooltip(hovered) }
            }
        }
        .chartYScale(domain: 0...1)
        .chartXScale(domain: 0...1)
        // Keep this a plain binding to the state. With one made by `Binding(get:set:)`, Swift Charts
        // kept a little memory for good with every update of a chart in a shown window.
        .chartXSelection(value: $hoverPosition)
        .chartLegend(.hidden)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
    }

    private var timeFormat: Date.FormatStyle {
        showsDates
            ? .dateTime.month(.abbreviated).day().hour().minute()
            : .dateTime.hour().minute().second()
    }

    private func tooltip(_ point: TimePoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(format(point.y)).font(.callout.weight(.semibold)).foregroundStyle(Theme.ink)
            if let detail = detail(point.id) {
                Text(detail).font(.caption).foregroundStyle(Theme.secondaryInk)
            }
            Text(point.x, format: timeFormat)
                .font(.caption).foregroundStyle(Theme.secondaryInk)
        }
        .padding(8)
        .background(Theme.surface, in: .rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink.opacity(0.15)) }
    }

    private var summary: String {
        guard let last = points.last,
              let low = points.map(\.y).min(), let high = points.map(\.y).max()
        else { return "No data" }
        return "Latest \(format(last.y)), lowest \(format(low)), highest \(format(high))"
    }
}

/// Times as positions from 0, the first point, to 1, the last one. Swift Charts keeps some memory
/// for good each time a scale changes. The dates in a live chart change with every update, and
/// these positions always run from 0 to 1.
struct TimeAxis {
    private let start: Date
    private let span: TimeInterval

    /// - Parameter points: in time order.
    init(_ points: [TimePoint]) {
        start = points.first?.x ?? .distantPast
        span = max(points.last?.x.timeIntervalSince(start) ?? 0, 0)
    }

    /// True when there is only one moment to show.
    var isInstant: Bool { span == 0 }

    func position(of date: Date) -> Double { isInstant ? 0 : date.timeIntervalSince(start) / span }
    func date(at position: Double) -> Date { start.addingTimeInterval(position * span) }
}

/// Values as positions from 0, the bottom of the plot, to 1, its top, for the same reason as in
/// `TimeAxis`.
struct ValueScale {
    private let lowest: Double
    private let span: Double

    init(_ domain: ClosedRange<Double>) {
        lowest = domain.lowerBound
        span = domain.upperBound - domain.lowerBound
    }

    func position(of value: Double) -> Double { span > 0 ? (value - lowest) / span : 0 }
    func value(at position: Double) -> Double { lowest + position * span }
}
