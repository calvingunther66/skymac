import Foundation
import RecorderShared

/// Implementation of frame deduplication using simple pixel sampling
/// Conforms to DeduplicationProtocol from Shared/Protocols
public struct FrameDeduplicator: DeduplicationProtocol {

    // MARK: - Initialization

    public init() {}

    // MARK: - DeduplicationProtocol

    /// Check if a frame should be kept based on similarity to reference frame
    /// - Parameters:
    ///   - frame: The new frame to evaluate
    ///   - reference: The reference frame to compare against (nil means always keep)
    ///   - threshold: Similarity threshold (0-1, where 1.0 means identical)
    /// - Returns: True if frame should be kept, false if it's basically the same (duplicate)
    public func shouldKeepFrame(
        _ frame: CapturedFrame,
        comparedTo reference: CapturedFrame?,
        threshold: Double
    ) -> Bool {
        // Always keep if there's no reference
        guard let reference = reference else { return true }

        // Quick size check - if dimensions changed, definitely keep
        if frame.width != reference.width || frame.height != reference.height {
            return true
        }

        // Check if frames are basically identical
        let similarity = computeSimilarity(frame, reference)

        // If similarity is at or below threshold, keep the frame (it changed enough)
        // threshold 0.997 → keep if similarity <= 0.997 (frames are different enough)
        return similarity <= threshold
    }

    /// Compute a perceptual hash for a frame
    /// - Parameter frame: The frame to hash
    /// - Returns: 64-bit hash value
    public func computeHash(for frame: CapturedFrame) -> UInt64 {
        // Simple checksum of sampled pixels
        var hash: UInt64 = 0
        let sampleSize = 64

        frame.imageData.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let baseAddress = bytes.baseAddress else { return }
            let pixels = baseAddress.assumingMemoryBound(to: UInt8.self)

            let totalPixels = frame.width * frame.height
            let step = max(1, totalPixels / sampleSize)

            for linearIdx in stride(from: 0, to: totalPixels, by: step).prefix(sampleSize) {
                // CAP-01: Compute row/col from the linear index, then apply bytesPerRow
                // to correctly address padded image buffers.
                let row = linearIdx / frame.width
                let col = linearIdx % frame.width
                let offset = (row * frame.bytesPerRow) + (col * 4)
                if offset + 2 < frame.imageData.count {
                    let r = UInt64(pixels[offset + 2])
                    let g = UInt64(pixels[offset + 1])
                    let b = UInt64(pixels[offset])
                    hash = hash &+ (r &+ g &+ b)
                }
            }
        }

        return hash
    }

    /// Compute similarity score between two frames
    /// - Parameters:
    ///   - frame1: First frame
    ///   - frame2: Second frame
    /// - Returns: Similarity score from 0.0 (completely different) to 1.0 (identical)
    public func computeSimilarity(
        _ frame1: CapturedFrame,
        _ frame2: CapturedFrame
    ) -> Double {
        computeSimilarity(FrameSamples(frame1), FrameSamples(frame2))
    }

    /// The same, on the pixels it looks at.
    func computeSimilarity(_ samples1: FrameSamples, _ samples2: FrameSamples) -> Double {
        guard samples1.width == samples2.width, samples1.height == samples2.height else {
            return 0.0 // Completely different
        }
        let count = min(samples1.pixels.count, samples2.pixels.count)
        guard count > 0 else { return 0.0 }
        var matching = 0
        for (a, b) in zip(samples1.pixels, samples2.pixels) {
            // Check if pixels are very similar (within 5% tolerance): 13 ≈ 5% of 255
            if abs(Int(a.x) - Int(b.x)) < 13, abs(Int(a.y) - Int(b.y)) < 13, abs(Int(a.z) - Int(b.z)) < 13 {
                matching += 1
            }
        }
        return Double(matching) / Double(count)
    }
}

/// About 10,000 pixels of a frame, in a uniform grid. The last kept frame is remembered as these 40 KB instead
/// of the 16 MB of the whole frame.
struct FrameSamples: Sendable {
    let width: Int
    let height: Int
    /// Blue, green, red.
    let pixels: [SIMD3<UInt8>]

    init(_ frame: CapturedFrame) {
        width = frame.width
        height = frame.height
        guard frame.width > 0, frame.height > 0 else {
            pixels = []
            return
        }
        let (stepX, stepY) = Self.steps(width: frame.width, height: frame.height)

        var pixels: [SIMD3<UInt8>] = []
        pixels.reserveCapacity((frame.width / stepX + 1) * (frame.height / stepY + 1))
        frame.imageData.withUnsafeBytes { bytes in
            for row in stride(from: 0, to: frame.height, by: stepY) {
                for column in stride(from: 0, to: frame.width, by: stepX) {
                    // CAP-01: rows can be padded, so use bytesPerRow instead of width * 4.
                    let offset = row * frame.bytesPerRow + column * 4
                    guard offset + 2 < bytes.count else { continue }
                    pixels.append(SIMD3(bytes[offset], bytes[offset + 1], bytes[offset + 2]))
                }
            }
        }
        self.pixels = pixels
    }

    /// Distances between the pixels that are looked at.
    static func steps(width: Int, height: Int) -> (x: Int, y: Int) {
        let target = 10_000.0
        let aspectRatio = Double(width) / Double(height)
        let rows = max(1, Int((target / aspectRatio).squareRoot()))
        let columns = max(1, Int(Double(rows) * aspectRatio))
        return (max(1, width / columns), max(1, height / rows))
    }

    var byteCount: Int { pixels.count * MemoryLayout<SIMD3<UInt8>>.stride }
}
