import AppKit
import SkymacCore
import Vision

/// Recognises words in a picture with Apple's Vision, on this Mac. It keeps no picture and no word.
///
/// The settings are the recorder's, so that both use one model. On the first use after a new build macOS prepares it for about 35 s.
/// The recorder found that cancelling that starts it over the next time. So nothing is cancelled here: whoever waits gives up, it goes on
/// alone, and nothing new starts until it is done.
@MainActor
final class WordReader {
    /// Where the words are goes from 0 to 1 in the picture, from its top left. Nil if it failed, which does not say that nothing is written there.
    typealias Recognize = @Sendable (CGImage) -> [DrawnWord]?

    private let recognize: Recognize
    private(set) var isWarm = false
    private var isBusy = false

    init(_ recognize: @escaping Recognize = WordReader.words) { self.recognize = recognize }

    /// With an image of its own, so that no picture of the screen is held while macOS prepares.
    func warm() async -> Bool {
        if isWarm { return true }
        guard !isBusy, let sample = Self.sample() else { return false }
        isBusy = true
        isWarm = await away { [recognize] in recognize(sample) } != nil
        isBusy = false
        return isWarm
    }

    /// In global points. Nil if it failed, or is still at work on another one. The picture is taken only once Vision is ready.
    func read(_ picture: @MainActor () async throws -> MaskedPicture) async -> [DrawnWord]? {
        guard await warm(), !isBusy, !Task.isCancelled else { return nil }
        isBusy = true
        defer { isBusy = false }
        guard let picture = try? await picture(), !Task.isCancelled else { return nil }
        let (image, area) = (picture.image, picture.area)
        return await away { [recognize] in recognize(image) }?.map { word in
            let frame = word.frame
            return DrawnWord(word.text, CGRect(x: area.minX + frame.minX * area.width, y: area.minY + frame.minY * area.height, width: frame.width * area.width, height: frame.height * area.height))
        }
    }

    // MARK: Vision

    /// Blocks until it is done.
    nonisolated static func words(in image: CGImage) -> [DrawnWord]? {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return nil }
            return (request.results ?? []).compactMap { $0.topCandidates(1).first }.flatMap { line in
                // One line can go over several controls, so each word has its own place.
                line.string.split(separator: " ").compactMap { word in
                    guard let box = try? line.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox else { return nil }
                    return DrawnWord(String(word), CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
                }
            }
        }
    }

    private static func sample() -> CGImage? {
        guard
            let context = CGContext(
                data: nil, width: 240, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 80))
        context.textPosition = CGPoint(x: 40, y: 28)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "skymac", attributes: [.font: NSFont.systemFont(ofSize: 32)])), context)
        return context.makeImage()
    }
}
