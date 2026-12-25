import AVFoundation
import AppKit
import SkymacControl
import SkymacMCP
import SkymacMemory

/// Takes a request, lets Claude Code work on it in the background, and speaks the answer.
@MainActor
final class Agent {
    static let support = URL.applicationSupportDirectory.appending(path: "io.github.calvingunther66.skymac")

    private let hands: Hands
    private let tools: MacTools
    private let server: MCPServer
    private var socket: SocketServer?
    private let brain: ClaudeCode
    private let voice = Voice()
    private let pointer = WorkPointer()
    let memory: MemoryTools
    let teacher = Teacher()
    private var work: Task<Void, Never>?
    private var session: (id: String, used: Date)?

    /// The request being worked on, or nil. For the menu bar.
    private(set) var current: String? { didSet { onChange() } }
    var onChange: () -> Void = {}

    /// `name` keeps a check run from a script apart from the app.
    init(name: String = "mcp") throws {
        let log = ActionLog(Self.support.appending(path: "actions.log"))
        let approve: Hands.Approver = { [voice] question in
            voice.say("I need your OK to \(question.what).")
            return await ApprovalCard.ask(question)
        }
        hands = Hands(log: log, approve: approve)
        memory = MemoryTools(teacher: teacher, log: log, approve: approve)
        tools = MacTools(hands, memory)
        server = MCPServer(host: tools)
        let path = Self.support.appending(path: "\(name).sock").path
        brain = ClaudeCode(
            folder: Self.support.appending(path: "claude"),
            helper: Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "skymac-mcp"), socket: path)
        let server = server
        socket = try SocketServer(path: path) { line in await server.handle(line) }
        hands.onStop = { [weak self] in self?.halt() }
        hands.onAim = { [pointer] in await pointer.aim(at: $0, $1, of: $2) }
        memory.onHistory = { [hands] in hands.knowsHistory = true }
        teacher.onChange = { [weak self] in self?.onChange() }
    }

    /// The person's own new request also lifts a Stop. One that is still running is replaced.
    func ask(_ request: String, speaking: Bool = true) {
        halt()
        hands.resume()
        current = request
        if speaking { voice.chime() }
        work = Task {
            let answer: String
            do { answer = try await self.answer(request) } catch {
                answer = "That didn’t work. \(error.localizedDescription)"
            }
            guard !Task.isCancelled else { return }
            current = nil
            if speaking, !ClaudeCode.isSilent(answer) { voice.say(answer) }
        }
    }

    func answer(_ request: String, onTool: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String {
        // A request soon after the last one goes on with the same conversation.
        let recent = session.flatMap { $0.used.timeIntervalSinceNow > -600 ? $0.id : nil }
        if recent == nil { hands.knowsHistory = false }
        let answer = try await brain.run(Self.situation(teacher.lesson) + request, continuing: recent, skills: memory.skills.all(), onTool: onTool)
        if let id = answer.session, !answer.isError { session = (id, .now) }
        return answer.text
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

    private func halt() {
        work?.cancel()
        work = nil
        brain.stop()
        ApprovalCard.dismiss()
        pointer.hide()
        voice.quiet()
        if current != nil { current = nil }
    }
}
