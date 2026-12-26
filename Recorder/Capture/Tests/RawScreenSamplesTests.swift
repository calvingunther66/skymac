import CoreGraphics
import CoreText
import RecorderShared
import XCTest
@testable import RecorderCapture

/// The check on raw pixels may only drop what the check on converted pixels drops too. All pictures here are drawn by the test.
final class RawScreenSamplesTests: XCTestCase {
    private let capture = CGWindowListCapture()

    /// Pairs like those a screen makes, each with the answer of both checks.
    func testNeverDropsWhatTheOldCheckKeeps() async throws {
        var early = 0
        var later = 0
        var lines: [String] = []
        for dark in [false, true] {
            let first = try picture(dark: dark)
            for (name, change) in changes(dark: dark) {
                let second = try picture(dark: dark, change)
                let result = try await compare(first, second)
                lines.append("\(dark ? "dark " : "light") \(name): at least \(result.floor.map { String(format: "%.4f", $0) } ?? "-"), old \(String(format: "%.4f", result.old))")
                for threshold in [0.9, 0.98, 0.9885, 0.9985, 0.9999] {
                    let drops = try await drops(first, second, threshold: threshold)
                    if drops { XCTAssertGreaterThan(result.old, threshold, name) }
                    if result.old > threshold { if drops { early += 1 } else { later += 1 } }
                }
            }
        }
        print(lines.joined(separator: "\n"))
        print("duplicates found before converting: \(early), after: \(later)")
        XCTAssertGreaterThan(early, later)
    }

    /// Random patches of noise, from one pixel to large ones, on noise: the old check never sees more changes than the new one.
    func testCountsAtLeastAsManyChangesOnNoise() async throws {
        var random = SystemRandomNumberGenerator()
        for (width, height) in [(3274, 300), (5120, 400), (6016, 420), (1900, 300), (300, 3000)] {
            let first = noise(width, height)
            for _ in 0..<12 {
                var second = first
                for _ in 0..<Int.random(in: 1...40, using: &random) {
                    let w = Int.random(in: 1...60, using: &random), h = Int.random(in: 1...30, using: &random)
                    let x = Int.random(in: 0..<(width - w), using: &random), y = Int.random(in: 0..<(height - h), using: &random)
                    for row in y..<y + h {
                        for at in (row * width + x) * 4..<(row * width + x + w) * 4 where at % 4 != 3 { second[at] = .random(in: 0...255, using: &random) }
                    }
                }
                let result = try await compare(image(first, width, height), image(second, width, height))
                XCTAssertLessThanOrEqual(try XCTUnwrap(result.floor), result.old)
            }
        }
    }

    /// What the check stands on: a converted pixel depends on nothing outside its place. If a new macOS scales differently, this fails.
    func testAConvertedPixelDependsOnItsPlaceOnly() async throws {
        for (width, height) in [(3274, 2048), (2560, 1600), (2561, 1601), (2940, 1912), (3456, 2234), (3840, 2160), (5120, 2880), (6016, 3384), (7680, 4320), (2048, 3274)] {
            let first = noise(width, height)
            var second = noise(width, height)
            let screen = try await screen(image(first, width, height))
            let shape = try XCTUnwrap(RawScreenSamples.Shape(screen))
            RawScreenSamples.eachPlace(in: shape) { start, rowLength in
                for row in 0...(2 * shape.reach) {
                    let from = start + row * shape.bytesPerRow
                    second.replaceSubrange(from..<from + rowLength, with: first[from..<from + rowLength])
                }
                return true
            }
            let other = try await self.screen(image(second, width, height))
            let one = await capture.convert(screen), two = await capture.convert(other)
            XCTAssertNotEqual(one?.imageData, two?.imageData)
            XCTAssertEqual(FrameSamples(try XCTUnwrap(one)).pixels, FrameSamples(try XCTUnwrap(two)).pixels, "\(width) x \(height)")
        }
    }

    /// The way the capture manager calls it. A frame without pixels would be a lost screen.
    func testTheConvertedFrameHasItsPixels() async throws {
        let backend: any ScreenCaptureBackend = capture
        for size in [(400, 300), (3274, 2048)] {
            let screen = try await screen(image(noise(size.0, size.1), size.0, size.1))
            let converted = await backend.convert(screen)
            let frame = try XCTUnwrap(converted)
            XCTAssertEqual(frame.imageData.count, frame.bytesPerRow * frame.height)
            XCTAssertGreaterThan(Set(frame.imageData.prefix(4000)).count, 50)
            let direct = await capture.convert(screen)
            XCTAssertEqual(direct?.imageData, frame.imageData)
        }
    }

    func testSaysNothingAboutAnotherKindOfPicture() async throws {
        let pixels = [UInt8](repeating: 90, count: 400 * 300 * 4)
        let kept = RawScreenSamples()
        let first = try await screen(image(pixels, 400, 300))
        XCTAssertNil(kept.similarity(of: first, above: 0))
        kept.remember(first)
        XCTAssertEqual(kept.similarity(of: first, above: 0.9999), 1)

        let others = [
            try await screen(image(pixels, 300, 400)),
            try await screen(image(pixels, 400, 300, space: CGColorSpace.displayP3)),
            try await screen(image(pixels, 400, 300, info: CGImageAlphaInfo.premultipliedLast.rawValue)),
            try await screen(image(pixels, 400, 300), display: 2),
            try await screen(image(pixels, 400, 300), masked: [7]),
            CapturedScreen(frame: first.frame, image: nil),
        ]
        for other in others { XCTAssertNil(kept.similarity(of: other, above: 0)) }
        kept.forget()
        XCTAssertNil(kept.similarity(of: first, above: 0))
    }

    // MARK: - Comparing

    private func compare(_ first: CGImage, _ second: CGImage) async throws -> (floor: Double?, old: Double) {
        let kept = RawScreenSamples()
        let one = try await screen(first), two = try await screen(second)
        kept.remember(one)
        let a = await capture.convert(one), b = await capture.convert(two)
        return (kept.similarity(of: two, above: -1), FrameDeduplicator().computeSimilarity(try XCTUnwrap(a), try XCTUnwrap(b)))
    }

    private func drops(_ first: CGImage, _ second: CGImage, threshold: Double) async throws -> Bool {
        let kept = RawScreenSamples()
        kept.remember(try await screen(first))
        return kept.similarity(of: try await screen(second), above: threshold) != nil
    }

    private func screen(_ image: CGImage, display: UInt32 = 1, masked: Set<CGWindowID> = []) async throws -> CapturedScreen {
        let size = CGWindowListCapture.convertedSize(of: image)
        return CapturedScreen(
            frame: CapturedFrame(
                imageData: Data(), width: size.width, height: size.height, bytesPerRow: size.width * 4, metadata: FrameMetadata(displayID: display)),
            image: image, maskedWindows: masked)
    }

    // MARK: - Pictures

    private func noise(_ width: Int, _ height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            arc4random_buf(raw.baseAddress!, raw.count)
            for at in stride(from: 3, to: raw.count, by: 4) { raw[at] = 255 }
        }
        return bytes
    }

    private func image(
        _ bytes: [UInt8], _ width: Int, _ height: Int, space: CFString = CGColorSpace.sRGB,
        info: UInt32 = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    ) -> CGImage {
        CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: space)!,
            bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true,
            intent: .defaultIntent)!
    }

    private typealias Change = (CGContext) -> Void

    /// Two windows with text on a coloured ground, 3274 x 2048 as on the owner's Mac.
    private func picture(dark: Bool, _ change: Change? = nil) throws -> CGImage {
        let width = 3274, height = 2048
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        let back = CGGradient(
            colorsSpace: nil, colors: [CGColor(red: 0.2, green: 0.1, blue: 0.5, alpha: 1), CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)] as CFArray,
            locations: nil)!
        context.drawLinearGradient(back, start: .zero, end: CGPoint(x: width, y: height), options: [])
        for window in [CGRect(x: 80, y: 120, width: 1900, height: 1700), CGRect(x: 1500, y: 300, width: 1600, height: 1300)] {
            context.setFillColor(gray: dark ? 0.12 : 0.98, alpha: 1)
            context.fill(window)
            for line in 0..<Int(window.height / 40) - 1 {
                write("The invented line \(line) of a page that nobody wrote, with 1234567890 and more", at: CGPoint(x: window.minX + 30, y: window.maxY - 60 - CGFloat(line) * 40), dark: dark, in: context)
            }
        }
        change?(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func write(_ text: String, at point: CGPoint, dark: Bool, size: CGFloat = 26, in context: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Menlo" as CFString, size, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: dark ? 0.9 : 0.1, alpha: 1),
        ]))
        context.textPosition = point
        CTLineDraw(line, context)
    }

    private func changes(dark: Bool) -> [(String, Change?)] {
        func fill(_ rect: CGRect, _ gray: CGFloat) -> Change {
            { context in
                context.setFillColor(gray: gray, alpha: 1)
                context.fill(rect)
            }
        }
        /// Moves the text of the front window up.
        func scroll(_ points: CGFloat) -> Change {
            { context in
                let window = CGRect(x: 1500, y: 300, width: 1600, height: 1300)
                guard let now = context.makeImage() else { return }
                context.saveGState()
                context.clip(to: window)
                context.draw(now, in: CGRect(x: 0, y: points, width: 3274, height: 2048))
                context.restoreGState()
            }
        }
        var all: [(String, Change?)] = [
            ("the same", nil),
            ("one letter", { self.write("x", at: CGPoint(x: 2900, y: 900), dark: dark, in: $0) }),
            ("one word", { self.write("wonderful", at: CGPoint(x: 2700, y: 900), dark: dark, in: $0) }),
            ("one large letter", { self.write("W", at: CGPoint(x: 2300, y: 900), dark: dark, size: 300, in: $0) }),
            ("cursor", fill(CGRect(x: 2901, y: 700, width: 3, height: 34), dark ? 1 : 0)),
            ("scrolled by one pixel", scroll(1)), ("scrolled by a line", scroll(40)), ("scrolled by half a page", scroll(620)),
            ("clock", { context in
                fill(CGRect(x: 3000, y: 2000, width: 250, height: 40), 0.5)(context)
                self.write("12:34:57", at: CGPoint(x: 3010, y: 2008), dark: dark, in: context)
            }),
            ("a little brighter", { context in
                context.setFillColor(gray: 1, alpha: 0.02)
                context.fill(CGRect(x: 0, y: 0, width: 3274, height: 2048))
            }),
            ("gradient over all", { context in
                let shade = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.3)] as CFArray, locations: nil)!
                context.drawLinearGradient(shade, start: .zero, end: CGPoint(x: 3274, y: 0), options: [])
            }),
            ("noise in a corner", { context in
                let bytes = self.noise(300, 200)
                context.draw(self.image(bytes, 300, 200), in: CGRect(x: 0, y: 0, width: 300, height: 200))
            }),
            ("noise all over", { context in
                context.setAlpha(0.1)
                context.draw(self.image(self.noise(3274, 2048), 3274, 2048), in: CGRect(x: 0, y: 0, width: 3274, height: 2048))
            }),
        ]
        // Around the threshold: 1.15 percent of the screen is about 278 x 278.
        for side in [8, 40, 120, 200, 250, 270, 278, 286, 300, 340, 500, 900] {
            all.append(("window of \(side)", fill(CGRect(x: 903, y: 701, width: side, height: side), 0.5)))
        }
        return all
    }
}
