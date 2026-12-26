import AppKit
import SkymacControl
import SkymacMCP

/// Claude's tools to look and act, on top of the hands. Everything here is a request: the gate
/// in `Hands` decides. The tools for the past are in `MemoryTools`.
@MainActor
final class MacTools: ToolHost {
    private let hands: Hands
    private let memory: MemoryTools
    private var pictures: [pid_t: CGRect] = [:]
    /// Calls run one after another, even from two chats.
    private var last: Task<Void, Never>?
    /// A tool of the request that runs begins, and nil when it has ended. It only reports.
    var onCall: (String, Island.Tool?) -> Void = { _, _ in }

    init(_ hands: Hands, _ memory: MemoryTools) { (self.hands, self.memory) = (hands, memory) }

    /// Only for the request that is running now. An old one gets nothing done and sees nothing.
    func call(_ tool: String, _ arguments: [String: Any], for request: String?) async -> ToolReply {
        let before = last
        let (stream, done) = AsyncStream<Void>.makeStream()
        last = Task { for await _ in stream {} }
        defer { done.finish() }
        await before?.value
        do {
            // It may have been replaced while it waited for its turn.
            try hands.check(request)
            onCall(request ?? "", Island.Tool(tool, arguments))
            defer { onCall(request ?? "", nil) }
            switch tool {
            case "look":
                let reply = await look(arguments)
                try hands.check(request)
                return reply
            case "act": return await act(arguments, for: request)
            default: return await memory.call(tool, arguments) { [hands] in try hands.check(request) }
            }
        } catch { return ToolReply("Not done: \(error.localizedDescription)", isError: true) }
    }

    private func isOver(_ request: String?) -> Bool { (try? hands.check(request)) == nil }

    // MARK: look

    private func look(_ arguments: [String: Any]) async -> ToolReply {
        let name = arguments["app"] as? String
        guard let app = hands.app(named: name) else {
            return ToolReply("\(name ?? "That app") is not running. Open it with act. \(running)", isError: true)
        }
        var reply = await show(app, limit: arguments["limit"] as? Int ?? 150)
        if name == nil { reply.text += "\n" + running }
        if !reply.isError, arguments["picture"] as? Bool == true {
            do {
                let picture = try await hands.picture(of: app)
                pictures[app.processIdentifier] = picture.frame
                reply.jpeg = picture.jpeg
            } catch { reply.text += "\n\(error.localizedDescription)" }
        }
        return reply
    }

    private func show(_ app: NSRunningApplication, limit: Int = 150) async -> ToolReply {
        let name = app.localizedName ?? "App"
        do {
            let reading = try await hands.look(at: app, limit: limit)
            let titles = await hands.windowTitles(of: app).map { "“\($0)”" }.joined(separator: ", ")
            var text = "\(name)\(app.isActive ? " (in front)" : ""). Windows: \(titles.isEmpty ? "none on this desktop" : titles).\n"
            text += reading.lines.isEmpty ? "No controls to list." : reading.lines.joined(separator: "\n")
            if reading.isLate { text += "\nThe app answered slowly, so this is only a part. Look again if you need the rest." }
            if reading.isCut { text += "\nThere is more. Use a higher limit." }
            if reading.hasHidden { text += "\nSome of it is out of view. Scroll to see more." }
            return ToolReply(text)
        } catch { return ToolReply("\(name): \(error.localizedDescription)", isError: true) }
    }

    private var running: String {
        "Running apps: " + DryRun.apps().map(\.name).joined(separator: ", ") + "."
    }

    // MARK: act

    private func act(_ arguments: [String: Any], for request: String?) async -> ToolReply {
        guard let raw = arguments["steps"] as? [[String: Any]], (1...8).contains(raw.count) else {
            return ToolReply("steps must hold 1 to 8 steps.", isError: true)
        }
        var app = (arguments["app"] as? String).map { hands.app(named: $0) } ?? hands.app(named: nil)
        var report: [String] = []
        var failed = false
        steps: for (index, item) in raw.enumerated() {
            let step: Step
            switch Self.step(item, picture: app.flatMap { pictures[$0.processIdentifier] }) {
            case .success(let parsed): step = parsed
            case .failure(let problem):
                report.append("\(index + 1). \(problem.why)")
                failed = true
                break steps
            }
            switch await hands.run(step, in: app, for: request) {
            case .done(let what): report.append("\(index + 1). Done: \(what)")
            case .failed(let why):
                report.append("\(index + 1). Not done: \(why)")
                failed = true
                break steps
            }
            if case .open(let what, _) = step { app = await opened(what, for: request) }
            // Let the app react before the next step reads it.
            try? await Task.sleep(for: .milliseconds(200))
        }
        if failed, report.count < raw.count { report.append("The other steps were not tried.") }
        var text = report.joined(separator: "\n")
        if let app, !isOver(request) {
            try? await Task.sleep(for: .milliseconds(250))
            let now = await show(app).text
            if !isOver(request) { text += "\n\nNow: " + now }
        }
        return ToolReply(text, isError: failed)
    }

    /// The app something opened in, once it has a window.
    private func opened(_ what: String, for request: String?) async -> NSRunningApplication? {
        let isLink = what.contains("://")
        for _ in 0..<24 where !isOver(request) {
            let app = isLink
                ? NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap { browser in
                    NSWorkspace.shared.runningApplications.first { $0.bundleURL == browser }
                }
                : hands.app(named: what)
            if let app, app.isFinishedLaunching, await !hands.windowTitles(of: app).isEmpty { return app }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return isLink ? nil : hands.app(named: what)
    }

    struct Problem: Error { let why: String }

    /// `picture`: where the window was in the last picture of the app.
    static func step(_ item: [String: Any], picture: CGRect?) -> Result<Step, Problem> {
        let kinds = ["press", "click", "type", "keys", "scroll", "wait", "open"].filter { item[$0] != nil }
        guard kinds.count == 1, let kind = kinds.first else {
            return .failure(Problem(why: "A step needs exactly one of press, click, type, keys, scroll, wait, open."))
        }
        switch kind {
        case "press": if let id = item["press"] as? String { return .success(.press(id: id)) }
        case "click":
            if let place = item["click"] as? [String: Any], let x = place["x"] as? Double, let y = place["y"] as? Double, (0...1).contains(x), (0...1).contains(y) {
                guard let picture else { return .failure(Problem(why: "Ask for a picture of this app first. The place is a part of it.")) }
                return .success(.click(CGPoint(x: picture.minX + x * picture.width, y: picture.minY + y * picture.height)))
            }
        case "type":
            if let text = item["type"] as? String, !text.isEmpty {
                return .success(.type(text, id: item["into"] as? String, replacing: item["replace"] as? Bool ?? false))
            }
        case "keys": if let keys = item["keys"] as? [String], !keys.isEmpty { return .success(.keys(keys)) }
        case "scroll":
            if let scroll = item["scroll"] as? [String: Any] {
                return .success(.scroll(id: scroll["over"] as? String, down: scroll["down"] as? Int ?? 0, right: scroll["right"] as? Int ?? 0))
            }
        case "wait": if let seconds = item["wait"] as? Double { return .success(.wait(seconds: seconds)) }
        case "open": if let what = item["open"] as? String { return .success(.open(what, show: item["show"] as? Bool ?? true)) }
        default: break
        }
        return .failure(Problem(why: "The value of \(kind) is not right."))
    }
}
