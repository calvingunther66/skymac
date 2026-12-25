import CoreML
import Foundation

/// The model behind `FrameClassifier`: Google's EmbeddingGemma 2 (text half, unchanged) with small answer layers
/// trained on the owner's screens. Made by `uv run frame-model export` in ml/frame-model.
struct FrameModel: @unchecked Sendable {
    struct Settings: Decodable, Sendable {
        let format: Int
        let version: String
        let names: [String]
        /// How sure the model must be of an activity. One that is missing here is never believed.
        let believed: [String: Double]
        let length, hidden, size: Int
        let pad, begin, end: UInt32
        let special: [String: UInt32]
    }

    struct Answer: Sendable {
        let guess: String
        let confidence: Double
        let sensitive: Double
        /// For the comparison with the next screen.
        let vector: [Float]
    }

    struct Unusable: Error { let reason: String }

    let settings: Settings
    private let pieces: WordPieces
    private let words: Data
    private let encoder: MLModel
    private let sameTask: MLModel

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.calvingunther66.skymac/frame-classifier")
    }

    /// Slow the first time, when macOS prepares the model for the Neural Engine.
    static func load(from folder: URL) async throws -> FrameModel {
        let settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: folder.appendingPathComponent("model.json")))
        guard settings.format == 1 else { throw Unusable(reason: "format \(settings.format)") }
        let table = try Data(contentsOf: folder.appendingPathComponent("words.bin"), options: .alwaysMapped)
        guard !table.isEmpty, table.count % (settings.hidden * 2) == 0 else { throw Unusable(reason: "word table") }
        let neural = MLModelConfiguration(), plain = MLModelConfiguration()
        neural.computeUnits = .cpuAndNeuralEngine
        plain.computeUnits = .cpuOnly
        return FrameModel(
            settings: settings,
            pieces: try WordPieces(
                data: Data(contentsOf: folder.appendingPathComponent("tokenizer.bin"), options: .alwaysMapped), special: settings.special),
            words: table,
            encoder: try await MLModel.load(contentsOf: folder.appendingPathComponent("Encoder.mlmodelc"), configuration: neural),
            sameTask: try await MLModel.load(contentsOf: folder.appendingPathComponent("SameTask.mlmodelc"), configuration: plain))
    }

    func ids(of text: String) -> [UInt32] {
        [settings.begin] + pieces.ids(of: text).prefix(settings.length - 2) + [settings.end]
    }

    func answer(_ text: String) async throws -> Answer {
        let ids = ids(of: text)
        let input = try MLMultiArray(shape: [1, settings.length as NSNumber, settings.hidden as NSNumber], dataType: .float16)
        let mask = try MLMultiArray(shape: [1, settings.length as NSNumber], dataType: .float16)
        let rows = words.count / (settings.hidden * 2)
        guard ids.allSatisfy({ $0 < rows }) else { throw Unusable(reason: "word outside the table") }
        let scale = Float(settings.hidden).squareRoot()
        words.withUnsafeBytes { table in
            let out = input.dataPointer.assumingMemoryBound(to: Float16.self)
            let isWord = mask.dataPointer.assumingMemoryBound(to: Float16.self)
            for n in 0..<settings.length {
                let row = Int(n < ids.count ? ids[n] : settings.pad) * settings.hidden * 2
                isWord[n] = n < ids.count ? 1 : 0
                for k in 0..<settings.hidden {
                    // The table holds the upper half of each 32-bit number.
                    let half = UInt16(littleEndian: table.loadUnaligned(fromByteOffset: row + k * 2, as: UInt16.self))
                    out[n * settings.hidden + k] = Float16(Float(bitPattern: UInt32(half) << 16) * scale)
                }
            }
        }
        let result = try await encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["words": input, "mask": mask]))
        let vector = try numbers(result, "vector"), scores = try numbers(result, "activity"), secret = try numbers(result, "sensitive")
        guard scores.count == settings.names.count, vector.count == settings.size, secret.count == 1,
            let top = scores.max(), let best = scores.firstIndex(of: top), (vector + scores + secret).allSatisfy(\.isFinite)
        else { throw Unusable(reason: "answer") }
        let total = scores.reduce(0) { $0 + exp(Double($1 - top)) }
        return Answer(
            guess: settings.names[best], confidence: 1 / total, sensitive: 1 / (1 + exp(-Double(secret[0]))), vector: vector)
    }

    /// How likely it is that the person is still doing the same thing as on the earlier screen.
    func isSameTask(_ new: [Float], _ old: [Float], seconds: Double, sameApp: Bool) async throws -> Double {
        func array(_ values: [Float]) -> MLMultiArray { MLMultiArray(MLShapedArray(scalars: values, shape: [1, values.count])) }
        let result = try await sameTask.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "new": array(new), "old": array(old), "extra": array([Float(log1p(max(0, seconds))), sameApp ? 1 : 0]),
        ]))
        guard let value = try numbers(result, "same_task").first, value.isFinite else { throw Unusable(reason: "answer") }
        return Double(value)
    }

    /// Copies, since the Neural Engine may leave gaps between the numbers.
    private func numbers(_ result: MLFeatureProvider, _ name: String) throws -> [Float] {
        guard let array = result.featureValue(for: name)?.multiArrayValue else { throw Unusable(reason: "no \(name)") }
        return array.dataType == .float16 ? MLShapedArray<Float16>(array).scalars.map(Float.init) : MLShapedArray<Float>(array).scalars
    }
}
