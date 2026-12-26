import SwiftUI

/// Thinking or reading: a dithered band that runs along a strip of cells. For a wait of
/// unknown length. It takes its space even when it is not active, so the panel does not jump.
public struct SkyShimmer: View {
    public var isActive: Bool
    public var cell: CGFloat
    public var rows: Int

    public init(isActive: Bool, cell: CGFloat = 4, rows: Int = 2) { (self.isActive, self.cell, self.rows) = (isActive, cell, rows) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var body: some View {
        Group {
            if isActive, !reduceMotion {
                TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
                    strip(tick: timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600) / 0.1)
                }
            } else if isActive {
                strip(tick: 0)
            } else {
                Color.clear
            }
        }
        .frame(height: cell * CGFloat(rows))
        .accessibilityHidden(true)
    }

    private func strip(tick: Double) -> some View {
        Canvas { [cell, rows] context, size in
            var drawing = SkyCells()
            let columns = max(Int(size.width / cell), 1)
            for y in 0..<rows {
                for x in 0..<columns {
                    let along = Double(x) / Double(columns), noise = SkyDither.threshold(x, y)
                    let wave = 0.5 + 0.5 * sin(along * 9 - tick * 0.35)
                    if wave < noise * 0.9 { continue }
                    let color = wave > 0.86 ? SkyColor.cellLilac : along + (noise - 0.5) * 0.4 > 0.5 ? SkyColor.cellBlue : SkyColor.cellViolet
                    drawing.add(x, y, color, size: cell)
                }
            }
            drawing.draw(in: context)
        }
    }
}

/// One surface dissolving into the next. It does not move.
public struct SkyDissolve: View {
    public var color: Color
    public var cell: CGFloat
    public var rows: Int

    public init(color: Color = SkyColor.cellViolet, cell: CGFloat = 4, rows: Int = 8) { (self.color, self.cell, self.rows) = (color, cell, rows) }

    public var body: some View {
        Canvas { [color, cell, rows] context, size in
            var drawing = SkyCells()
            for y in 0..<rows {
                for x in 0..<Int((size.width / cell).rounded(.up)) where (Double(y) + 0.6) / (Double(rows) + 0.4) > SkyDither.threshold(x, y) {
                    drawing.add(x, y, color, size: cell)
                }
            }
            drawing.draw(in: context)
        }
        .frame(height: cell * CGFloat(rows))
        .accessibilityHidden(true)
    }
}
