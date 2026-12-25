import SwiftUI

/// A rectangle whose corners step in whole cells.
struct SkySteppedRectangle: InsettableShape {
    var cell: CGFloat = 4
    var steps = 2
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> SkySteppedRectangle {
        var shape = self
        shape.inset += amount
        return shape
    }

    func path(in rect: CGRect) -> Path {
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

/// Why a card has a pixel edge. An ordinary window has none.
enum SkyCardEdge {
    /// It waits for the person's answer.
    case asking
    /// Something skymac learned: a skill, or a moment from History.
    case learned
    /// Nothing to answer.
    case quiet

    var color: Color {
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
    /// and native controls stay native.
    func skyCard(_ edge: SkyCardEdge, cell: CGFloat = 4) -> some View {
        let shape = SkySteppedRectangle(cell: cell)
        return background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: shape)
            .background(.regularMaterial, in: shape)
            .overlay { SkyEdge(cell: cell).fill(edge.color, style: FillStyle(eoFill: true)).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

/// The ring one cell wide that a stepped rectangle has inside it.
struct SkyEdge: Shape {
    var cell: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        var path = SkySteppedRectangle(cell: cell).path(in: rect)
        path.addPath(SkySteppedRectangle(cell: cell, inset: cell).path(in: rect))
        return path
    }
}
