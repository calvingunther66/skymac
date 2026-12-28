import Foundation
import SkymacCore
import SkymacMCP

/// What Claude Code and the command line may ask of skymac, once the person turned that on.
///
/// The gate, the card, Escape and Stop hold as for skymac's own Claude. One request runs at a time, and the person comes
/// first: theirs replaces one from outside, and one from outside replaces nothing.
extension Agent {
    /// Whether it was on last. Any program of this user can write a setting, so alone it opens nothing: it only reminds the person.
    static let outsideKey = "letsOutsideUseSkymac"
    /// A Stop holds it back, also over a restart.
    static let outsideHeldKey = "outsideWasHeld"
    /// Who the card says wants it.
    nonisolated static let outsideName = "Claude Code, from outside skymac"
    /// Where the island says that work is for.
    nonisolated static let outsidePlace = "From Claude Code"

    /// The command in the app's bundle, for the line that adds it to Claude Code.
    static var commandLine: URL { Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "skymac-cli") }

    /// It was on before skymac last started, and waits for the person's click to be on again.
    var remindsOfOutside: Bool { !letsOutside && defaults.bool(forKey: Self.outsideKey) }

    /// Turning it on must come from the person's real click. False if the socket did not open. Turning it off ends the lasting yes too.
    @discardableResult func setLetsOutside(_ on: Bool) -> Bool {
        if on {
            // Not one from before.
            defaults.set(hands.isStopped, forKey: Self.outsideHeldKey)
        } else {
            keeping?.cancel()
            lastingYes?.takeBack()
        }
        letsOutside = on
        if on { openOutside() } else { closeOutside() }
        letsOutside = door != nil
        defaults.set(letsOutside, forKey: Self.outsideKey)
        return letsOutside == on
    }

    /// It is on again after the next start.
    var staysOutside: Bool { letsOutside && lastingYes?.isGiven == true }

    /// The person's "Keep It On", with a real click. macOS asks for their password. False if it was not kept on.
    func keepOutside() async -> Bool {
        guard letsOutside, keeping == nil, let lastingYes else { return false }
        let asking = Task { await lastingYes.give() }
        keeping = asking
        _ = await asking.value
        keeping = nil
        // They turned it off while macOS asked.
        if asking.isCancelled || !letsOutside { lastingYes.takeBack() }
        return staysOutside
    }

    /// skymac started. With the person's lasting yes it is on again, and a Stop from before still holds.
    func resumeOutside() {
        guard !letsOutside, let lastingYes, lastingYes.isGiven, defaults.bool(forKey: Self.outsideKey) else { return }
        if defaults.bool(forKey: Self.outsideHeldKey) { hands.stop() }
        openOutside()
        letsOutside = door != nil
    }

    /// Reset All removed the setting, so it is off.
    func settingsWereReset() {
        setLetsOutside(false)
        hands.endConsent(.off)
        // On is the standard, but they turned it off, and a reset opens nothing.
        if !mayAskForMore { defaults.set(false, forKey: Self.asksKey) }
        // Its switch went with the settings.
        stopWorkingOutOfSight()
    }

    /// While it is off there is no socket.
    private func openOutside() {
        guard door == nil else { return }
        let door = OutsideDoor(self)
        do {
            door.socket = try OutsideSocket(
                path: folder.appending(path: "outside.sock").path, handler: { line, connection in await door.handle(line, from: connection) },
                closed: { connection in Task { @MainActor in door.closed(connection) } })
            self.door = door
        } catch { NSLog("skymac's socket for other programs did not open: \(error)") }
    }

    func closeOutside() {
        door?.socket?.stop()
        door = nil
        hands.endConsent(.off) { $0.isOutside }
        giveUpWaiting()
        hands.endTasks(why: "letting other programs use skymac was turned off") { $0 }
        if let outside { endOutsideAndTell(outside.isAsk ? .stopped : .done) }
        stretches = [:]
    }

    /// After a Stop, nothing from outside begins until the person says so.
    var isOutsideHeld: Bool { letsOutside && hands.isStopped }

    /// The person's "Let it go on".
    func letOutsideGoOn() {
        hands.liftStop()
        onChange()
    }

    // MARK: One request at a time

    /// Why nothing may begin for this connection now, or nil.
    private func refusal(for connection: OutsideSocket.Connection) -> (ending: String, why: String)? {
        if !letsOutside || !connection.isOpen { return ("refused", "Letting other programs use skymac is off.") }
        if hands.isStopped {
            return ("stopped", "The person pressed Stop. Nothing from outside skymac begins until they say so: a request of their own, or Let it go on on skymac's Now page.")
        }
        let busy = "skymac is busy"
        if let outside { return outside.connection === connection && !outside.isAsk ? nil : ("busy", "\(busy) with another request from outside.") }
        if hands.request != nil || current != nil || teacher.lesson != nil { return ("busy", "\(busy) with the person's own request. They come first.") }
        if outsideWaits != nil { return ("busy", "\(busy) with another request from outside.") }
        return nil
    }

    // MARK: look and act

    /// The connection's own request, which ends when it closes or after `outsideIdle` seconds without a call.
    func useFromOutside(_ tool: String, _ arguments: [String: Any], from connection: OutsideSocket.Connection) async -> ToolReply {
        if let refusal = refusal(for: connection) { return ToolReply("Not done: \(refusal.why)", isError: true) }
        if outside == nil, !beginStretch(connection) { return ToolReply("Not done: skymac is busy.", isError: true) }
        guard let mine = outside else { return ToolReply("Not done: skymac is busy.", isError: true) }
        mine.calls += 1
        mine.idle?.cancel()
        let reply = await tools.call(tool, arguments, for: mine.id)
        mine.calls -= 1
        if outside === mine, mine.calls == 0 {
            mine.idle = Task { [weak self, weak mine, outsideIdle] in
                try? await Task.sleep(for: .seconds(outsideIdle))
                guard !Task.isCancelled, let self, outside === mine else { return }
                endOutsideAndTell(.done)
            }
        }
        return reply
    }

    private func beginStretch(_ connection: OutsideSocket.Connection) -> Bool {
        guard let id = hands.beginOutside(session: connection.id) else { return false }
        outside = OutsideWork(connection, id: id, isAsk: false)
        let words = "Claude Code is using this Mac"
        if let kept = stretches[connection.id], notes.goOn(kept, id: id) {
        } else {
            notes.began(words, id: id, origin: .outside, rule: nil, model: nil, keepsSession: false)
        }
        show(words, id)
        return true
    }

    private func show(_ words: String, _ id: String) {
        questions.who = Self.outsideName
        place = Self.outsidePlace
        onIsland(.began(id: id, text: words, place: Self.outsidePlace))
        current = words
    }

    // MARK: ask

    struct OutsideAnswer {
        var text: String
        /// An ending of the journal, or "busy" or "refused".
        var ending: String
        var seconds = 0.0
        var steps = 0
        var conversation: String?

        var reply: ToolReply {
            var object: [String: Any] = ["answer": text, "ending": ending, "seconds": NSDecimalNumber(string: String(format: "%.1f", seconds)), "steps": steps]
            var words = text
            if let conversation {
                object["conversation"] = conversation
                words += "\n\nConversation: \(conversation). Give it as conversation to go on."
            }
            return ToolReply(words, isError: ending != "done", data: try? JSONSerialization.data(withJSONObject: object))
        }
    }

    /// As if it was typed, without speech, and apart from the person's conversation.
    func askFromOutside(_ words: String, continuing: String?, from connection: OutsideSocket.Connection) async -> OutsideAnswer {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return OutsideAnswer(text: "There is nothing to do.", ending: "refused") }
        if let refusal = refusal(for: connection) {
            if refusal.ending == "busy", continuing == nil, let answer = await askBeside(words, from: connection) { return answer }
            return OutsideAnswer(text: refusal.why, ending: refusal.ending)
        }
        // Its own look and act end first.
        if outside != nil { endOutsideAndTell(.done) }
        var session: String?
        if let continuing {
            outsideWaits = connection
            let why = await openConversation(continuing, for: connection)
            // They, or a Stop, may have come first meanwhile.
            guard outsideWaits === connection else {
                return hands.isStopped
                    ? OutsideAnswer(text: "Stopped before it began.", ending: "stopped")
                    : OutsideAnswer(text: "The person asked skymac for something else first.", ending: "replaced")
            }
            outsideWaits = nil
            if let why { return OutsideAnswer(text: why, ending: "refused") }
            if let refusal = refusal(for: connection) { return OutsideAnswer(text: refusal.why, ending: refusal.ending) }
            session = continuing.lowercased()
        }
        // A rule, as for typed words. Not in a conversation that goes on.
        let rule = session == nil ? QuickRules.read(words, apps: quick.apps.all) : nil
        if rule == .stop {
            stop()
            return OutsideAnswer(text: "Stopped.", ending: "done")
        }
        // What a rule does here uses nothing that was allowed.
        guard let id = hands.beginOutside(session: rule == nil ? connection.id : nil) else { return OutsideAnswer(text: "skymac is busy.", ending: "busy") }
        let mine = OutsideWork(connection, id: id, isAsk: true)
        mine.wasMuted = voice.isMuted
        voice.isMuted = true
        outside = mine
        brain.latestSession = nil
        notes.began(words, id: id, origin: .outside, rule: rule, model: model)
        show(words, id)
        return await withCheckedContinuation { done in
            mine.done = { done.resume(returning: $0) }
            work = Task { await run(words, id, rule: rule, session: session) }
        }
    }

    private func run(_ words: String, _ id: String, rule: QuickRequest?, session: String?) async {
        guard hands.request == id else { return }
        if let rule {
            let outcome = await quick.run(rule, said: words, in: nil, for: id)
            guard hands.request == id else { return }
            if let outcome { return finishOutside(id, outcome.isDone ? .done : .failed, outcome.says, conversation: nil) }
            notes.passedOn(id, model: model)
            if let mine = outside { hands.join(mine.connection.id) }
        }
        var (text, ending, conversation) = ("", Journal.Entry.Ending.done, String?.none)
        do {
            brain.isForOutside = true
            // No skills, no lesson and nothing of what the person did: those are theirs.
            let answer = try await brain.run(Self.situation(nil) + words, id: id, continuing: session, skills: []) { [weak self] tool in
                if !tool.hasPrefix("mcp__skymac__") { self?.onIsland(.tool(id: id, Island.Tool(tool, [:]))) }
            }
            (text, conversation) = (answer.text, answer.session)
            if answer.isError { ending = .failed }
            guard hands.request == id else { return }
            notes.tokens(id, answer.tokens)
        } catch {
            text = "That didn’t work. \(error.localizedDescription)"
            ending = RequestNotes.ending(.failed(Island.Failure(error)))
        }
        guard hands.request == id else { return }
        finishOutside(id, ending, text, conversation: conversation ?? brain.latestSession)
    }

    private func finishOutside(_ id: String, _ ending: Journal.Entry.Ending, _ text: String, conversation: String?) {
        guard outside?.id == id else { return }
        onIsland(.ended(id: id, ending == .done ? .done(isSilent: true) : .failed(.other), speech: nil))
        endOutside(ending, text, conversation: conversation)
    }

    private func endOutsideAndTell(_ ending: Journal.Entry.Ending) {
        guard let id = outside?.id else { return }
        endOutside(ending)
        onIsland(.ended(id: id, ending == .done ? .done(isSilent: true) : .stopped, speech: nil))
    }

    /// Ends what runs from outside, if anything does. It does not cut off what skymac still says to the person.
    func endOutside(_ ending: Journal.Entry.Ending, _ text: String? = nil, conversation: String? = nil) {
        guard let mine = outside else { return }
        outside = nil
        mine.idle?.cancel()
        let session = mine.isAsk ? conversation ?? brain.latestSession : nil
        let kept = notes.end(ending)
        if !mine.isAsk, mine.connection.isOpen { stretches[mine.connection.id] = kept }
        end()
        if mine.isAsk {
            work?.cancel()
            work = nil
            brain.stop()
            voice.isMuted = mine.wasMuted
        }
        current = nil
        let why =
            switch ending {
            case .stopped: "Stopped. The person, or whoever asked, ended it."
            case .replaced: "The person asked skymac for something else, so this was not finished."
            default: "skymac quit, so this was not finished."
            }
        mine.done?(OutsideAnswer(
            text: text ?? why, ending: ending.rawValue, seconds: Date.now.timeIntervalSince(mine.started), steps: mine.steps,
            conversation: session?.lowercased()))
    }

    /// Gives up the wait for an unlock, and takes its question off the screen.
    func giveUpWaiting() {
        guard outsideWaits != nil else { return }
        outsideWaits = nil
        if isAskingForOutside { journal?.details.lock() }
        onChange()
    }

    /// The program took its `ask` back. That is no Stop: nothing is held.
    func outsideCancelled(_ connection: OutsideSocket.Connection) {
        if outsideWaits === connection { giveUpWaiting() }
        endTasks(of: connection)
        if let outside, outside.connection === connection, outside.isAsk { endOutsideAndTell(.stopped) }
    }

    func outsideClosed(_ connection: OutsideSocket.Connection) {
        if outsideWaits === connection { giveUpWaiting() }
        endTasks(of: connection)
        if let outside, outside.connection === connection { endOutsideAndTell(outside.isAsk ? .stopped : .done) }
        stretches[connection.id] = nil
        hands.endConsent(session: connection.id, isOutside: true, .connection)
    }

    // MARK: Going on with a conversation

    /// Whether this conversation began from outside, as far as the journal goes.
    func isFromOutside(_ id: UUID) -> Bool { journal?.entries.contains { $0.origin == .outside && $0.session == id } == true }

    /// Nil once its files are where Claude Code finds them, or why not.
    private func openConversation(_ text: String, for connection: OutsideSocket.Connection) async -> String? {
        await journal?.load()
        guard let id = UUID(uuidString: text), let journal, isFromOutside(id) else { return "No conversation from outside skymac has that id." }
        guard let sessions else { return nil }
        // For an hour after its last use it can just go on. After that it is sealed like the others.
        if await sessions.isFresh(id) { return nil }
        guard await sessions.isThere(id) else { return "skymac no longer has that conversation." }
        let reason = "continue a conversation for a program outside skymac, such as Claude Code"
        // Given up before it was asked.
        guard outsideWaits === connection else { return nil }
        isAskingForOutside = true
        let isUnlocked = await journal.details.unlockForOutside(reason)
        isAskingForOutside = false
        guard isUnlocked else { return "The person did not unlock it on the Mac, so it is not continued." }
        defer { journal.details.lock() }
        // Their yes counts for nothing if the one who asked is gone, or may no longer ask.
        guard outsideWaits === connection, connection.isOpen, letsOutside else { return "It was given up, so it is not continued." }
        switch await sessions.giveBack(id) {
        case .given: return nil
        case .gone: return "skymac no longer has that conversation."
        default: return "That conversation could not be put back."
        }
    }

    // MARK: status and activity

    func statusFromOutside() -> ToolReply {
        let isOutside = outside != nil || outsideWaits != nil || current == nil && side.running.contains(where: \.isOutside)
        let running = isOutside ? "a request from outside" : current != nil || !side.running.isEmpty ? "the person's request" : "nothing"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let object: [String: Any] = ["running": running, "recording": isRecording(), "held": hands.isStopped, "version": version]
        var text = "Running: \(running)\nRecording: \(isRecording() ? "on" : "off")\nVersion: \(version)"
        if hands.isStopped { text += "\nStopped: nothing from outside begins until the person says so." }
        return ToolReply(text, data: try? JSONSerialization.data(withJSONObject: object))
    }

    /// The same general words as the Activity page shows without unlocking. Never a request's words or a control's name.
    func activityFromOutside() async -> ToolReply {
        await journal?.load()
        let today = (journal?.entries ?? []).filter { Calendar.current.isDateInToday($0.started) }.prefix(200)
        let lines = today.flatMap { entry in
            let head = "\(entry.started.formatted(date: .omitted, time: .shortened))  \(ActivityWords.title(entry)). \(ActivityWords.ending(entry)), \(ActivityWords.length(entry))"
            let steps = ActivityWords.steps(entry.steps)
            var more = steps.isEmpty ? [] : [steps]
            more += entry.approvals.map(ActivityWords.answer) + entry.refusals.map(ActivityWords.refusal)
            more += (entry.access ?? []).map(ActivityWords.access)
            return [head] + more.map { "    " + $0 }
        }
        return ToolReply(lines.isEmpty ? "No requests today." : lines.joined(separator: "\n"))
    }
}

/// The request from outside that runs.
@MainActor
final class OutsideWork {
    let connection: OutsideSocket.Connection
    let id: String
    let isAsk: Bool
    let started = Date.now
    var steps = 0
    /// look and act under way, and the wait that ends it once there are none.
    var calls = 0
    var idle: Task<Void, Never>?
    var done: ((Agent.OutsideAnswer) -> Void)?
    var wasMuted = false

    init(_ connection: OutsideSocket.Connection, id: String, isAsk: Bool) { (self.connection, self.id, self.isAsk) = (connection, id, isAsk) }
}

/// Answers the outside socket. A connection stands for itself where the MCP server passes on the request.
@MainActor
final class OutsideDoor: ToolHost {
    private weak var agent: Agent?
    private lazy var server = MCPServer.outside(host: self)
    private var connections: [String: OutsideSocket.Connection] = [:]
    /// The JSON-RPC id of each connection's `ask` that runs, so that it can be taken back.
    private var asking: [String: AnyHashable] = [:]
    var socket: OutsideSocket?

    init(_ agent: Agent) { self.agent = agent }

    func handle(_ line: Data, from connection: OutsideSocket.Connection) async -> Data? {
        if connection.isOpen { connections[connection.id] = connection }
        let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        let (method, params) = (message?["method"] as? String, message?["params"] as? [String: Any])
        if method == "notifications/cancelled" {
            if let id = params?["requestId"] as? AnyHashable, asking[connection.id] == id { agent?.outsideCancelled(connection) }
            return nil
        }
        let name = method == "tools/call" ? params?["name"] as? String : nil
        // One more than the limit is only there to stop, or to ask what runs.
        if connection.isSpare, name != "stop", name != "status" { return Self.turnedAway(message) }
        let isAsk = name == "ask" && asking[connection.id] == nil
        if isAsk { asking[connection.id] = message?["id"] as? AnyHashable }
        defer { if isAsk { asking[connection.id] = nil } }
        return await server.handle(line, for: connection.id)
    }

    private static func turnedAway(_ message: [String: Any]?) -> Data? {
        guard let id = message?["id"] else { return nil }
        let words = "Too many programs are connected to skymac (\(OutsideSocket.most) at once). Close one of them. stop and status still work."
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if message?["method"] as? String == "tools/call" {
            reply["result"] = ["content": [["type": "text", "text": words]], "isError": true] as [String: Any]
        } else {
            reply["error"] = ["code": -32000, "message": words] as [String: Any]
        }
        return (try? JSONSerialization.data(withJSONObject: reply)).map { $0 + Data("\n".utf8) }
    }

    func closed(_ connection: OutsideSocket.Connection) {
        connections[connection.id] = nil
        agent?.outsideClosed(connection)
    }

    func hidden(for _: String?) -> Set<String> { agent?.hands.mayAskConsent(true) == true ? [] : ["consent"] }

    func call(_ tool: String, _ arguments: [String: Any], for id: String?) async -> ToolReply {
        guard let agent, agent.letsOutside, let connection = id.flatMap({ connections[$0] }) else { return ToolReply("skymac is not taking requests.", isError: true) }
        switch tool {
        case "look", "act", "consent": return await agent.useFromOutside(tool, arguments, from: connection)
        case "ask":
            guard let text = arguments["text"] as? String else { return ToolReply("ask needs text.", isError: true) }
            return await agent.askFromOutside(text, continuing: arguments["conversation"] as? String, from: connection).reply
        case "status": return agent.statusFromOutside()
        case "stop":
            let ran = agent.current != nil || agent.outsideWaits != nil || !agent.side.running.isEmpty
            agent.stop()
            return ToolReply(ran ? "Stopped." : "Nothing was running.")
        // For the command, and not offered as a tool.
        case "activity": return await agent.activityFromOutside()
        default: return ToolReply("skymac has no tool of that name here.", isError: true)
        }
    }
}
