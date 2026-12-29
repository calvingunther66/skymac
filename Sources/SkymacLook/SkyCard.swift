import AppKit
import SwiftUI

/// A rectangle whose corners step in whole cells.
public struct SkySteppedRectangle: InsettableShape {
    public var cell: CGFloat
    public var steps: Int
    public var inset: CGFloat

    public init(cell: CGFloat = 4, steps: Int = 2, inset: CGFloat = 0) {
        (self.cell, self.steps, self.inset) = (cell, steps, inset)
    }

    public func inset(by amount: CGFloat) -> SkySteppedRectangle {
        var shape = self
        shape.inset += amount
        return shape
    }

    public func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: inset, dy: inset)
        guard box.width > 0, box.height > 0 else { return Path() }
        // One quarter, from the left edge to the top edge. The others mirror it.
        var corner: [CGPoint] = []
        for step in 0..<steps {
            let (x, y) = (CGFloat(step) * cell, CGFloat(steps - step) * cell)
            corner += [CGPoint(x: x, y: y), CGPoint(x: x + cell, y: y)]
        }
        corner.append(CGPoint(x: CGFloat(steps) * cell, y: 0))
        var points = corner.map { CGPoint(x: box.minX + $0.x, y: box.minY + $0.y) }
        points += corner.reversed().map { CGPoint(x: box.maxX - $0.x, y: box.minY + $0.y) }
        points += corner.map { CGPoint(x: box.maxX - $0.x, y: box.maxY - $0.y) }
        points += corner.reversed().map { CGPoint(x: box.minX + $0.x, y: box.maxY - $0.y) }
        return Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
    }
}

/// Square at the top, where it hangs from the screen's edge, and stepped at the bottom corners.
public struct SkyNotchShape: Shape {
    public var cell: CGFloat
    public var steps: Int

    public init(cell: CGFloat = 4, steps: Int = 2) { (self.cell, self.steps) = (cell, steps) }

    public func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        // From the left edge down to the bottom edge. The other corner mirrors it.
        var corner: [CGPoint] = []
        for step in 0..<steps {
            let (x, y) = (CGFloat(step) * cell, CGFloat(steps - step) * cell)
            corner += [CGPoint(x: x, y: y), CGPoint(x: x + cell, y: y)]
        }
        corner.append(CGPoint(x: CGFloat(steps) * cell, y: 0))
        var points = [CGPoint(x: rect.minX, y: rect.minY)]
        points += corner.map { CGPoint(x: rect.minX + $0.x, y: rect.maxY - $0.y) }
        points += corner.reversed().map { CGPoint(x: rect.maxX - $0.x, y: rect.maxY - $0.y) }
        points.append(CGPoint(x: rect.maxX, y: rect.minY))
        return Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
    }
}

/// The notch's edge: one cell wide at the sides and the bottom, none on top. Fill it even-odd.
public struct SkyNotchEdge: Shape {
    public var cell: CGFloat

    public init(cell: CGFloat = 4) { self.cell = cell }

    public func path(in rect: CGRect) -> Path {
        var path = SkyNotchShape(cell: cell).path(in: rect)
        path.addPath(SkyNotchShape(cell: cell).path(in: CGRect(x: rect.minX + cell, y: rect.minY, width: rect.width - 2 * cell, height: rect.height - cell)))
        return path
    }
}

/// Why a card has a pixel edge. An ordinary window has none.
public enum SkyCardEdge: Sendable {
    /// It waits for the person's answer.
    case asking
    /// Something skymac learned: a skill, or a moment from History.
    case learned
    /// Nothing to answer.
    case quiet

    public var color: Color {
        switch self {
        case .asking: SkyColor.act
        case .learned: SkyColor.think
        case .quiet: SkyColor.line
        }
    }
}

extension View {
    /// A system material with a fill, inside an edge of cells. It is not glass: the bevel of
    /// glass and a stepped edge get in each other's way. The content keeps its own padding,
    /// and native controls stay native. It is opaque with Reduce Transparency, and its edge
    /// takes the text's colour with Increase Contrast.
    public func skyCard(_ edge: SkyCardEdge, cell: CGFloat = 4) -> some View {
        modifier(SkySurface(edge: edge, cell: cell))
    }
}

private struct SkySurface: ViewModifier {
    let edge: SkyCardEdge
    let cell: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = SkySteppedRectangle(cell: cell)
        content
            .background(isOpaque ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .textBackgroundColor).opacity(0.7), in: shape)
            .background(isOpaque ? AnyShapeStyle(.clear) : AnyShapeStyle(.regularMaterial), in: shape)
            .overlay {
                SkyEdge(cell: cell).fill(contrast == .increased ? .primary : edge.color, style: FillStyle(eoFill: true))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

/// The ring one cell wide that a stepped rectangle has inside it.
public struct SkyEdge: Shape {
    public var cell: CGFloat

    public init(cell: CGFloat = 4) { self.cell = cell }

    public func path(in rect: CGRect) -> Path {
        var path = SkySteppedRectangle(cell: cell).path(in: rect)
        path.addPath(SkySteppedRectangle(cell: cell, inset: cell).path(in: rect))
        return path
    }
}
