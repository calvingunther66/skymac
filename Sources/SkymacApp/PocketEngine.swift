import FluidAudio
import Foundation

/// Kyutai's Pocket TTS, through FluidAudio. The library never gets to the network: it is told to be offline, and it is
/// only started once every file is there and checked.
actor PocketEngine: SpeechEngine {
    private let manager: PocketTtsManager

    /// Before anything of the library is used.
    private static let setUp: Void = {
        ModelHub.offlineMode = true
        // In case some path does not ask.
        ModelRegistry.baseURL = "http://127.0.0.1:9"
        // It would log what is said.
        AppLogger.minimumLevel = .fault
        AppLogger.mirrorsToConsole = false
    }()

    private init(_ folder: URL) {
        _ = Self.setUp
        manager = PocketTtsManager(directory: folder, precision: .fp16, placement: .aneState)
    }

    /// Loading waits for Core ML, at the first time for long, so all of it is on a queue of its own.
    static func load(_ folder: URL) async throws -> PocketEngine {
        try await withTaskExecutorPreference(QueueExecutor.shared) {
            let engine = PocketEngine(folder)
            try await engine.manager.initialize()
            return engine
        }
    }

    func frames(_ text: String, voice: String) async throws -> AsyncThrowingStream<[Float], any Error> {
        // The library would fetch a voice it does not have.
        guard NaturalVoice.voices.contains(voice) else { throw PocketTTSError.modelNotFound(voice) }
        let source = try await manager.synthesizeStreaming(text: text, voice: voice)
        let (frames, out) = AsyncThrowingStream.makeStream(of: [Float].self)
        let work = Task {
            do {
                for try await frame in source { out.yield(frame.samples) }
                out.finish()
            } catch {
                out.finish(throwing: error)
            }
        }
        out.onTermination = { _ in work.cancel() }
        return frames
    }
}

/// Runs tasks, and the actors in them, on a queue that is not Swift's pool.
final class QueueExecutor: TaskExecutor {
    static let shared = QueueExecutor()
    private let queue = DispatchQueue(label: "skymac.voice", qos: .userInitiated)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
