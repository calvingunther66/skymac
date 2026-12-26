import AVFoundation
import AppKit
import SkymacControl
import SkymacMCP
import SkymacMemory

/// Takes a request, lets a brain work on it in the background, and speaks the answer.
///
/// Each request has an id from `Hands`. Once another is asked, or it is stopped or done, whatever
/// still comes with the old id is refused.
@MainActor
final class Agent {
    static let support = URL.applicationSupportDirectory.appending(path: "io.github.calvingunther66.skymac")

    let hands: Hands
    let tools: MacTools
    private let server: MCPServer
    private var socket: SocketServer?
    private let brain: any Brain
    private let dismiss: @MainActor () -> Void
    private let voice = Voice()
    private let pointer = WorkPointer()
    let memory: MemoryTools
    let teacher = Teacher()
    private var work: Task<Void, Never>?
    private var session: (id: String, used: Date)?

    /// The request being worked on, or nil. For the menu bar.
    private(set) var current: String? { didSet { onChange() } }
    var onChange: () -> Void = {}
    /// What happens, for the island. It only reports.
    var onIsland: (Island.Event) -> Void = { _ in }
    private let questions = Questions()

    /// `name` keeps a check run from a script apart from the app. `folder` holds the log, the
    /// skills and the socket. `dismiss` answers no to what `ask` still has open. `brain` gets
    /// the folder and the path of the socket.
    init(
        name: String = "mcp", folder: URL = Agent.support, ask: @escaping Hands.Approver = ApprovalCard.ask,
        dismiss: @escaping @MainActor () -> Void = ApprovalCard.dismiss, brain: @MainActor (URL, String) -> any Brain = Agent.claude
    ) throws {
        let log = ActionLog(folder.appending(path: "actions.log"))
        let approve: Hands.Approver = { [voice, questions] question in
            questions.open += 1
            defer { questions.open -= 1 }
            voice.say("I need your OK to \(question.what).")
            return await ask(question)
        }
        hands = Hands(log: log, approve: approve)
        memory = MemoryTools(skills: SkillStore(folder.appending(path: "skills")), teacher: teacher, log: log, approve: approve)
        tools = MacTools(hands, memory)
        server = MCPServer(host: tools)
        let path = folder.appending(path: "\(name).sock").path
        self.brain = brain(folder, path)
        self.dismiss = dismiss
        let server = server
        socket = try SocketServer(path: path) { line, request in await server.handle(line, for: request) }
        hands.onStop = { [weak self] in
            guard let self else { return }
            let id = hands.request
            halt()
            if let id { onIsland(.ended(id: id, .stopped, speech: nil)) }
        }
        hands.onStep = { [weak self] in self?.onIsland(.step(id: $0, $1, isOver: $2)) }
        tools.onCall = { [weak self] in self?.onIsland(.tool(id: $0, $1)) }
        questions.onChange = { [weak self] in self?.onIsland(.asking($0)) }
        voice.onSpeech = { [weak self] id, speech in
            switch speech {
            case .began(let seconds): self?.onIsland(.speechBegan(id, seconds: seconds))
            case .ended: self?.onIsland(.speechEnded(id))
            }
        }
        hands.onAim = { [pointer] in await pointer.aim(at: $0, $1, of: $2) }
        memory.onHistory = { [hands] in hands.knowsHistory = true }
        teacher.onChange = { [weak self] in self?.onChange() }
    }

    static func claude(_ folder: URL, _ socket: String) -> any Brain {
        ClaudeCode(
            folder: folder.appending(path: "claude"),
            helper: Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "skymac-mcp"), socket: socket)
    }

    /// The person's own new request also lifts a Stop. One that is still running is replaced.
    func ask(_ request: String, speaking: Bool = true) {
        halt()
        let id = hands.begin()
        onIsland(.began(id: id, text: request, place: brain.place))
        current = request
        voice.isMuted = !speaking
        voice.chime()
        work = Task {
            let text: String
            let ending: Island.Ending
            do {
                // skymac's own tools report themselves, with their end.
                let answer = try await self.answer(request, id) { [weak self] tool in
                    if !tool.hasPrefix("mcp__skymac__") { self?.onIsland(.tool(id: id, Island.Tool(tool, [:]))) }
                }
                text = answer.text
                ending = answer.isError ? .failed(.other) : .done(isSilent: ClaudeCode.isSilent(text))
            } catch {
                text = "That didn’t work. \(error.localizedDescription)"
                ending = .failed(Island.Failure(error))
            }
            guard hands.request == id else { return }
            end()
            current = nil
            let speech = ClaudeCode.isSilent(text) ? nil : voice.say(text)
            onIsland(.ended(id: id, ending, speech: speech))
        }
    }

    /// For a check from a script, which waits for the answer.
    func answer(_ request: String, onTool: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String {
        let id = hands.begin()
        defer { if hands.request == id { end() } }
        return try await answer(request, id, onTool).text
    }

    private func answer(_ request: String, _ id: String, _ onTool: @escaping @MainActor (String) -> Void) async throws -> Answer {
        // It may have been replaced before it began.
        try hands.check(id)
        // A request soon after the last one goes on with the same conversation.
        let recent = session.flatMap { $0.used.timeIntervalSinceNow > -600 ? $0.id : nil }
        if recent == nil { hands.knowsHistory = false }
        let answer = try await brain.run(Self.situation(teacher.lesson) + request, id: id, continuing: recent, skills: memory.skills.all(), onTool: onTool)
        // An old request must not bring its conversation back.
        if let session = answer.session, !answer.isError, hands.request == id { self.session = (session, .now) }
        return answer
    }

    /// What Claude cannot know by itself: the time, and whether it is being shown something.
    static func situation(_ lesson: Teacher.Lesson?, now: Date = .now) -> String {
        var text = "[skymac: it is \(now.formatted(.dateTime.weekday(.wide))) \(MemoryTools.text(now))."
        if let lesson { text += " They have been showing you \(lesson.name.map { "“\($0)”" } ?? "how to do something") since \(MemoryTools.text(lesson.start)). If they are done, call learn with finish." }
        return text + "]\n"
    }

    /// From the menu: starts to watch, or hands what was shown to Claude.
    func watch() {
        if teacher.lesson != nil { return ask("I’m done showing you. Make it a skill.") }
        teacher.begin(nil)
        voice.say("I’m watching. Show me, then choose Finish Watching in the menu.")
    }

    /// Nothing is learned from what was shown.
    func stopWatching() {
        teacher.cancel()
        voice.quiet()
    }

    func stop() {
        guard current != nil else { return voice.quiet() }
        hands.stop()
        voice.say("Stopped.")
    }

    /// For when the person starts to talk.
    func quiet() { voice.quiet() }

    func close() {
        halt()
        socket?.stop()
    }

    /// Its card and pointer go with a request: Stop and Escape no longer reach them.
    private func end() {
        hands.end()
        dismiss()
        pointer.hide()
    }

    private func halt() {
        end()
        work?.cancel()
        work = nil
        brain.stop()
        voice.quiet()
        if current != nil { current = nil }
    }
}

/// Counts the questions that wait for an answer: a second one is refused at once, while the first stays.
@MainActor
private final class Questions {
    var open = 0 { didSet { onChange(open > 0) } }
    var onChange: (Bool) -> Void = { _ in }
}
