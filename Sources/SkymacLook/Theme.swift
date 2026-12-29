// skymac's colours and its dither. See design/README.md.
//
// Warm means live: the microphone is open, a control is being pressed, or an answer is
// wanted. Cool means thinking or reading. Grey means nothing is happening.
import AppKit
import SwiftUI

public enum SkyColor {
    /// DeskDive's orange. For cells, outlines and marks, never for text.
    public static let act = Color(sky: 0xFF6B2C)
    /// The lit side of the cursor.
    public static let actLight = Color(sky: 0xFF8C45)
    /// The far side of the cursor.
    public static let actDeep = Color(sky: 0xF0501A)
    /// Behind white text: 4.85 to 1.
    public static let actFill = Color(sky: 0xC9441E)
    /// Orange words.
    public static let actText = Color(skyLight: 0xB83C12, dark: 0xFF8C55)

    /// Thinking, reading and learning, as text or an edge.
    public static let think = Color(skyLight: 0x5A3DE0, dark: 0xA08CFF)
    /// What is remembered, as text or an edge.
    public static let remember = Color(skyLight: 0x2F5AE0, dark: 0x7EA6FF)

    /// Cells of the cool dither. The same in light and dark, since cells always have a rim or a panel.
    public static let cellViolet = Color(sky: 0x6A4BF0)
    public static let cellLilac = Color(sky: 0xB3A4FF)
    public static let cellBlue = Color(sky: 0x3F6BF5)
    public static let cellSky = Color(sky: 0x6F93FF)

    /// The notch is dark in both looks: the dark paper, its ink and its quiet ink.
    public static let night = Color(sky: 0x100D26)
    public static let ink = Color(sky: 0xF1EFFF)
    public static let quiet = Color(sky: 0xB4ADD9)

    /// Nothing is happening.
    public static let rest = Color(sky: 0x7D779C)
    /// A hairline or a quiet edge. 3 to 1 or more on both papers.
    public static let line = Color(skyLight: 0x8B83C4, dark: 0x6A5FB0)
}

extension Color {
    /// What skymac draws on the screen uses the same orange as `SkyColor.act`.
    public static let agent = Color(.sRGB, red: 1, green: 107 / 255, blue: 44 / 255)
    /// Dark enough for white text.
    public static let agentFill = Color(.sRGB, red: 201 / 255, green: 68 / 255, blue: 30 / 255)

    fileprivate init(sky hex: UInt32) { self.init(nsColor: NSColor(sky: hex)) }

    fileprivate init(skyLight light: UInt32, dark: UInt32) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                NSColor(sky: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
            })
    }
}

extension NSColor {
    fileprivate convenience init(sky hex: UInt32) {
        self.init(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// An ordered 8 x 8 dither: each cell has its own threshold between 0 and 1.
public enum SkyDither {
    private static let table: [Double] = (0..<64).map { index in
        let (x, y) = (index % 8, index / 8)
        var value = 0
        for bit in 0..<3 {
            let (a, b) = (x >> bit & 1, y >> bit & 1)
            value |= ((a ^ b) << 1 | b) << (2 * (2 - bit))
        }
        return (Double(value) + 0.5) / 64
    }

    public static func threshold(_ x: Int, _ y: Int) -> Double { table[(y & 7) * 8 + (x & 7)] }
}

/// Collects cells by colour, so a drawing is a few fills and not hundreds.
public struct SkyCells {
    private var paths: [(color: Color, path: Path)] = []

    public init() {}

    public mutating func add(_ x: Int, _ y: Int, _ color: Color, size: CGFloat) {
        let cell = CGRect(x: CGFloat(x) * size, y: CGFloat(y) * size, width: size, height: size)
        if let index = paths.firstIndex(where: { $0.color == color }) {
            paths[index].path.addRect(cell)
        } else {
            paths.append((color, Path(cell)))
        }
    }

    public var colors: [Color] { paths.map(\.color) }

    public func draw(in context: GraphicsContext) {
        for (color, path) in paths { context.fill(path, with: .color(color)) }
    }

    /// `side` and the size of a cell in pixels.
    public func image(side: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setShouldAntialias(false)
        // Rows count from the top here, and from the bottom there.
        context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(side)))
        for (color, path) in paths {
            context.setFillColor(NSColor(color).cgColor)
            context.addPath(path.cgPath)
            context.fillPath()
        }
        return context.makeImage()!
    }
}
