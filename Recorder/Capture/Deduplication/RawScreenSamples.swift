import CoreGraphics
import Foundation
import RecorderShared

/// A screenshot as macOS gave it, already masked. Its pixels are converted only if it is not a duplicate.
struct CapturedScreen: Sendable {
    /// The finished frame, still without pixels. With them if `image` is nil.
    let frame: CapturedFrame
    var image: CGImage?
    /// The windows that were hidden in it.
    var maskedWindows: Set<CGWindowID> = []
}

/// Finds duplicates before the costly conversion, and never one that `FrameDeduplicator` would keep.
///
/// `FrameDeduplicator` compares about 10,000 pixels of the converted picture. Each of them is made from a few raw pixels around the same place.
/// This remembers those raw pixels of the last kept screen and counts the places where any of them changed, however little. A place without a
/// change gives the same converted pixel. So there are never fewer changed places here than there, and "still similar enough" here means it is
/// there too. For every other screen this says nothing, and `FrameDeduplicator` decides.
final class RawScreenSamples {
    struct Shape: Equatable {
        let width, height, bytesPerRow: Int
        let format: UInt32
        let intent: CGColorRenderingIntent
        let colorSpace: CGColorSpace
        let frameWidth, frameHeight: Int
        let displayID: UInt32
        let maskedWindows: Set<CGWindowID>
        /// Raw pixels on each side of a place that count as part of it. Measured, the conversion looks 1 far, or 2 when it shrinks a picture to
        /// less than half.
        let reach: Int

        /// Nil for a picture that is not understood well enough.
        init?(_ screen: CapturedScreen) {
            guard let image = screen.image, image.bitsPerPixel == 32, image.bitsPerComponent == 8, !image.isMask, image.decode == nil,
                !image.bitmapInfo.contains(.floatComponents), let colorSpace = image.colorSpace,
                screen.frame.width > 0, screen.frame.height > 0
            else { return nil }
            width = image.width
            height = image.height
            bytesPerRow = image.bytesPerRow
            format = image.bitmapInfo.rawValue
            intent = image.renderingIntent
            self.colorSpace = colorSpace
            frameWidth = screen.frame.width
            frameHeight = screen.frame.height
            displayID = screen.frame.metadata.displayID
            maskedWindows = screen.maskedWindows
            reach = Int(max(Double(width) / Double(frameWidth), Double(height) / Double(frameHeight)).rounded(.up))
            guard reach >= 1, width > 2 * reach, height > 2 * reach, bytesPerRow >= width * 4 else { return nil }
        }

        /// The first raw pixel of each place, across or down.
        func starts(_ raw: Int, _ converted: Int, step: Int) -> [Int] {
            stride(from: 0, to: converted, by: step).map { place in
                let middle = Int((Double(place) + 0.5) * Double(raw) / Double(converted))
                return min(max(middle - reach, 0), raw - (2 * reach + 1))
            }
        }
    }

    private var shape: Shape?
    /// The places one after another, each row by row. About 1 MB, used again for every kept screen.
    private var pixels: [UInt8] = []

    func forget() { shape = nil }

    func remember(_ screen: CapturedScreen) {
        shape = nil
        guard let new = Shape(screen), let data = Self.bytes(of: screen, new) else { return }
        pixels.removeAll(keepingCapacity: true)
        _ = data.withUnsafeBytes { raw in
            Self.eachPlace(in: new) { start, rowLength in
                for row in 0...(2 * new.reach) {
                    let from = start + row * new.bytesPerRow
                    pixels.append(contentsOf: raw[from..<from + rowLength])
                }
                return true
            }
        }
        shape = new
    }

    /// How similar `screen` is to the remembered one at the least, if that is above `threshold`. Nil says nothing at all.
    func similarity(of screen: CapturedScreen, above threshold: Double) -> Double? {
        guard let shape, let new = Shape(screen), new == shape, let data = Self.bytes(of: screen, new) else { return nil }
        var places = 0
        var changed = 0
        let steps = FrameSamples.steps(width: new.frameWidth, height: new.frameHeight)
        let total = ((new.frameWidth - 1) / steps.x + 1) * ((new.frameHeight - 1) / steps.y + 1)
        func similarity() -> Double { Double(total - changed) / Double(total) }
        let finished = data.withUnsafeBytes { raw in
            pixels.withUnsafeBytes { kept in
                Self.eachPlace(in: new) { start, rowLength in
                    var at = places * rowLength * (2 * new.reach + 1)
                    places += 1
                    for row in 0...(2 * new.reach) {
                        if memcmp(raw.baseAddress! + start + row * new.bytesPerRow, kept.baseAddress! + at, rowLength) != 0 {
                            changed += 1
                            return similarity() > threshold
                        }
                        at += rowLength
                    }
                    return true
                }
            }
        }
        guard finished, places == total, similarity() > threshold else { return nil }
        return similarity()
    }

    /// Calls `body` with the offset of each place and the length of its rows until it returns false.
    @discardableResult
    static func eachPlace(in shape: Shape, _ body: (Int, Int) -> Bool) -> Bool {
        let steps = FrameSamples.steps(width: shape.frameWidth, height: shape.frameHeight)
        let columns = shape.starts(shape.width, shape.frameWidth, step: steps.x)
        let rowLength = (2 * shape.reach + 1) * 4
        for row in shape.starts(shape.height, shape.frameHeight, step: steps.y) {
            for column in columns where !body(row * shape.bytesPerRow + column * 4, rowLength) { return false }
        }
        return true
    }

    private static func bytes(of screen: CapturedScreen, _ shape: Shape) -> CFData? {
        guard let data = screen.image?.dataProvider?.data, CFDataGetLength(data) >= shape.bytesPerRow * (shape.height - 1) + shape.width * 4 else {
            return nil
        }
        return data
    }
}

private extension CFData {
    func withUnsafeBytes<Result>(_ body: (UnsafeRawBufferPointer) -> Result) -> Result {
        body(UnsafeRawBufferPointer(start: CFDataGetBytePtr(self), count: CFDataGetLength(self)))
    }
}
