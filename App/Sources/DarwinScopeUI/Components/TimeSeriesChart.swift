import Charts
import DarwinScopeAppCore
import SwiftUI

/// One measured series over time, with a crosshair on hover. Missing data is a gap.
struct TimeSeriesChart: View {
    let name: String
    let points: [TimePoint]
    let yDomain: ClosedRange<Double>
    var color: Color = Theme.blue
    let format: (Double) -> String
    /// Narrow charts label only the start and end, because a third time would overlap.
    var isCompact = false
    /// Extra tooltip text for the point with this id.
    var detail: (Int) -> String? = { _ in nil }

    /// More points than this cannot be told apart at the widths the app draws.
    static let maximumDrawnPoints = 600

    @State private var hoverDate: Date?

    var body: some View {
        if points.isEmpty {
            ContentUnavailableView("Waiting for data", systemImage: "chart.xyaxis.line")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            chart
        }
    }

    private var chart: some View {
        let drawn = Downsampling.minMax(points, limit: Self.maximumDrawnPoints)
        let sizes = Dictionary(grouping: drawn, by: \.segment).mapValues(\.count)
        let hovered = hoverDate.flatMap { points.nearest(to: $0) }
        return Chart {
            ForEach(drawn) { point in
                AreaMark(
                    x: .value("Time", point.x),
                    yStart: .value(name, yDomain.lowerBound),
                    yEnd: .value(name, point.y),
                    series: .value("Segment", point.segment)
                )
                .foregroundStyle(color.opacity(0.1))
                LineMark(
                    x: .value("Time", point.x),
                    y: .value(name, point.y),
                    series: .value("Segment", point.segment)
                )
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                // A line needs two points, so a lone one would be invisible.
                if sizes[point.segment] == 1 {
                    PointMark(x: .value("Time", point.x), y: .value(name, point.y))
                        .foregroundStyle(color)
                }
            }
            if let hovered {
                RuleMark(x: .value("Time", hovered.x))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: .top, spacing: 0,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) { tooltip(hovered) }
                PointMark(x: .value("Time", hovered.x), y: .value(name, hovered.y))
                    .foregroundStyle(color)
                    .symbolSize(64)
            }
        }
        .chartYScale(domain: yDomain)
        .chartXSelection(value: $hoverDate)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks) { value in
                AxisGridLine().foregroundStyle(Theme.grid)
                AxisValueLabel {
                    if let y = value.as(Double.self) {
                        Text(format(y)).monospacedDigit().foregroundStyle(Theme.secondaryInk)
                    }
                }
            }
        }
        .chartXAxis {
            // Start, middle and end, each anchored inward so that no label leaves the plot.
            AxisMarks(values: timeTicks) { value in
                AxisValueLabel(
                    format: .dateTime.hour().minute().second(),
                    anchor: value.index == 0 ? .topLeading
                        : (value.index == value.count - 1 ? .topTrailing : .top)
                )
                .foregroundStyle(Theme.secondaryInk)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) over time")
        .accessibilityValue(summary)
    }

    private var ticks: [Double] {
        let span = yDomain.upperBound - yDomain.lowerBound
        return (0...4).map { yDomain.lowerBound + span * Double($0) / 4 }
    }

    private var timeTicks: [Date] {
        guard let first = points.first?.x, let last = points.last?.x, first < last else {
            return points.first.map { [$0.x] } ?? []
        }
        if isCompact { return [first, last] }
        return [first, first.addingTimeInterval(last.timeIntervalSince(first) / 2), last]
    }

    private func tooltip(_ point: TimePoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(format(point.y)).font(.callout.weight(.semibold)).foregroundStyle(Theme.ink)
            if let detail = detail(point.id) {
                Text(detail).font(.caption).foregroundStyle(Theme.secondaryInk)
            }
            Text(point.x, format: .dateTime.hour().minute().second())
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
