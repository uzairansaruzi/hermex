import Charts
import SwiftUI

struct UsageChartCard: View {
    let buckets: [UsageBucket]
    @Binding var metric: UsageMetric
    let showsMetricToggle: Bool
    let showsChart: Bool
    let windowTotal: UsageHeroFigure
    let hourlyNote: String?
    let chartAccessibilityLabel: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pinnedBucketID: Int?
    @GestureState private var scrubbedBucketID: Int?

    private var selectedBucketID: Int? { scrubbedBucketID ?? pinnedBucketID }

    private static let chartHeight: CGFloat = 160

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                header
                if showsChart { chart }
                if let caption = hero.caption {
                    Text(caption)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsChart { footer }

                if let hourlyNote {
                    Text(hourlyNote)
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: buckets) { _, _ in
            pinnedBucketID = nil
        }
    }

    private var hero: UsageHeroFigure {
        guard let selectedBucketID, let bucket = buckets.first(where: { $0.id == selectedBucketID }) else {
            return windowTotal
        }
        return .selection(bucket, metric: metric)
    }

    private var header: some View {
        let figure = hero
        let label = Text(figure.label)
            .font(AppFont.subheadline(weight: .medium))
            .foregroundStyle(.appSecondary)
            .accessibilityHidden(true)
        return VStack(alignment: .leading, spacing: 3) {
            if showsMetricToggle {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        label
                        Spacer(minLength: 0)
                        metricPicker.pickerStyle(.segmented).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        metricPicker.pickerStyle(.menu)
                        label
                    }
                }
            } else {
                label
            }

            HStack(spacing: 10) {
                Text(figure.value)
                    .font(AppFont.largeTitle(weight: .bold))
                    .monospacedDigit()
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel(figure.label)
                    .accessibilityValue(figure.value)

                if pinnedBucketID != nil {
                    Button { pinnedBucketID = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(AppFont.title3())
                            .foregroundStyle(.appSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -5)
                    .accessibilityLabel("Clear selection")
                }
            }
        }
    }

    private var metricPicker: some View {
        Picker(String(localized: "Metric"), selection: $metric) {
            ForEach(UsageMetric.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .labelsHidden()
    }

    private var hasActivity: Bool {
        buckets.contains(where: \.hasActivity)
    }

    @ViewBuilder
    private var chart: some View {
        if hasActivity {
            Chart {
                ForEach(buckets) { bucket in
                    ForEach(Array(bucket.segments(for: metric).enumerated()), id: \.offset) { index, layer in
                        BarMark(
                            x: .value("Bucket", bucket.label),
                            y: .value(layer.segment.title, layer.value)
                        )
                        .foregroundStyle(layer.segment.color)
                        .opacity(selectedBucketID == nil || selectedBucketID == bucket.id ? 1 : 0.3)
                        .accessibilityLabel(index == 0 ? bucket.label : "")
                        .accessibilityValue(index == 0 ? bucket.accessibilityValue : "")
                        .accessibilityHidden(index != 0)
                    }
                }
                if let selectedBucketID, let selection = buckets.first(where: { $0.id == selectedBucketID }) {
                    RuleMark(x: .value("Bucket", selection.label))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(Color(.appTextSecondary).opacity(0.6))
                        .accessibilityHidden(true)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { tick in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color(.appSeparator))
                    if let value = tick.as(Double.self) {
                        AxisValueLabel {
                            Text(verbatim: axisLabel(value))
                                .font(AppFont.caption())
                                .monospacedDigit()
                                .foregroundStyle(Color(.appText))
                        }
                    }
                }
            }
            .chartLegend(.hidden)
            .frame(height: Self.chartHeight)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: buckets)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(selectionGesture(proxy: proxy, geometry: geometry))
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(chartAccessibilityLabel)
        } else {
            Text("No activity in this window.")
                .font(AppFont.body())
                .foregroundStyle(.appSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    private func axisLabel(_ value: Double) -> String {
        if metric == .cost && showsMetricToggle {
            return value.formatted(.currency(code: "USD").precision(.fractionLength(0...4)))
        }
        return value.formatted(.number.notation(.compactName))
    }

    private func selectionGesture(proxy: ChartProxy, geometry: GeometryProxy) -> some Gesture {
        func bucket(at x: CGFloat) -> Int? {
            guard let plotFrame = proxy.plotFrame,
                  let label: String = proxy.value(atX: x - geometry[plotFrame].origin.x) else { return nil }
            return buckets.first { $0.label == label }?.id
        }

        let scrub = LongPressGesture(minimumDuration: 0.12)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($scrubbedBucketID) { phase, selection, _ in
                guard case let .second(_, drag?) = phase else { return }
                selection = bucket(at: drag.location.x)
            }
        let tap = SpatialTapGesture().onEnded { value in
            guard let id = bucket(at: value.location.x) else { return }
            pinnedBucketID = pinnedBucketID == id ? nil : id
        }
        return tap.simultaneously(with: scrub)
    }

    private var legendSegments: [UsageChartSegment] {
        usageChartLegendSegments(buckets: buckets, metric: metric)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let first = buckets.first, let last = buckets.last {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(first.label)
                    Spacer(minLength: 0)
                    if first.id != last.id {
                        Text(last.label)
                    }
                }
            }
            if !legendSegments.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { legend }
                    VStack(alignment: .leading, spacing: 6) { legend }
                }
                .accessibilityHidden(true)
            }
        }
        .font(AppFont.caption())
        .foregroundStyle(.appSecondary)
        .accessibilityHidden(!hasActivity)
    }

    private var legend: some View {
        ForEach(legendSegments) { segment in
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(segment.color)
                    .frame(width: 9, height: 9)
                Text(segment.title)
            }
        }
    }
}
