import Charts
import SwiftUI

/// A chart's optional `title` above its content, or "No data available" when it is empty.
struct ChartFrame<Content: View>: View {
    let title: String?
    let isEmpty: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title, !title.isEmpty {
                Text(title).font(.title3.weight(.semibold))
            }
            if isEmpty {
                Text("No data available")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                content()
            }
        }
    }
}

/// `BarChart` / `LineChart` / `AreaChart` — `title`, `data`, `xKey`, `yKey`, `aggregate`,
/// `color`, `height`. Swift Charts over ``ChartData``: rounded bars, a smooth line
/// with markers for labelled or isolated samples, or that line over a translucent fill down to zero; horizontal
/// gridlines with value labels, one x-axis label per category.
struct ChartComponent: View {
    enum Kind { case bar, line, area }

    static let verticalBarWidthRatio: CGFloat = 0.46

    let context: ComponentContext
    let kind: Kind

    /// Props of every bar, line and area chart.
    nonisolated static let seriesContract = ComponentContract(
        props: [
            "title": [], "accessibilitySummary": [], "data": [], "displayKey": [], "otherKey": [],
            "xKey": [], "yKey": [], "missing": ["skip", "show"], "valueFormat": [], "valueLabelColor": [],
            "valueLabelBackground": [], "aggregate": ChartData.Aggregate.names, "color": [], "height": [],
        ],
        events: ["press"]
    )
    nonisolated static let barContract = seriesContract.adding([
        "labelKey": [], "otherColor": [], "horizontal": [], "maxCategories": [], "otherLabel": [],
    ])

    var body: some View {
        let data = ChartData(props: context.props)
        ChartFrame(title: context.props.string("title"), isEmpty: data.isEmpty) {
            if kind == .bar && context.props.bool("horizontal") == true {
                HorizontalBarChart(context: context, data: data)
                    .id(data)
                    .frame(height: ChartData.height(context.props, categoryCount: data.points.count))
            } else {
                VerticalSeriesChart(context: context, kind: kind, data: data)
                    .id(data)
                    .frame(height: ChartData.height(context.props, categoryCount: data.points.count))
            }
        }
    }

}

/// Opt-in, presentation-only entrance. Data and `.id(data)` remain unchanged.
extension EnvironmentValues {
    @Entry var chartEntranceProgress: Double? = nil
}

extension View {
    public func chartEntrance(progress: Double?) -> some View {
        environment(\.chartEntranceProgress, progress)
    }
}

struct ChartEntrance {
    let progress: Double?
    var fraction: Double { min(1, max(0, progress ?? 1)) }
    func value(_ value: Double) -> Double { value * fraction }
    func domain(_ values: [Double]) -> ClosedRange<Double> {
        let lower = min(0, values.min() ?? 0), upper = max(0, values.max() ?? 0)
        return lower == upper ? 0...1 : lower...upper
    }
}

private struct HorizontalBarChart: View {
    @Environment(\.chartEntranceProgress) private var progress
    let context: ComponentContext
    let data: ChartData

    var body: some View {
        let labels = Dictionary(uniqueKeysWithValues: data.points.map { (String($0.id), $0.label) })
        let scale = ChartValueScale(data.points.map(\.value))
        return GeometryReader { geometry in
            Chart(data.points) { point in
                if point.isMissing {
                    PointMark(x: .value(data.valueKey, 0.0), y: .value("Category", String(point.id)))
                        .symbol(.square)
                        .symbolSize(24)
                        .foregroundStyle(.secondary)
                        .annotation(position: .trailing) { ChartValueLabel(text: point.valueText, props: context.props) }
                } else {
                BarMark(x: .value(data.valueKey, ChartEntrance(progress: progress).value(scale.plotted(point.value))), y: .value("Category", String(point.id)))
                    .cornerRadius(4)
                    .foregroundStyle(chartMarkStyle(context, point: point))
                    .accessibilityLabel(point.label)
                    .accessibilityValue(point.valueText)
                    .chartValueAnnotation(point, position: .trailing, props: context.props)
                }
            }
            .animation(.easeOut(duration: 0.9), value: progress)
            .modifier(EntranceDomain(values: data.points.map { scale.plotted($0.value) }, active: progress != nil, horizontal: true))
            .modifier(SeriesChartPress(context: context, data: data, horizontal: true, bars: true))
            .chartYScale(domain: data.points.map { String($0.id) })
            .chartYAxis {
                AxisMarks(preset: .aligned, position: .leading) { value in
                    AxisValueLabel(centered: false, multiLabelAlignment: .trailing) {
                        Text(value.as(String.self).flatMap { labels[$0] } ?? "")
                            .multilineTextAlignment(.trailing)
                            .lineLimit(3)
                            .frame(width: min(160, geometry.size.width * 0.45), alignment: .trailing)
                    }
                }
            }
            .chartXAxis {
                AxisMarks { value in
                    AxisGridLine()
                    if scale.isScaled {
                        AxisValueLabel { Text(value.as(Double.self).map(scale.label) ?? "") }
                    } else {
                        AxisValueLabel()
                    }
                }
            }
        }
    }
}

private struct VerticalSeriesChart: View {
    @Environment(\.chartEntranceProgress) private var progress
    @ScaledMetric(relativeTo: .caption) private var labelHeadroom: CGFloat = 24
    let context: ComponentContext
    let kind: ChartComponent.Kind
    let data: ChartData

    var body: some View {
        let labels = Dictionary(uniqueKeysWithValues: data.points.map { (String($0.id), $0.label) })
        let scale = ChartValueScale(data.points.map(\.value))
        let segments = data.numericSegments
        let runs = Dictionary(uniqueKeysWithValues: segments.enumerated().flatMap { index, points in points.map { ($0.id, index) } })
        let isolated = Set(segments.filter { $0.count == 1 }.map { $0[0].id })
        let labelsBelow = Set(segments.flatMap { run in
            run.indices.filter { index in
                let value = run[index].value
                let previous = index > 0 ? run[index - 1].value : value
                let next = index + 1 < run.count ? run[index + 1].value : value
                return run[index].formattedValue != nil && value < previous / 2 + next / 2
            }.map { run[$0].id }
        })
        return Chart(data.points) { point in
            // Positions, not labels, on the x axis: repeated labels stay separate points.
            let x = PlottableValue.value("Category", String(point.id))
            let y = PlottableValue.value(data.valueKey, kind == .bar ? ChartEntrance(progress: progress).value(scale.plotted(point.value)) : scale.plotted(point.value))
            if point.isMissing {
                PointMark(x: x, y: .value(data.valueKey, 0.0))
                    .symbol(.square)
                    .symbolSize(24)
                    .foregroundStyle(.secondary)
                    .annotation(position: .top) { ChartValueLabel(text: point.valueText, props: context.props) }
            } else if kind == .bar {
                BarMark(x: x, y: y, width: .ratio(ChartComponent.verticalBarWidthRatio))
                    .cornerRadius(5)
                    .foregroundStyle(chartMarkStyle(context, point: point, gradient: true))
                    .accessibilityLabel(point.label)
                    .accessibilityValue(point.valueText)
                    .chartValueAnnotation(point, position: .top, props: context.props)
            } else {
                if !isolated.contains(point.id) {
                    if kind == .area {
                        AreaMark(x: x, y: y, series: .value("Run", runs[point.id] ?? 0))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(chartMarkStyle(context, point: point).opacity(0.18))
                            .accessibilityHidden(true)
                    }
                    LineMark(x: x, y: y, series: .value("Run", runs[point.id] ?? 0))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(chartMarkStyle(context, point: point))
                        .accessibilityLabel(point.label)
                        .accessibilityValue(point.valueText)
                }
                // A line is one continuous mark. Anchor each value label to its own sample.
                if isolated.contains(point.id) || point.formattedValue != nil {
                    PointMark(x: x, y: y)
                        .symbolSize(28)
                        .foregroundStyle(chartMarkStyle(context, point: point))
                        .accessibilityLabel(point.label)
                        .accessibilityValue(point.valueText)
                        .chartValueAnnotation(point, position: labelsBelow.contains(point.id) ? .bottom : .top, props: context.props)
                }
            }
        }
        .animation(.easeOut(duration: 0.9), value: progress)
        .modifier(EntranceDomain(values: data.points.map { scale.plotted($0.value) },
            active: progress != nil && kind == .bar, horizontal: false,
            startPadding: kind != .bar && !labelsBelow.isEmpty ? labelHeadroom : 0,
            endPadding: data.points.contains { $0.formattedValue != nil || $0.isMissing } ? labelHeadroom : 0))
        .chartPlotStyle { plot in
            if progress != nil && kind != .bar {
                plot.mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: ChartEntrance(progress: progress).fraction, y: 1, anchor: .leading)
                        .padding(.vertical, -32)
                }
            } else { plot }
        }
        .modifier(SeriesChartPress(context: context, data: data, bars: kind == .bar))
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel(verticalSpacing: 6) {
                    Text(value.as(String.self).flatMap { labels[$0] } ?? "")
                        .font(.caption.weight(.medium))
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: value.as(Double.self) == 0 ? 0.8 : 0.5))
                    .foregroundStyle(.secondary.opacity(value.as(Double.self) == 0 ? 0.40 : 0.20))
                if scale.isScaled {
                    AxisValueLabel { Text(value.as(Double.self).map(scale.label) ?? "") }
                } else {
                    AxisValueLabel()
                }
            }
        }
    }
}

extension ChartContent {
    @MainActor @ChartContentBuilder
    func chartValueAnnotation(_ point: ChartData.Point, position: AnnotationPosition, props: Props) -> some ChartContent {
        if point.formattedValue != nil {
            self.annotation(position: position, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { ChartValueLabel(text: point.valueText, props: props) }
        } else {
            self
        }
    }
}

/// Optional annotation styling is separate from mark color. A background keeps
/// formatted values legible when chart bounds move an annotation inside its mark.
private struct ChartValueLabel: View {
    let text: String
    let props: Props
    private var background: Color? { Color(chartHex: props.string("valueLabelBackground")) }
    var body: some View {
        label
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .padding(.horizontal, background == nil ? 0 : 3)
            .padding(.vertical, background == nil ? 0 : 2)
            .background {
                if let background { RoundedRectangle(cornerRadius: 3).fill(background) }
            }
    }
    @ViewBuilder private var label: some View {
        if let color = Color(chartHex: props.string("valueLabelColor")) {
            Text(text).foregroundStyle(color)
        } else { Text(text) }
    }
}

/// Display color has no effect on the numeric axis or grouping identity.
@MainActor
private func chartMarkStyle(_ context: ComponentContext, point: ChartData.Point, gradient: Bool = false) -> AnyShapeStyle {
    let hex = point.isOther ? context.props.string("otherColor") ?? context.props.string("color") : context.props.string("color") ?? point.records.first?["color"]?.stringValue
    guard let color = Color(chartHex: hex) else { return AnyShapeStyle(.tint) }
    return gradient ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color)
}

/// One divisor for every plotted value of a chart. Swift Charts traps when the value range
/// (including zero) overflows, e.g. ±1e308, so such data is plotted divided by 4 (exact for
/// these magnitudes) and axis labels are written in the original units. Otherwise values are
/// plotted as they are.
struct ChartValueScale: Equatable {
    let divisor: Double

    init(_ values: [Double]) {
        let lower = min(values.min() ?? 0, 0), upper = max(values.max() ?? 0, 0)
        divisor = upper / 2 - lower / 2 > .greatestFiniteMagnitude / 4 ? 4 : 1
    }

    var isScaled: Bool { divisor != 1 }

    func plotted(_ value: Double) -> Double { value / divisor }

    /// An axis label for a plotted value, in original units (`1E308`, `0`).
    func label(_ plotted: Double) -> String {
        guard plotted != 0 else { return "0" }
        return (plotted * divisor).formatted(
            .number.locale(Locale(identifier: "en_US")).notation(.scientific).precision(.significantDigits(1...3))
        )
    }
}

extension Color {
    /// A `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa` color (``ChartColors/rgba(_:)``).
    init?(chartHex string: String?) {
        guard let (red, green, blue, alpha) = ChartColors.rgba(string) else { return nil }
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

private struct EntranceDomain: ViewModifier {
    let values: [Double]
    let active: Bool
    let horizontal: Bool
    var startPadding: CGFloat = 0
    var endPadding: CGFloat = 0

    func body(content: Content) -> some View {
        if active {
            if horizontal { content.chartXScale(domain: ChartEntrance(progress: nil).domain(values)) }
            else { content.chartYScale(domain: ChartEntrance(progress: nil).domain(values), range: .plotDimension(startPadding: startPadding, endPadding: endPadding)) }
        } else if startPadding > 0 || endPadding > 0 {
            content.chartYScale(range: .plotDimension(startPadding: startPadding, endPadding: endPadding))
        } else { content }
    }
}
