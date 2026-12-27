import SwiftUI

/// Bars over time, oldest first. Pointing at one says what it is.
struct ActivityBarChart: View {
    struct LayoutMetrics {
        let chartHeight: CGFloat
        let chartWidth: CGFloat
        let barWidth: CGFloat
        let backlogWidth: CGFloat
        let separatorWidth: CGFloat
        let totalBacklogBarCount: Int
        let visibleBacklogBarCount: Int
    }

    private let values: [Int]
    private let tint: Color
    /// Under the two ends.
    private let ends: (String, String)
    /// For VoiceOver: what the chart is of, and what it comes to.
    private let spoken: (label: String, value: String)
    /// The words for one bar.
    private let words: (Int) -> String
    @State private var hovered: Int?

    init(
        values: [Int], tint: Color, ends: (String, String) = ("12 h ago", "now"), spoken: (label: String, value: String),
        words: @escaping (Int) -> String
    ) {
        (self.values, self.tint, self.ends, self.spoken, self.words) = (values, tint, ends, spoken, words)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geometry in
                let metrics = Self.layoutMetrics(
                    totalWidth: geometry.size.width, totalHeight: geometry.size.height, dataPointCount: values.count, pendingCount: 0,
                    backlogBarCap: 100, maxVisibleBacklogBars: 0, xAxisHeight: 0, labelPadding: 0, labelHeight: 0, singleBarWidth: 0,
                    backlogSpacing: 0, spacing: 1)
                // As wide as there is room, never wider than it.
                let width = max(1, (geometry.size.width - CGFloat(max(values.count - 1, 0))) / CGFloat(max(values.count, 1)))
                let top = Self.yAxisUpperBound(historicalMax: values.max() ?? 0, liveTotal: 0, pendingCount: 0, backlogBarCap: 100)
                HStack(alignment: .bottom, spacing: 1) {
                    ForEach(values.indices, id: \.self) { index in
                        Rectangle().fill(tint.opacity(hovered == nil || hovered == index ? 1 : 0.5))
                            .frame(width: width, height: values[index] == 0 ? 0 : max(1, metrics.chartHeight * CGFloat(values[index]) / CGFloat(top)))
                    }
                }
                .frame(width: geometry.size.width, height: metrics.chartHeight, alignment: .bottomLeading)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase {
                        hovered = Self.hoveredDataIndex(at: point.x, dataPointCount: values.count, barWidth: width, spacing: 1)
                    } else {
                        hovered = nil
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let hovered, values.indices.contains(hovered) {
                        let x = Self.clampedTooltipCenterX(
                            anchorX: CGFloat(hovered) * (width + 1), containerWidth: geometry.size.width, tooltipWidth: 160, horizontalOverflowAllowance: 0)
                        Text(words(hovered)).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                            .fixedSize().position(x: x, y: 8).allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 40)
            Divider()
            HStack {
                Text(ends.0)
                Spacer()
                Text(ends.1)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken.label)
        .accessibilityValue(spoken.value)
    }

    static func hoveredDataIndex(
        at x: CGFloat,
        dataPointCount: Int,
        barWidth: CGFloat,
        spacing: CGFloat
    ) -> Int? {
        guard dataPointCount > 0 else { return nil }

        let stride = barWidth + spacing
        guard stride > 0 else { return 0 }

        let index = Int(floor((max(0, x) + (spacing / 2)) / stride))
        return min(max(index, 0), dataPointCount - 1)
    }

    static func layoutMetrics(
        totalWidth: CGFloat,
        totalHeight: CGFloat,
        dataPointCount: Int,
        pendingCount: Int,
        backlogBarCap: Int,
        maxVisibleBacklogBars: Int,
        xAxisHeight: CGFloat,
        labelPadding: CGFloat,
        labelHeight: CGFloat,
        singleBarWidth: CGFloat,
        backlogSpacing: CGFloat,
        spacing: CGFloat
    ) -> LayoutMetrics {
        let clampedTotalWidth = max(totalWidth, 0)
        let clampedTotalHeight = max(totalHeight, 0)
        let bottomAreaHeight = xAxisHeight + labelPadding + labelHeight
        // Clamp chart dimensions so transient window/layout states never feed
        // negative or non-finite frame sizes back into SwiftUI.
        let chartHeight = max(clampedTotalHeight - bottomAreaHeight, 0)

        let hasBacklog = pendingCount > 0
        let totalBacklogBarCount = hasBacklog ? max(1, Int(ceil(Double(pendingCount) / Double(backlogBarCap)))) : 0
        let visibleBacklogBarCount = min(totalBacklogBarCount, maxVisibleBacklogBars)
        let separatorWidth: CGFloat = hasBacklog ? 12 : 0
        let backlogWidth: CGFloat = hasBacklog
            ? CGFloat(visibleBacklogBarCount) * singleBarWidth
                + CGFloat(max(0, visibleBacklogBarCount - 1)) * backlogSpacing
                + 12
            : 0
        let chartWidth = max(clampedTotalWidth - backlogWidth - separatorWidth, 0)
        let safeDataPointCount = max(dataPointCount, 1)
        let spacingWidth = CGFloat(max(dataPointCount - 1, 0)) * spacing
        let barWidth = max(3, max(chartWidth - spacingWidth, 0) / CGFloat(safeDataPointCount))

        return LayoutMetrics(
            chartHeight: chartHeight,
            chartWidth: chartWidth,
            barWidth: barWidth,
            backlogWidth: backlogWidth,
            separatorWidth: separatorWidth,
            totalBacklogBarCount: totalBacklogBarCount,
            visibleBacklogBarCount: visibleBacklogBarCount
        )
    }

    static func yAxisUpperBound(
        historicalMax: Int,
        liveTotal: Int,
        pendingCount: Int,
        backlogBarCap: Int
    ) -> Int {
        let visibleBacklogMax = min(max(pendingCount, 0), max(backlogBarCap, 1))
        let rawMax = max(historicalMax, liveTotal, visibleBacklogMax, 1)

        guard rawMax > 1 else { return 1 }

        let magnitude = pow(10.0, floor(log10(Double(rawMax))))
        let normalized = Double(rawMax) / magnitude
        let niceMultiplier: Double

        switch normalized {
        case ...1:
            niceMultiplier = 1
        case ...2:
            niceMultiplier = 2
        case ...3:
            niceMultiplier = 3
        case ...5:
            niceMultiplier = 5
        default:
            niceMultiplier = 10
        }

        return Int(niceMultiplier * magnitude)
    }

    static func clampedTooltipCenterX(
        anchorX: CGFloat,
        containerWidth: CGFloat,
        tooltipWidth: CGFloat,
        horizontalOverflowAllowance: CGFloat
    ) -> CGFloat {
        let halfWidth = tooltipWidth / 2
        let minCenter = halfWidth - horizontalOverflowAllowance
        let maxCenter = max(minCenter, containerWidth - halfWidth + horizontalOverflowAllowance)
        return min(max(anchorX, minCenter), maxCenter)
    }
}
