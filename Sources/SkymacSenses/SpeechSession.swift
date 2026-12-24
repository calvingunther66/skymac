// From DeskDive (src/models/speech/apple.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AVFoundation
import Speech

enum SpeechEvent: Sendable, Equatable {
    case downloading, ready
    /// All of the unsettled words so far. Replaces the last one.
    case partial(String)
    case settled(String)
    case failed(String)
}

struct SpeechFailure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

/// Apple's on-device transcriber, fed with 16 kHz mono samples.
final class SpeechSession: Sendable {
    static let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    let events: AsyncStream<SpeechEvent>
    private let sound: AsyncStream<[Int16]>.Continuation
    private let task: Task<Void, Never>

    init(locale: Locale, hints: [String]) {
        let (events, out) = AsyncStream<SpeechEvent>.makeStream()
        let (stream, sound) = AsyncStream<[Int16]>.makeStream()
        self.events = events
        self.sound = sound
        task = Task {
            do {
                try await Self.run(locale, hints, stream, out)
            } catch {
                out.yield(.failed(error.localizedDescription))
            }
            out.finish()
        }
    }

    // DeskDive calls the analyzer's `finalize` at each pause. On macOS 27.4 that spoils
    // what it hears next, and can leave it waiting for sound that is waiting for it.
    // Left alone, it settles each sentence about a second after it ends.
    func push(_ samples: [Int16]) { sound.yield(samples) }

    func close() {
        sound.finish()
        task.cancel()
    }

    private static func run(
        _ wanted: Locale, _ hints: [String], _ sound: AsyncStream<[Int16]>,
        _ out: AsyncStream<SpeechEvent>.Continuation
    ) async throws {
        guard SpeechTranscriber.isAvailable,
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
        else {
            throw SpeechFailure("This Mac cannot transcribe \(wanted.identifier) on device")
        }
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(
            supporting: [transcriber])
        {
            out.yield(.downloading)
            try await request.downloadAndInstall()
        }
        guard
            await transcriber.availableCompatibleAudioFormats.contains(where: {
                $0.commonFormat == format.commonFormat && $0.sampleRate == format.sampleRate
                    && $0.channelCount == format.channelCount
            })
        else { throw SpeechFailure("The transcriber does not accept 16 kHz mono audio") }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        try await analyzer.setContext(context)
        let (audio, feed) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: audio)
        let results = Task {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    out.yield(result.isFinal ? .settled(text) : .partial(text))
                }
            } catch is CancellationError {
            } catch {
                out.yield(.failed(error.localizedDescription))
            }
        }
        out.yield(.ready)
        for await samples in sound {
            if let buffer = buffer(samples) { feed.yield(AnalyzerInput(buffer: buffer)) }
        }
        feed.finish()
        results.cancel()
        await analyzer.cancelAndFinishNow()
    }

    private static func buffer(_ samples: [Int16]) -> AVAudioPCMBuffer? {
        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
            let channel = buffer.int16ChannelData
        else { return nil }
        buffer.frameLength = count
        samples.withUnsafeBufferPointer {
            if let base = $0.baseAddress { channel[0].update(from: base, count: samples.count) }
        }
        return buffer
    }
}
