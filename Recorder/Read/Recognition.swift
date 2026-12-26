import CoreGraphics
import Foundation
import Vision

// The recognition itself, shared by the app and the reading helper so that both give the same results.

public struct ReadRequest: Codable, Sendable, Equatable {
    public var width, height, bytesPerRow: Int
    public var languages: [String]
    public var fast, correction, background: Bool
    /// Vision's own coordinates: 0 to 1, from the bottom left.
    public var region: CGRect
    public var minimumConfidence: Float
    /// How many bytes of pixels follow.
    public var bytes = 0

    public init(
        width: Int, height: Int, bytesPerRow: Int, languages: [String], fast: Bool, correction: Bool, background: Bool,
        region: CGRect, minimumConfidence: Float
    ) {
        (self.width, self.height, self.bytesPerRow, self.languages) = (width, height, bytesPerRow, languages)
        (self.fast, self.correction, self.background, self.region) = (fast, correction, background, region)
        self.minimumConfidence = minimumConfidence
    }

    public func visionRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = correction
        request.preferBackgroundProcessing = background
        request.regionOfInterest = region
        return request
    }

    public func lines(of request: VNRecognizeTextRequest) -> [ReadLine] {
        (request.results ?? []).compactMap { observation in
            guard observation.confidence >= minimumConfidence, let text = observation.topCandidates(1).first?.string,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return ReadLine(text: text, confidence: observation.confidence, box: observation.boundingBox)
        }
    }
}

public struct ReadLine: Codable, Sendable, Equatable {
    public let text: String
    public let confidence: Float
    /// As Vision gives it: 0 to 1 within the region, from the bottom left.
    public let box: CGRect

    public init(text: String, confidence: Float, box: CGRect) { (self.text, self.confidence, self.box) = (text, confidence, box) }
}

/// BGRA pixels as the image Vision reads.
public enum ReadImage {
    /// Larger frames are scaled down first, so that they never pay the full surface.
    public static let maxDimension = 2560
    public static let colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()
    public static let bitmapInfo = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

    public static func make(from data: Data, width: Int, height: Int, bytesPerRow: Int) -> CGImage? {
        guard let full = bridge(data, width, height, bytesPerRow) else { return nil }
        let longest = max(width, height)
        guard longest > maxDimension else { return full }
        let scale = Double(maxDimension) / Double(longest)
        let target = (width: max(1, Int(Double(width) * scale)), height: max(1, Int(Double(height) * scale)))
        guard let context = CGContext(
            data: nil, width: target.width, height: target.height, bitsPerComponent: 8, bytesPerRow: target.width * 4,
            space: colorSpace, bitmapInfo: bitmapInfo.rawValue)
        else { return full }
        context.interpolationQuality = .medium
        context.draw(full, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
        return context.makeImage() ?? full
    }

    private static func bridge(_ data: Data, _ width: Int, _ height: Int, _ bytesPerRow: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: colorSpace,
            bitmapInfo: bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// What the helper sends back.
struct ReadReply: Codable {
    var lines: [ReadLine]?
    var error: String?
}
