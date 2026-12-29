import Foundation

/// Makes speech from text with a model. A test plays one.
protocol SpeechEngine: Sendable {
    /// 24 kHz, one channel, in the model's frames. It stops when nobody takes them.
    func frames(_ text: String, voice: String) async throws -> AsyncThrowingStream<[Float], any Error>
}

/// The natural voice: which one is chosen, and the model while it is in memory. It is loaded when needed, and let go
/// after a while without speech and when macOS runs short of memory.
@MainActor
final class NaturalVoice {
    /// Until the person chooses.
    nonisolated static let standard = "michael"
    /// The choice of macOS's own voice.
    nonisolated static let system = "system"
    nonisolated static let key = "voice"
    nonisolated static let voices = ["michael", "alba", "jane", "eve", "anna", "vera", "mary", "george", "charles", "paul", "marius", "stuart_bell"]
    static func title(_ voice: String) -> String { voice == "stuart_bell" ? "Stuart" : voice.capitalized }

    struct Times {
        /// For the first sound of an answer, the model's loading included.
        var ready = Duration.seconds(1)
        /// For all of the first piece, which is silent until it is made.
        var first = Duration.seconds(3)
        /// Between two frames.
        var stall = Duration.seconds(3)
        /// For one piece.
        var longest = Duration.seconds(12)
        var idle = Duration.seconds(120)
    }

    static let shared: NaturalVoice = {
        let files = VoiceFiles.standard
        let voice = NaturalVoice(isThere: { files.isReady }) {
            try await files.check()
            return try await PocketEngine.load(files.folder)
        }
        // The first load after a download takes long, so not when the first answer waits for it.
        files.onReady = { voice.prepare() }
        voice.watchMemory()
        return voice
    }()

    let times: Times
    private let isThere: () -> Bool
    private let make: @Sendable () async throws -> any SpeechEngine
    private let defaults: UserDefaults
    private var engine: Task<any SpeechEngine, any Error>?
    /// A load cannot be stopped. So one that runs is kept, and let go when it is done, not loaded a second time beside it.
    private var isLoading = false
    private var isDropped = false
    private var idle: Task<Void, Never>?
    private var uses = 0
    private var isShort = false
    private var pressure: (any DispatchSourceMemoryPressure)?

    init(
        times: Times = Times(), defaults: UserDefaults = .standard, isThere: @escaping () -> Bool,
        make: @escaping @Sendable () async throws -> any SpeechEngine
    ) {
        (self.times, self.defaults, self.isThere, self.make) = (times, defaults, isThere, make)
    }

    /// The voice to speak in, or nil for macOS's own: by choice, or since the files are not there.
    var chosen: String? {
        let choice = defaults.string(forKey: Self.key) ?? Self.standard
        guard choice != Self.system, isThere() else { return nil }
        return Self.voices.contains(choice) ? choice : Self.standard
    }

    var isLoaded: Bool { engine != nil && !isDropped }

    /// The person turned to skymac, so speech may come soon.
    func prepare() {
        guard chosen != nil else { return }
        _ = loading()
        rest()
    }

    private func loading() -> Task<any SpeechEngine, any Error> {
        isDropped = false
        if let engine { return engine }
        let make = make
        let load = Task.detached { try await make() }
        engine = load
        isLoading = true
        Task { [weak self] in
            let result = await load.result
            guard let self else { return }
            isLoading = false
            // One that failed is tried again next time.
            if isDropped { engine = nil } else if case .failure = result { engine = nil }
            isDropped = false
        }
        return load
    }

    /// While something is being said, it is not let go.
    func hold() {
        uses += 1
        idle?.cancel()
    }

    func release() {
        uses -= 1
        guard uses == 0 else { return }
        if isShort { letGo() } else { rest() }
        isShort = false
    }

    func memoryIsShort() {
        if uses > 0 { isShort = true } else { letGo() }
    }

    func letGo() {
        idle?.cancel()
        if isLoading { isDropped = true } else { engine = nil }
    }

    private func rest() {
        idle?.cancel()
        guard uses == 0 else { return }
        idle = Task { [weak self, after = times.idle] in
            try? await Task.sleep(for: after)
            if !Task.isCancelled { self?.letGo() }
        }
    }

    func watchMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.memoryIsShort() } }
        source.activate()
        pressure = source
    }

    private enum Step {
        case frame([Float]), done, failed, late
    }

    /// All of one piece, or nil if the model is not there, is late or fails. `wait`: for the first frame. `within`: for all of it.
    func speech(_ text: String, voice: String, wait: Duration, within: Duration? = nil) async -> [Float]? {
        let load = loading()
        let (steps, out) = AsyncStream.makeStream(of: Step.self)
        // Nothing here waits for the model itself: a load or a frame that never comes must not be waited for.
        let work = Task {
            do {
                for try await frame in try await load.value.frames(text, voice: voice) { out.yield(.frame(frame)) }
                out.yield(.done)
            } catch {
                out.yield(.failed)
            }
        }
        func late(after time: Duration) -> Task<Void, Never> {
            Task {
                try? await Task.sleep(for: time)
                if !Task.isCancelled { out.yield(.late) }
            }
        }
        var watch = late(after: wait)
        let limit = late(after: max(wait, within ?? times.longest))
        defer {
            work.cancel()
            watch.cancel()
            limit.cancel()
        }
        var samples: [Float] = []
        var frames = 0
        for await step in steps {
            switch step {
            case .frame(let frame):
                samples += frame
                frames += 1
                watch.cancel()
                watch = late(after: times.stall)
            case .done:
                // The library stops here without a word if the model does not end by itself. Then the end is missing.
                let most = (text.split(separator: " ").count + 2) * 25 / 2
                return samples.isEmpty || frames >= most ? nil : samples
            case .failed, .late:
                return nil
            }
        }
        return nil
    }
}
