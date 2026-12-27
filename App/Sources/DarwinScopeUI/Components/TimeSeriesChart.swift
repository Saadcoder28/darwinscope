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

    /// The time under the pointer.
    @State var hoverDate: Date?

    var body: some View {
        if points.isEmpty {
            ContentUnavailableView("Waiting for data", systemImage: "chart.xyaxis.line")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            chart
        }
    }

    private var chart: some View {
        let axis = TimeAxis(points)
        let scale = ValueScale(yDomain)
        let drawn = Downsampling.minMax(points, limit: drawnPoints).map { point in
            ChartPoint(
                id: point.id, x: axis.position(of: point.x), y: scale.position(of: point.y), segment: point.segment
            )
        }
        let sizes = Dictionary(grouping: drawn, by: \.segment).mapValues(\.count)
        let hovered = hoverDate.flatMap { points.nearest(to: $0) }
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
        .chartXSelection(value: Binding(
            get: { hoverDate.map(axis.position(of:)) }, set: { hoverDate = $0.map(axis.date(at:)) }
        ))
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 0.25, 0.5, 0.75, 1]) { value in
                AxisGridLine().foregroundStyle(Theme.grid)
                AxisValueLabel {
                    if let position = value.as(Double.self) {
                        Text(format(scale.value(at: position))).monospacedDigit().foregroundStyle(Theme.secondaryInk)
                    }
                }
            }
        }
        .chartXAxis {
            // Start, middle and end, each anchored inward so that no label leaves the plot.
            AxisMarks(values: axis.isInstant ? [0] : (isCompact ? [0, 1] : [0, 0.5, 1])) { value in
                AxisValueLabel(
                    anchor: value.index == 0 ? .topLeading
                        : (value.index == value.count - 1 ? .topTrailing : .top)
                ) {
                    if let position = value.as(Double.self) {
                        Text(axis.date(at: position), format: timeFormat).foregroundStyle(Theme.secondaryInk)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) over time")
        .accessibilityValue(summary)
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

/// Times as positions from 0, the first point, to 1, the last one. Swift Charts seems to keep the
/// label of every axis value it has ever shown. A live chart whose axis values are dates has new
/// ones with every update, and these stay the same.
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

/// Values as positions from 0, the bottom of the plot, to 1, its top. For the same reason as in
/// `TimeAxis`: a change of the scale would add axis values that Swift Charts seems to keep.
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
