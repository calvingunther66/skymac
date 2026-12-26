// The cursor and its states. The shape is DeskDive's arrow (src/overlay/macos/stage.m,
// copyright (c) 2026 DeskDive contributors, MIT OR Apache-2.0), redrawn on a 12 x 12 grid.
import AppKit
import SwiftUI

/// What skymac is doing. The shape says it as well as the colour.
public enum SkyState: String, CaseIterable, Sendable {
    case idle, listening, thinking, remembering, speaking, acting, waiting, watching, stopped

    public var label: String {
        switch self {
        case .idle: "Idle"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .remembering: "Remembering"
        case .speaking: "Speaking"
        case .acting: "Working"
        case .waiting: "Waiting for your answer"
        case .watching: "Watching what you do"
        case .stopped: "Stopped"
        }
    }

    /// Seconds between two drawings, or nil when nothing moves by itself.
    fileprivate var beat: Double? {
        switch self {
        case .thinking: 0.12
        case .watching: 0.6
        default: nil
        }
    }
}

/// The arrow, 15 cells square with its rim. The tip is one cell in from the top left.
/// Only thinking and watching run a timeline, and only while they are on screen.
public struct SkyCursor: View {
    public var state: SkyState
    /// The side of one cell, in points. Use 1, 2, 3 or 4, so that cells stay sharp.
    public var cell: CGFloat
    /// How loud the voice is, from 0 to 1, for listening.
    public var level: Double

    public init(state: SkyState, cell: CGFloat = 2, level: Double = 0) { (self.state, self.cell, self.level) = (state, cell, level) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale

    public var body: some View {
        Group {
            if let beat = state.beat, !reduceMotion {
                TimelineView(.periodic(from: .now, by: beat)) { timeline in
                    arrow(tick: Int(timeline.date.timeIntervalSinceReferenceDate / beat))
                }
            } else {
                arrow(tick: 0)
            }
        }
        .frame(width: 15 * cell, height: 15 * cell)
        .accessibilityElement()
        .accessibilityLabel("skymac")
        .accessibilityValue(state.label)
    }

    private func arrow(tick: Int) -> some View {
        let loud = reduceMotion ? min(level, 0.4) : level
        // Not a Canvas: one that keeps changing goes to the GPU, and that takes 28 MB.
        let size = cell * scale
        return Image(decorative: SkyArrow.cells(state, tick: tick, level: loud, size: size).image(side: Int(15 * size)), scale: scale)
    }
}

public enum SkyArrow {
    /// The first and last filled cell of each row.
    private static let rows = [
        (0, 1), (0, 4), (1, 7), (1, 11), (1, 9), (2, 7), (2, 5), (2, 5), (3, 4), (3, 4), (3, 3), (3, 3),
    ]

    public struct Cell: Hashable, Sendable {
        public var x, y: Int
        public init(x: Int, y: Int) { (self.x, self.y) = (x, y) }
    }

    public static let body: [Cell] = rows.enumerated().flatMap { y, row in (row.0...row.1).map { Cell(x: $0, y: y) } }

    /// The cells around some others, corners too.
    public static func rim(of cells: Set<Cell>) -> Set<Cell> {
        var rim: Set<Cell> = []
        for cell in cells {
            for dy in -1...1 { for dx in -1...1 { rim.insert(Cell(x: cell.x + dx, y: cell.y + dy)) } }
        }
        return rim.subtracting(cells)
    }

    /// The mark in the notch of the arrow, 5 x 5.
    private static func badge(_ state: SkyState, tick: Int, level: Double) -> [String] {
        switch state {
        case .waiting: [".###.", "...##", "..##.", ".....", "..##."]
        case .stopped: [".....", ".####", ".####", ".####", ".####"]
        case .remembering: [".....", "..#.#", ".#.#.", "..#.#", "....."]
        case .speaking: [".....", "..#..", "#.#.#", "..#..", "....."]
        case .watching: tick % 3 == 2 ? [] : [".....", "..###", "..###", "..###", "....."]
        case .listening:
            (0..<5).map { y in
                (0..<5).map { x in
                    let height = 1 + (level * [2.6, 4, 2][min(x / 2, 2)]).rounded()
                    return x % 2 == 0 && Double(5 - y) <= height ? "#" : "."
                }.joined()
            }
        case .idle, .thinking, .acting: []
        }
    }

    private static func fill(_ state: SkyState, _ x: Int, _ y: Int, tick: Int) -> Color {
        let noise = SkyDither.threshold(x, y)
        switch state {
        case .idle, .watching: return .white
        case .stopped: return SkyColor.rest
        case .remembering: return Double(x + y) / 22 + (noise - 0.5) * 0.5 > 0.45 ? SkyColor.cellBlue : SkyColor.cellSky
        case .speaking: return coolCell(x, y, noise)
        case .thinking:
            let wave = 0.5 + 0.5 * sin(Double(x + y) * 0.42 - Double(tick % 10_000) * 0.55)
            if wave + (noise - 0.5) * 0.7 > 0.72 { return SkyColor.cellLilac }
            return coolCell(x, y, noise)
        case .listening, .acting, .waiting:
            let depth = Double(x + y) / 16 + (noise - 0.5) * 0.55
            return depth < 0.35 ? SkyColor.actLight : depth < 0.78 ? SkyColor.act : SkyColor.actDeep
        }
    }

    private static func coolCell(_ x: Int, _ y: Int, _ noise: Double) -> Color {
        Double(x - y) / 18 + noise > 0.5 ? SkyColor.cellBlue : SkyColor.cellViolet
    }

    public static func cells(_ state: SkyState, tick: Int, level: Double, size: CGFloat) -> SkyCells {
        var drawing = SkyCells()
        var taken = Set(body)
        for cell in body { drawing.add(cell.x + 1, cell.y + 1, fill(state, cell.x, cell.y, tick: tick), size: size) }
        let mark =
            switch state {
            case .stopped: SkyColor.rest
            case .remembering: SkyColor.cellBlue
            case .speaking: SkyColor.cellViolet
            default: SkyColor.act
            }
        for (y, row) in badge(state, tick: tick, level: level).enumerated() {
            for (x, character) in row.enumerated() where character == "#" {
                let cell = Cell(x: x + 8, y: y + 8)
                taken.insert(cell)
                drawing.add(cell.x + 1, cell.y + 1, mark, size: size)
            }
        }
        let edge = state == .idle ? SkyColor.rest : state == .watching ? SkyColor.cellViolet : .white
        for cell in rim(of: taken) { drawing.add(cell.x + 1, cell.y + 1, edge, size: size) }
        return drawing
    }
}

/// The menu bar image: an outline at rest, filled while Claude works. It is a template, so
/// macOS colours it, and contentTintColor still works.
public enum SkyGlyph {
    @MainActor public static func image(working: Bool) -> NSImage {
        let cells = working ? Set(SkyArrow.body) : SkyArrow.rim(of: Set(SkyArrow.body))
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            NSColor.black.setFill()
            for cell in cells { NSRect(x: cell.x + 2, y: cell.y + 2, width: 1, height: 1).fill() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = working ? "skymac, working" : "skymac"
        return image
    }
}
