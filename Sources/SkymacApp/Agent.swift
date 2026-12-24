import AVFoundation
import AppKit
import SkymacControl
import SkymacMCP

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
    private var work: Task<Void, Never>?
    private var session: (id: String, used: Date)?

    /// The request being worked on, or nil. For the menu bar.
    private(set) var current: String? { didSet { onChange() } }
    var onChange: () -> Void = {}

    /// `name` keeps a check run from a script apart from the app.
    init(name: String = "mcp") throws {
        hands = Hands(log: ActionLog(Self.support.appending(path: "actions.log"))) { [voice] question in
            voice.say("I need your OK to \(question.what).")
            return await ApprovalCard.ask(question)
        }
        tools = MacTools(hands)
        server = MCPServer(host: tools)
        let path = Self.support.appending(path: "\(name).sock").path
        brain = ClaudeCode(
            folder: Self.support.appending(path: "claude"),
            helper: Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "skymac-mcp"), socket: path)
        let server = server
        socket = try SocketServer(path: path) { line in await server.handle(line) }
        hands.onStop = { [weak self] in self?.halt() }
    }

    /// The person's own new request also lifts a Stop. One that is still running is replaced.
    func ask(_ request: String, speaking: Bool = true) {
        halt()
        hands.resume()
        current = request
        if speaking { NSSound(named: "Tink")?.play() }
        work = Task {
            let answer: String
            do { answer = try await self.answer(request) } catch {
                answer = "That didn’t work. \(error.localizedDescription)"
            }
            guard !Task.isCancelled else { return }
            current = nil
            if speaking { voice.say(answer) }
        }
    }

    func answer(_ request: String, onTool: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String {
        // A request soon after the last one goes on with the same conversation.
        let recent = session.flatMap { $0.used.timeIntervalSinceNow > -600 ? $0.id : nil }
        let answer = try await brain.run(request, continuing: recent, onTool: onTool)
        if let id = answer.session, !answer.isError { session = (id, .now) }
        return answer.text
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
        voice.quiet()
        if current != nil { current = nil }
    }
}

@MainActor
final class Voice {
    private let speaker = AVSpeechSynthesizer()

    func say(_ text: String) {
        // Marks that Claude was asked to leave out sound odd when read.
        let plain = text.replacing(/[*_`#]+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return }
        speaker.speak(AVSpeechUtterance(string: plain))
    }

    func quiet() { speaker.stopSpeaking(at: .immediate) }
}
