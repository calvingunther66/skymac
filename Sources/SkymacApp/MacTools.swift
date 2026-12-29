import AppKit
import SkymacCore
import SkymacControl
import SkymacMCP

/// Claude's tools to look and act, on top of the hands. Everything here is a request: the gate
/// in `Hands` decides. The tools for the past are in `MemoryTools`, and those to say and ask something in `Conversation`.
@MainActor
final class MacTools: ToolHost {
    private let hands: Hands
    private let memory: MemoryTools
    private let conversation: Conversation?
    private var pictures: [pid_t: CGRect] = [:]
    /// The owner's own models, which are shown what Claude is shown, to compare.
    var models: Models?
    /// The foreground's calls run one after another, even from two chats or a replaced request. Each task beside has its own line.
    private var last: [String: Task<Void, Never>] = [:]
    /// `task` and `tasks`: the tool, what it was given and the request. See `Tasks.swift`.
    var onTask: (String, [String: Any], String) -> ToolReply = { _, _, _ in ToolReply("There are no tasks here.", isError: true) }
    /// A tool of the request that runs begins, and nil when it has ended. It only reports.
    var onCall: (String, Island.Tool?) -> Void = { _, _ in }

    init(_ hands: Hands, _ memory: MemoryTools, _ conversation: Conversation? = nil) { (self.hands, self.memory, self.conversation) = (hands, memory, conversation) }

    /// What a request from outside skymac does not get: the history, skills, the voice and the microphone.
    private static let own: Set<String> = ["recall", "learn", "skill", "say", "listen"]

    func hidden(for request: String?) -> Set<String> {
        // A task beside the others gets nothing of the person's either.
        let isOutside = hands.isBeside(request) || hands.isOutside && request == hands.request
        return (isOutside ? Self.own : []).union(hands.mayAskConsent(isOutside) ? [] : ["consent"])
    }

    /// Only skymac's own Claude in the person's foreground request starts tasks, and only while they may work out of sight.
    func extra(for request: String?) -> [[String: Any]] {
        request != nil && request == hands.request && !hands.isOutside && hands.hidden.isAllowed() ? MCPServer.taskTools : []
    }

    /// Only skymac's own Claude in the person's foreground request runs commands, while it may ask for them.
    func commands(for request: String?) -> [[String: Any]] {
        request != nil && request == hands.request && !hands.isOutside && hands.mayAskConsent(false) ? MCPServer.shellTools : []
    }

    /// Only for the request that is running now. An old one gets nothing done and sees nothing.
    func call(_ tool: String, _ arguments: [String: Any], for request: String?) async -> ToolReply {
        let line = hands.isBeside(request) ? request ?? "" : ""
        let before = last[line]
        let (stream, done) = AsyncStream<Void>.makeStream()
        last[line] = Task { for await _ in stream {} }
        defer { done.finish() }
        await before?.value
        do {
            // It may have been replaced while it waited for its turn.
            try hands.check(request)
            if hands.isBeside(request), Self.own.union(["task", "tasks"]).contains(tool) {
                return ToolReply("Not done: that is not for a task beside the others.", isError: true)
            }
            if hands.isOutside(request), Self.own.union(["task", "tasks"]).contains(tool) { return ToolReply("Not done: that is not for a request from outside skymac.", isError: true) }
            onCall(request ?? "", Island.Tool(tool, arguments))
            defer { onCall(request ?? "", nil) }
            switch tool {
            case "look":
                let reply = await look(arguments, for: request)
                try hands.check(request)
                return reply
            case "act": return await act(arguments, for: request)
            case "consent": return await consent(arguments, for: request)
            case "shell": return await shell(arguments, for: request)
            case "task", "tasks": return onTask(tool, arguments, request ?? "")
            case "say", "listen":
                let reply = tool == "say" ? await conversation?.say(arguments) : await conversation?.listen(arguments, for: request)
                // What was heard is only for the request that asked.
                try hands.check(request)
                return reply ?? ToolReply("Nobody can hear you here.", isError: true)
            default: return await memory.call(tool, arguments) { [hands] in try hands.check(request) }
            }
        } catch { return ToolReply("Not done: \(error.localizedDescription)", isError: true) }
    }

    /// That task has ended, and its line with it.
    func forget(_ task: String) { last[task] = nil }

    // MARK: consent

    private func consent(_ arguments: [String: Any], for request: String?) async -> ToolReply {
        guard let why = arguments["why"] as? String, let raw = arguments["items"] as? [[String: Any]] else { return ToolReply("consent needs why and items.", isError: true) }
        var wishes: [Consent.Wish] = []
        for item in raw {
            guard let kind = (item["kind"] as? String).flatMap(Consent.Kind.init), item["times"] == nil || item["times"] as? Int != nil else {
                return ToolReply("Each item needs a kind: use, press, keys, type, open or shell. times is a number.", isError: true)
            }
            // A word that is not known is refused, not left out.
            let names = item["may"] == nil ? [] : item["may"] as? [String]
            let may = names?.compactMap(Gate.Risk.init)
            guard let names, let may, may.count == names.count else {
                return ToolReply("may is a list of: \(Gate.Risk.allCases.filter { !Gate.Risk.never.contains($0) && $0 != .unclear }.map(\.rawValue).joined(separator: ", ")).", isError: true)
            }
            wishes.append(Consent.Wish(
                kind: kind, app: item["app"] as? String ?? "", text: item["text"] as? String ?? "", dialog: item["dialog"] as? String, window: item["window"] as? String, times: item["times"] as? Int ?? 1, may: Set(may)))
        }
        switch await hands.askConsent(why, wishes, for: request) {
        case .done(let text): return ToolReply(text)
        case .failed(let text): return ToolReply("Not done: \(text)", isError: true)
        }
    }

    private func shell(_ arguments: [String: Any], for request: String?) async -> ToolReply {
        guard let command = arguments["command"] as? String, arguments["seconds"] == nil || arguments["seconds"] as? Int != nil else {
            return ToolReply("shell needs command, and seconds is a number.", isError: true)
        }
        switch await hands.shell(command, seconds: arguments["seconds"] as? Int ?? 60, for: request) {
        case .done(let text): return ToolReply(text)
        case .failed(let text): return ToolReply("Not done: \(text)", isError: true)
        }
    }

    private func isOver(_ request: String?) -> Bool { (try? hands.check(request)) == nil }

    // MARK: look

    private func look(_ arguments: [String: Any], for request: String?) async -> ToolReply {
        let name = arguments["app"] as? String
        guard let app = name == nil && hands.isBeside(request) ? hands.hiddenApp(for: request) : hands.app(named: name) else {
            return ToolReply("\(name ?? "That app") is not running. Open it with act. \(running)", isError: true)
        }
        let wantsPicture = arguments["picture"] as? Bool == true
        var reply = await show(app, limit: arguments["limit"] as? Int ?? 150, for: request, reads: !wantsPicture)
        if name == nil, !hands.isBeside(request) { reply.text += "\n" + running }
        if !reply.isError, wantsPicture {
            do {
                let picture = try await hands.picture(of: app, for: request)
                pictures[app.processIdentifier] = picture.frame
                reply.jpeg = picture.jpeg
            } catch { reply.text += "\n\(error.localizedDescription)" }
        }
        return reply
    }

    /// `reads`: controls without a name get the words that a picture shows on them. Only for a look: after each step it would take too long.
    private func show(_ app: NSRunningApplication, limit: Int = 150, for request: String?, reads: Bool = false) async -> ToolReply {
        let name = app.localizedName ?? "App"
        do {
            var reading = try await hands.look(at: app, limit: limit, for: request)
            // Not what the person opened for Claude: the owner's models get none of it.
            if !isOver(request), !hands.isOutside(request), !hands.isBeside(request), Gate.offLimits(AppContext(name: name, bundleID: app.bundleIdentifier)) == nil { models?.saw(reading, app: name, hands) }
            if reads { reading = await hands.readUnnamed(in: reading, of: app, for: request) }
            let titles = await hands.windowTitles(of: app).map { "“\($0)”" }.joined(separator: ", ")
            var text = "\(name)\(app.isActive ? " (in front)" : ""). Windows: \(titles.isEmpty ? "none on this desktop" : titles).\n"
            text += reading.lines.isEmpty ? "No controls to list." : reading.lines.joined(separator: "\n")
            if reading.isPageMissing { text += "\nIts web page is empty or could not be read yet. Look again, or ask for a picture." }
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
        // What is in front has nothing to do with a batch that opens its own app.
        let opensFirst = arguments["app"] == nil && raw[0]["open"] != nil
        var app = opensFirst ? nil : arguments["app"] == nil && hands.isBeside(request) ? hands.hiddenApp(for: request) : hands.app(named: arguments["app"] as? String)
        var report: [String] = []
        var failed = false
        steps: for (index, item) in raw.enumerated() {
            let step: Step
            let expected: Expected?
            do {
                step = try Self.step(item, picture: app.flatMap { pictures[$0.processIdentifier] }).get()
                expected = try Self.expectation(item).get()
            } catch {
                report.append("\(index + 1). \(error.why)")
                failed = true
                break steps
            }
            if !isOver(request), !hands.isOutside(request), !hands.isBeside(request) { models?.claude(step) }
            var wasSo = false
            if let expected, let app, item["open"] == nil { wasSo = (try? await hands.isAlready(expected, in: app, for: request)) == true }
            switch await hands.run(step, in: app, for: request) {
            case .done(let what): report.append("\(index + 1). Done: \(what)")
            case .failed(let why):
                report.append("\(index + 1). Not done: \(why)")
                failed = true
                break steps
            }
            if case .open(let what, _) = step { app = await opened(what, for: request) }
            if case .openHidden = step { app = hands.hiddenApp(for: request) }
            if let expected, let missing = await missing(expected, in: app, for: request) {
                report[index] += ". The step was made, but its result was not seen: \(missing)"
                failed = true
                break steps
            }
            if wasSo { report[index] += ". What it should bring was so before the step too, and does not show that it worked." }
            // Let the app react before the next step reads it.
            try? await Task.sleep(for: .milliseconds(200))
        }
        if failed, report.count < raw.count { report.append("The other steps were not tried.") }
        var text = report.joined(separator: "\n")
        if let app, !isOver(request) {
            try? await Task.sleep(for: .milliseconds(250))
            let now = await show(app, for: request).text
            if !isOver(request) { text += "\n\nNow: " + now }
        }
        return ToolReply(text, isError: failed)
    }

    /// Nil if what the step should bring is there. The answer goes to the brain, and into no log.
    private func missing(_ expected: Expected, in app: NSRunningApplication?, for request: String?) async -> String? {
        guard let app else { return "the app is not running." }
        do {
            if try await hands.sees(expected, in: app, for: request) { return nil }
        } catch { return error.localizedDescription }
        let parts = [expected.text.map { "“\($0)” did not appear" }, expected.gone.map { "“\($0)” may still be there" }]
        return parts.compactMap(\.self).joined(separator: ", or ") + ", after 3 s."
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

    /// Nil if the step does not say what it should bring.
    static func expectation(_ item: [String: Any]) -> Result<Expected?, Problem> {
        var texts: [String: String] = [:]
        for key in ["expect", "gone"] where item[key] != nil {
            guard let text = item[key] as? String, text.contains(where: { !$0.isWhitespace }), text.count <= 200 else {
                return .failure(Problem(why: "\(key) must be a short text."))
            }
            texts[key] = text
        }
        return .success(texts.isEmpty ? nil : Expected(text: texts["expect"], gone: texts["gone"]))
    }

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
        case "open":
            // A value that is not clear must not end in a window on the screen.
            if item["hidden"] != nil, item["hidden"] as? Bool == nil { return .failure(Problem(why: "hidden must be true or false.")) }
            if let what = item["open"] as? String {
                return .success(item["hidden"] as? Bool == true ? .openHidden(what) : .open(what, show: item["show"] as? Bool ?? true))
            }
        default: break
        }
        return .failure(Problem(why: "The value of \(kind) is not right."))
    }
}
