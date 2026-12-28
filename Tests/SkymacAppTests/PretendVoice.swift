import Foundation
import SkymacMCP
import SkymacMemory
import SkymacSenses
import Testing

@testable import SkymacApp
@testable import SkymacControl
@testable import SkymacModel

/// Says nothing aloud. It is done with a text when the test says so.
@MainActor
final class PretendVoice: Speaker {
    var isMuted = false
    var isAudible = true
    var onSpeech: (UUID, Voice.Speech) -> Void = { _, _ in }
    private(set) var said: [String] = []
    private(set) var chimes = 0
    private var saying: UUID?
    var isSaying: Bool { saying != nil }

    func say(_ text: String) -> UUID? {
        guard !isMuted, !text.isEmpty else { return nil }
        quiet()
        said.append(text)
        saying = UUID()
        return saying
    }

    func chime() { if !isMuted { chimes += 1 } }
    func quiet() { finish(.ended) }
    /// To its last word.
    func speakOut() { finish(.spoken) }

    private func finish(_ end: Voice.Speech) {
        guard let id = saying else { return }
        saying = nil
        onSpeech(id, end)
    }
}

/// No microphone: what it "hears" comes from the test.
@MainActor
final class PretendEars {
    var mayListen = true
    private(set) var openings = 0
    private(set) var isOpen = false
    private var out: AsyncStream<VoiceEvent>.Continuation?
    /// Just before it opens.
    var onOpen: () -> Void = {}

    var ears: Conversation.Ears {
        Conversation.Ears(mayListen: { self.mayListen }) {
            self.onOpen()
            let (events, out) = AsyncStream<VoiceEvent>.makeStream()
            (self.out, self.isOpen) = (out, true)
            self.openings += 1
            return (events, {
                self.isOpen = false
                out.finish()
            })
        }
    }

    func hear(_ event: VoiceEvent) { out?.yield(event) }
}

/// Claude, played by a test.
@MainActor
final class PretendBrain: Brain {
    let place = "Claude"
    private(set) var ids: [String] = []
    private(set) var requests: [String] = []
    private(set) var sessions: [String?] = []
    private(set) var stops = 0
    private var running: CheckedContinuation<Answer, any Error>?

    func run(_ request: String, id: String, continuing session: String?, skills _: [Skill], onTool _: @escaping @MainActor (String) -> Void) async throws -> Answer {
        ids.append(id)
        requests.append(request)
        sessions.append(session)
        return try await withCheckedThrowingContinuation { running = $0 }
    }

    func finish(_ text: String) {
        running?.resume(returning: Answer(text: text, session: "talk", isError: false))
        running = nil
    }

    func stop() {
        stops += 1
        running?.resume(throwing: CancellationError())
        running = nil
    }
}

/// An agent with all of these, in a folder of its own. It never acts, and makes and hears no sound.
@MainActor
final class Stage {
    let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
    let (voice, ears, brain) = (PretendVoice(), PretendEars(), PretendBrain())
    let agent: Agent
    /// Only for this one.
    let center = NotificationCenter()
    var cards: [(question: Question, answer: CheckedContinuation<Hands.Answer, Never>)] = []
    var events: [Island.Event] = []
    /// What the panel shows, while it is open.
    private(set) var panel: VoiceModel?
    private(set) var panels = 0
    var isTalking = false

    init(listenLimit: Double = 5, models: ModelHub? = nil, apple: AppleModel? = nil) throws {
        var ask: Hands.Approver = { _ in false }
        agent = try Agent(name: "test", folder: folder, ask: { await ask($0) }, dismiss: {}, brain: { [brain] _, _ in brain }, voice: voice, ears: ears.ears, models: models, apple: apple)
        ask = { [weak self] question in await withCheckedContinuation { self?.cards.append((question, $0)) } }
        // No test listens to real keys.
        agent.hands.startTap = { true }
        agent.onIsland = { [weak self] in self?.events.append($0) }
        agent.conversation.isAway = { false }
        (agent.conversation.workspace, agent.conversation.everywhere) = (center, center)
        (agent.conversation.listenLimit, agent.conversation.gap) = (listenLimit, 0.05)
        agent.conversation.panel = Conversation.Panel(
            show: { [weak self] in
                self?.panel = $0
                self?.panels += 1
            }, close: { [weak self] in if self?.panel === $0 { self?.panel = nil } }, isTaken: { [weak self] in self?.isTalking ?? false })
    }

    isolated deinit {
        agent.close()
        cards.forEach { $0.answer.resume(returning: false) }
        try? FileManager.default.removeItem(at: folder)
    }

    /// How the last request ended.
    var ending: (how: Island.Ending, speech: UUID?)? { events.lazy.compactMap { if case .ended(_, let how, let speech) = $0 { (how, speech) } else { nil } }.last }

    func until(_ isTrue: @MainActor () -> Bool, _ location: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue(), sourceLocation: location)
    }

    /// Asks, and returns the id that the brain got.
    func ask(_ request: String, speaking: Bool = true, typed: Bool = false) async throws -> String {
        let count = brain.ids.count
        agent.ask(request, speaking: speaking, typed: typed)
        try await until { self.brain.ids.count > count }
        return try #require(brain.ids.last)
    }

    /// As from the socket: in a task of its own, which nobody cancels.
    func call(_ tool: String, _ arguments: [String: Any], _ id: String?) -> Task<ToolReply, Never> { Task { await agent.tools.call(tool, arguments, for: id) } }

    /// It is written a moment later.
    var log: String { (try? String(contentsOf: folder.appending(path: "actions.log"), encoding: .utf8)) ?? "" }
}
