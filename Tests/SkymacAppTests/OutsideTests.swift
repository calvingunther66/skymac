import Foundation
import LocalAuthentication
import SkymacCore
import SkymacMemory
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// Programs outside skymac: the real command as a process, a brain that a test plays, and temporary folders.
/// Nothing here acts, speaks or listens, and Claude Code is not run.
@MainActor
@Suite(.serialized) final class OutsideTests {
    private let desk = Desk()
    private var agent: Agent { desk.agent }
    private var brain: PlayedBrain { desk.brain }

    init() throws { try desk.open() }

    /// A request of the person's, which runs until the test finishes it.
    private func person(_ words: String) async throws {
        let count = brain.requests.count
        agent.ask(words, speaking: false, typed: true)
        try await until { self.brain.requests.count > count }
    }

    /// The command `ask`, once the brain has it.
    private func ask(_ words: String, _ more: [String] = []) async throws -> Command {
        let count = brain.requests.count
        let command = try desk.command(["ask", words, "--json"] + more)
        try await until { self.brain.requests.count > count }
        return command
    }

    @Test func itIsOffAndTheSocketIsOnlyThereWhileItIsOn() async throws {
        let path = desk.socket
        #expect(agent.letsOutside)
        #expect((try FileManager.default.attributesOfItem(atPath: path))[.posixPermissions] as? Int == 0o600)
        #expect((try FileManager.default.attributesOfItem(atPath: agent.folder.path))[.posixPermissions] as? Int == 0o700)
        #expect(agent.setLetsOutside(false))
        #expect(!FileManager.default.fileExists(atPath: path))
        // skymac runs, as its own socket says, and is not switched on.
        #expect(try await desk.command(["status"]).result().code == 4)
        #expect(agent.setLetsOutside(true))
        #expect(try await desk.command(["status"]).result().code == 0)
        agent.settingsWereReset()
        #expect(!agent.letsOutside && !FileManager.default.fileExists(atPath: path))

        // A new one is off until it is turned on, also once it opens its sockets.
        let other = Desk()
        try other.open(on: false)
        #expect(!other.agent.letsOutside && !FileManager.default.fileExists(atPath: other.socket))
        let ask = try await other.command(["ask", "one"]).result()
        #expect(ask.code == 4 && ask.errors.contains("Not switched on"))
    }

    @Test func theCommandSaysHowItIsUsed() async throws {
        for wrong in [[], ["ask"], ["ask", " "], ["ask", "a", "b"], ["ask", "a", "--continue"], ["ask", "a", "--loud"], ["status", "now"], ["dance"], ["--socket"]] {
            #expect(try await desk.command(wrong, bare: wrong == ["--socket"]).result().code == 2, "\(wrong)")
        }
        let help = try await desk.command(["help"]).result()
        #expect(help.code == 0 && help.output.contains("3 skymac is not running"))
        let gone = try Command(["--socket", "/nowhere/outside.sock", "status"])
        let result = await gone.result()
        #expect(result.code == 3 && result.errors.contains("not running"))
    }

    @Test func anAskIsAnsweredAsAnOutsideRequest() async throws {
        let command = try await ask("TELLTALE sort my mail")
        #expect(brain.requests.last?.hasSuffix("TELLTALE sort my mail") == true)
        #expect(brain.outside == [true] && brain.continuing == [nil])
        #expect(agent.current == "TELLTALE sort my mail" && agent.place == Agent.outsidePlace && !agent.isPersonBusy)
        #expect(desk.voice.isMuted)
        _ = await agent.tools.call("act", ["app": "no such app", "steps": [["wait": 0.0]]], for: brain.ids.last)
        let session = UUID()
        brain.finish("Four.", session: session.uuidString)
        let result = await command.result()
        #expect(result.code == 0, "\(result.errors)")
        let object = try #require(result.object)
        #expect(object["answer"] as? String == "Four." && object["ending"] as? String == "done")
        #expect(object["conversation"] as? String == session.uuidString.lowercased())
        #expect(object["seconds"] as? Double != nil && object["steps"] as? Int == 0)
        #expect(!desk.voice.isMuted && desk.voice.said.isEmpty && agent.current == nil && agent.hands.request == nil)

        let entry = try #require(desk.journal.entries.first)
        #expect(entry.origin == .outside && entry.session == session && entry.by == .claude)
        #expect(ActivityWords.title(entry).hasPrefix("From Claude Code"))

        // Without --json the answer is alone on standard output.
        let plain = try desk.command(["ask", "again"])
        try await until { self.brain.requests.count == 2 }
        brain.finish("Five.", session: session.uuidString)
        let second = await plain.result()
        #expect(second.output == "Five.\n" && second.errors.contains("Conversation: \(session.uuidString.lowercased())"))

        let failing = try await ask("three")
        brain.finish("No luck.", isError: true)
        let third = await failing.result()
        #expect(third.code == 1 && third.object?["ending"] as? String == "failed")
    }

    /// An older skymac does not know the origin, and would drop a whole line that it cannot read.
    @Test func anOlderSkymacKeepsTheEntry() async throws {
        let command = try await ask("one")
        brain.finish("Done")
        _ = await command.result()
        desk.journal.flush()
        let line = try #require(try String(contentsOf: desk.file, encoding: .utf8).split(separator: "\n").first)
        struct Old: Decodable {
            enum Origin: String, Decodable { case spoken, typed, shortcut }
            var origin: Origin
        }
        #expect(try JSONDecoder().decode(Old.self, from: Data(line.utf8)).origin == .typed)
        let again = Journal(file: desk.file, details: DetailLock(folder: nil), defaults: desk.defaults)
        await again.load()
        #expect(again.entries.map(\.origin) == [.outside])
    }

    @Test func aRuleAnswersWithoutTheBrainOrAConversation() async throws {
        let result = try await desk.command(["ask", "what time is it", "--json"]).result()
        #expect(result.code == 0 && brain.requests.isEmpty)
        #expect(result.object?["conversation"] == nil && result.object?["answer"] as? String != nil)
        #expect(desk.voice.said.isEmpty && desk.journal.entries.first?.origin == .outside)
    }

    @Test func statusStopAndActivity() async throws {
        agent.isRecording = { true }
        let idle = try await desk.command(["status"]).result()
        #expect(idle.output.contains("Running: nothing") && idle.output.contains("Recording: on") && idle.output.contains("Version: "))
        #expect(try await desk.command(["activity"]).result().output == "No requests today.\n")
        #expect(try await desk.command(["stop"]).result().output == "Nothing was running.\n")
        #expect(!agent.hands.isStopped)

        try await person("TELLTALE one")
        #expect(try await desk.command(["status"]).result().output.contains("Running: the person's request"))
        // Stop is always allowed, also on the person's own.
        #expect(try await desk.command(["stop"]).result().output == "Stopped.\n")
        #expect(agent.current == nil && agent.hands.isStopped)
        let activity = try await desk.command(["activity"]).result()
        #expect(activity.code == 0 && activity.output.contains("Typed") && activity.output.contains("Stopped"))
        #expect(!activity.output.contains("TELLTALE"))
    }

    @Test func thePersonComesFirst() async throws {
        try await person("mine")
        let busy = try await desk.command(["ask", "one", "--json"]).result()
        #expect(busy.code == 1 && busy.object?["ending"] as? String == "busy")
        let client = try desk.client()
        #expect(try await client.call("look").contains("busy"))
        #expect(agent.current == "mine" && brain.stops == 1)
        brain.finish("Done")
        try await until { self.agent.current == nil }

        // Outside never replaces another from outside.
        let first = try await ask("first")
        #expect(try await desk.command(["ask", "second", "--json"]).result().object?["ending"] as? String == "busy")
        #expect(try await client.call("act", ["app": "no such app", "steps": [["wait": 0]]]).contains("busy"))
        #expect(agent.current == "first")

        // Theirs replaces it, and does not go on with it or hear of it.
        try await person("theirs")
        let replaced = await first.result()
        #expect(replaced.code == 1 && replaced.object?["ending"] as? String == "replaced")
        #expect(brain.continuing.last == .some(nil) && brain.outside.last == false)
        #expect(brain.requests.last?.contains("first") == false)
        #expect(desk.journal.entries.first?.ending == .replaced)
    }

    @Test func stopHoldsOutsideUntilThePersonSaysSo() async throws {
        let running = try await ask("one")
        agent.hands.hearEscape(at: 100)
        agent.hands.hearEscape(at: 100.4)
        #expect(await running.result().object?["ending"] as? String == "stopped")
        #expect(agent.isOutsideHeld && agent.hands.beginOutside() == nil && agent.hands.isStopped)
        let client = try desk.client()
        #expect(try await client.call("look").contains("pressed Stop"))
        #expect(try await client.call("ask", ["text": "two"]).contains("pressed Stop"))
        #expect(try await desk.command(["ask", "two", "--json"]).result().object?["ending"] as? String == "stopped")
        #expect(brain.requests.count == 1)

        agent.letOutsideGoOn()
        #expect(!agent.isOutsideHeld)
        let next = try await ask("three")
        // From outside, too: it holds what was from outside.
        #expect(try await desk.command(["stop"]).result().code == 0)
        #expect(await next.result().object?["ending"] as? String == "stopped")
        #expect(agent.isOutsideHeld)
        // Their own request lifts it.
        try await person("mine")
        brain.finish("Done")
        try await until { self.agent.current == nil }
        #expect(!agent.isOutsideHeld)
    }

    @Test func aStopOfTheirOwnRequestHoldsOutsideToo() async throws {
        try await person("mine")
        agent.stop()
        #expect(agent.hands.beginOutside() == nil && agent.hands.isStopped)
    }

    @Test func aConnectionThatClosesEndsItsRequest() async throws {
        let command = try await ask("one")
        let stops = brain.stops
        command.kill()
        try await until { self.agent.current == nil }
        #expect(brain.stops > stops && agent.hands.request == nil && !agent.hands.isStopped)

        let client = try desk.client()
        _ = try await client.call("act", ["app": "no such app", "steps": [["wait": 0]]])
        #expect(agent.current != nil && agent.hands.request != nil)
        client.kill()
        try await until { self.agent.current == nil }
        #expect(agent.hands.request == nil)
    }

    @Test func turningItOffEndsWhatRuns() async throws {
        let command = try await ask("one")
        agent.setLetsOutside(false)
        let result = await command.result()
        #expect(result.code == 1)
        #expect(agent.current == nil && agent.hands.request == nil && brain.stops > 0)
    }

    @Test func theToolsOfAnOutsideProgram() async throws {
        let client = try desk.client()
        let hello = try await client.send("initialize")
        let words = (hello["result"] as? [String: Any])?["instructions"] as? String
        #expect(words?.contains("outside") == false && words?.contains("recall") == false)
        #expect(try await client.tools() == ["look", "act", "consent", "ask", "status", "stop"])
        for tool in ["recall", "learn", "skill", "say", "listen"] {
            #expect(try await client.call(tool).contains("no tool of that name"), "\(tool)")
        }
        #expect(agent.current == nil)

        // skymac's own Claude, working for outside, has no more.
        let command = try await ask("one")
        let id = try #require(brain.ids.last)
        #expect(agent.tools.hidden(for: id) == ["recall", "learn", "skill", "say", "listen"])
        for tool in ["recall", "learn", "skill", "say", "listen"] {
            #expect(await agent.tools.call(tool, ["words": "tent"], for: id).text.contains("not for a request from outside"), "\(tool)")
        }
        brain.finish("Done")
        _ = await command.result()
        #expect(!agent.hands.knowsHistory)
        try await person("mine")
        #expect(agent.tools.hidden(for: brain.ids.last).isEmpty)
    }

    /// look and act are a request of the connection's own, one entry however often it begins.
    @Test func aConnectionLooksAndActs() async throws {
        agent.outsideIdle = 0.3
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        let (client, other) = (try desk.client(), try desk.client())
        let wait: [String: Any] = ["app": "no such app", "steps": [["wait": 0]]]
        #expect(try await client.call("act", wait).contains("1. Done: waited"))
        guard case .began(_, _, let place) = events.first else { return #expect(Bool(false), "\(events)") }
        #expect(place == "From Claude Code" && agent.current != nil)
        #expect(try await other.call("act", wait).contains("busy"))
        // The same connection goes on, and can hand a task over, which ends its own look and act.
        #expect(try await client.call("act", wait).contains("1. Done: waited"))
        try await until { self.agent.current == nil }
        #expect(agent.hands.request == nil)
        #expect(try await client.call("act", wait).contains("1. Done: waited"))
        try await until { self.agent.current == nil }
        #expect(desk.journal.entries.map(\.origin) == [.outside])
        #expect(desk.journal.entries.first?.ending == .done && desk.journal.entries.first?.session == nil)
        #expect(try await other.call("act", wait).contains("1. Done: waited"))
        try await until { self.agent.current == nil }
        #expect(desk.journal.entries.count == 2)
    }

    @Test func anOwnAskCanBeStoppedOnTheSameConnection() async throws {
        let client = try desk.client()
        try client.write("tools/call", ["name": "ask", "arguments": ["text": "one"]])
        try await until { self.brain.requests.count == 1 }
        try client.write("tools/call", ["name": "stop", "arguments": [:]])
        let replies = [try await client.read(), try await client.read()].map { "\($0)" }.joined()
        #expect(replies.contains("Stopped.") && replies.contains("stopped"))
        #expect(agent.current == nil)
    }

    @Test func theCardSaysWhoWantsIt() async throws {
        let command = try await ask("one")
        let id = try #require(brain.ids.last)
        let file = AppContext(name: "Finder", bundleID: "com.apple.finder")
        let refused = try await agent.hands.permit(.open("/etc"), nil, file, says: "open it", for: id)
        #expect(refused != nil)
        #expect(desk.cards.map(\.who) == ["Claude Code, from outside skymac"])
        brain.finish("Done")
        _ = await command.result()
    }

    /// What the person's conversation read says nothing about one from outside, and stays theirs.
    @Test func theirHistoryIsNotOutsides() async throws {
        let address = "https://example.com/?q=tent"
        let app = AppContext(name: "Safari", bundleID: "com.apple.Safari")
        agent.hands.knowsHistory = true
        let mine = agent.hands.begin()
        _ = try await agent.hands.permit(.open(address), nil, app, says: "open it", for: mine)
        #expect(desk.cards.count == 1)
        agent.hands.end()
        let theirs = try #require(agent.hands.beginOutside())
        #expect(try await agent.hands.permit(.open(address), nil, app, says: "open it", for: theirs) == nil)
        #expect(desk.cards.count == 1 && agent.hands.knowsHistory)
    }

    @Test func conversationsAreKeptApart() async throws {
        let (mine, theirs) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        try await person("PRIVATE-first")
        brain.finish("Done", session: mine)
        try await until { self.agent.current == nil }
        try await person("PRIVATE-broken-off")
        // A rule takes its place, and Claude hears of that with their next request.
        agent.ask("what time is it", speaking: false, typed: true)
        try await until { self.agent.current == nil }

        let command = try await ask("one")
        #expect(brain.continuing.last == .some(nil))
        #expect(brain.requests.last?.contains("PRIVATE") == false)
        brain.finish("Done", session: theirs)
        _ = await command.result()

        try await person("next")
        #expect(brain.continuing.last == mine)
        // What they did meanwhile is still theirs to hear.
        #expect(brain.requests.last?.contains("PRIVATE-broken-off") == true)
        brain.finish("Done", session: mine)
        try await until { self.agent.current == nil }

        // Neither way can one go on with the other.
        #expect(!agent.resume(try #require(UUID(uuidString: theirs))))
        for id in [mine, UUID().uuidString, "../x"] {
            let refused = try await desk.command(["ask", "more", "--continue", id, "--json"]).result()
            #expect(refused.code == 1 && refused.object?["ending"] as? String == "refused", "\(id)")
        }
        #expect(brain.requests.count == 4)
    }

    /// The unlock can be answered after nobody waits for it any more.
    @Test func aWaitThatWasGivenUpUnsealsNothing() async throws {
        let claude = try PretendClaude()
        let files = claude.files(seal: desk.journal.details)
        _ = await files.kept()
        let same = Desk(touch: desk.touch, journal: desk.journal)
        try same.open { claude.brain() }
        same.agent.sessions = files
        let first = try await same.command(["ask", "one", "--json"]).result()
        let id = try #require(first.object?["conversation"] as? String)
        claude.clock.pass(3601)
        await files.putAway()
        #expect(!claude.has(id))

        desk.touch.holds = true
        for (number, giveUp) in ["stop", "gone", "person", "off"].enumerated() {
            let asked = desk.touch.asked
            let command = try same.command(["ask", "two", "--continue", id, "--json"])
            try await until { self.desk.touch.asked > asked }
            #expect(try await same.command(["status"]).result().output.contains("a request from outside"))
            switch giveUp {
            case "stop": #expect(try await same.command(["stop"]).result().output == "Stopped.\n")
            case "gone": command.kill()
            case "person": same.agent.ask("what time is it", speaking: false, typed: true)
            default: same.agent.setLetsOutside(false)
            }
            try await until { same.agent.outsideWaits == nil }
            // They say yes all the same.
            desk.touch.release()
            let result = await command.result()
            if giveUp == "stop" {
                #expect(result.object?["ending"] as? String == "stopped")
                #expect(same.agent.isOutsideHeld)
                same.agent.letOutsideGoOn()
            }
            if giveUp == "person" { #expect(result.object?["ending"] as? String == "replaced") }
            try await Task.sleep(for: .milliseconds(100))
            #expect(!claude.has(id) && claude.runs == 1, "\(number) \(giveUp)")
            #expect(desk.journal.details.state == .locked)
        }
    }

    /// A later conversation must not put off an earlier one's end.
    @Test func theSoonestHourEndsOnTime() async throws {
        let claude = try PretendClaude()
        let files = claude.files(seal: desk.journal.details)
        _ = await files.kept()
        let (older, sooner) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        func use(_ id: String) async throws {
            await files.began(id, isOutside: true)
            try claude.write(id)
            await files.ended(id)
        }
        try await use(older)
        try await use(sooner)
        claude.clock.pass(3000)
        try await use(older)
        claude.clock.pass(599)
        await files.putAway()
        #expect(claude.has(older) && claude.has(sooner))
        for _ in 0..<500 where claude.has(sooner) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!claude.has(sooner) && claude.has(older))
    }

    @Test func aConversationGoesOnForAnHourAndThenNeedsThePerson() async throws {
        let claude = try PretendClaude()
        let files = claude.files(seal: desk.journal.details)
        _ = await files.kept()
        // The journal's lock seals them, so it is the one that unlocks.
        let same = Desk(touch: desk.touch, journal: desk.journal)
        try same.open { claude.brain() }
        same.agent.sessions = files

        let first = try await same.command(["ask", "one", "--json"]).result()
        let id = try #require(first.object?["conversation"] as? String, "\(first)")
        #expect(claude.arguments.contains("A program on this Mac") && !claude.arguments.contains("AgentPages"))
        // Their own request, which puts away what it does not go on with, leaves this one its hour.
        same.agent.ask("mine", speaking: false, typed: true)
        try await until { same.agent.current == nil }
        await files.putAway()
        #expect(claude.has(id))

        let again = try await same.command(["ask", "two", "--continue", id, "--json"]).result()
        #expect(again.object?["conversation"] as? String == id && self.desk.touch.asked == 0, "\(again)")

        claude.clock.pass(3601)
        await files.putAway()
        #expect(!claude.has(id))
        self.desk.touch.answer = false
        let runs = claude.runs
        let refused = try await same.command(["ask", "three", "--continue", id, "--json"]).result()
        #expect(refused.object?["ending"] as? String == "refused" && self.desk.touch.asked == 1)
        #expect(self.desk.touch.reasons.last?.contains("outside skymac") == true)
        #expect(claude.runs == runs && !claude.has(id))

        self.desk.touch.answer = true
        let after = try await same.command(["ask", "four", "--continue", id, "--json"]).result()
        #expect(after.code == 0 && after.object?["conversation"] as? String == id, "\(after)")
        // Nothing stays unlocked for it.
        #expect(self.desk.journal.details.state == .locked)

        // Also with "Show Details Without Unlocking", the person is asked.
        #expect(await self.desk.journal.setShowsFreely(true))
        claude.clock.pass(3601)
        await files.putAway()
        let asked = self.desk.touch.asked
        #expect(try await same.command(["ask", "five", "--continue", id]).result().code == 0)
        #expect(self.desk.touch.asked == asked + 1)
    }

    @Test func anAskThatIsTakenBackEnds() async throws {
        let client = try desk.client()
        try client.write("tools/call", ["name": "ask", "arguments": ["text": "one"]])
        try await until { self.brain.requests.count == 1 }
        // Not some other request.
        try client.notify("notifications/cancelled", ["requestId": 99])
        try await Task.sleep(for: .milliseconds(200))
        #expect(agent.current == "one")
        try client.notify("notifications/cancelled", ["requestId": 1])
        try await until { self.agent.current == nil }
        #expect(agent.hands.request == nil && !agent.hands.isStopped && brain.stops > 0)
    }

    @Test func anOrphanedServerEndsItsAsk() async throws {
        let client = try desk.client()
        try client.write("tools/call", ["name": "ask", "arguments": ["text": "one"]])
        try await until { self.brain.requests.count == 1 }
        client.abandon()
        try await until { self.agent.current == nil }
        #expect(agent.hands.request == nil)
    }

    @Test func watchingEndsOutsideWorkOnTheIslandToo() async throws {
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        let command = try await ask("one")
        agent.watch()
        #expect(await command.result().object?["ending"] as? String == "replaced")
        #expect(events.contains { if case .ended(_, .stopped, _) = $0 { true } else { false } })
        agent.stopWatching()
    }

    /// The setting is a file that any program of this user can write. So it opens nothing, and each start needs the person's click.
    @Test func aStoredSettingOpensNothing() async throws {
        agent.close()
        #expect(desk.defaults.bool(forKey: Agent.outsideKey))
        try desk.open(on: false)
        #expect(!agent.letsOutside && agent.remindsOfOutside && !FileManager.default.fileExists(atPath: desk.socket))
        #expect(try await desk.command(["status"]).result().code == 4)

        // Written by another program while skymac runs, too, and with a request of the person's.
        desk.defaults.set(false, forKey: Agent.outsideKey)
        desk.defaults.set(true, forKey: Agent.outsideKey)
        try await person("mine")
        #expect(!agent.letsOutside && !FileManager.default.fileExists(atPath: desk.socket))
        #expect(try await desk.command(["ask", "one"]).result().code == 4)

        // Their click turns it on, and leaving it off ends the reminder.
        #expect(agent.setLetsOutside(true) && agent.letsOutside && !agent.remindsOfOutside)
        #expect(agent.setLetsOutside(false) && !agent.remindsOfOutside)
    }

    /// With the person's lasting yes it is on again after a start, until they turn it off.
    @Test func aLastingYesOutlastsARestartAndTurningItOffEndsIt() async throws {
        var yes = lasting()
        #expect(!agent.staysOutside)
        #expect(!(await agent.keepOutside()))
        agent.lastingYes = yes
        #expect(await agent.keepOutside() && agent.staysOutside)

        func restart() throws {
            agent.close()
            try desk.open(on: false)
            agent.lastingYes = yes
            #expect(!agent.letsOutside)
            agent.resumeOutside()
        }
        try restart()
        #expect(agent.letsOutside && agent.staysOutside && !agent.isOutsideHeld)
        #expect(try await desk.command(["status"]).result().code == 0)

        // A Stop holds over it, too.
        agent.hands.stop()
        #expect(agent.isOutsideHeld)
        try restart()
        #expect(agent.isOutsideHeld)
        // It is written down at once, for a skymac that does not get to quit in order.
        #expect(desk.defaults.bool(forKey: Agent.outsideHeldKey))
        agent.letOutsideGoOn()
        #expect(!desk.defaults.bool(forKey: Agent.outsideHeldKey))
        try restart()
        #expect(agent.letsOutside && !agent.isOutsideHeld)

        // A setting that says off is enough for off.
        agent.close()
        desk.defaults.set(false, forKey: Agent.outsideKey)
        try desk.open(on: false)
        agent.lastingYes = yes
        agent.resumeOutside()
        #expect(!agent.letsOutside)

        #expect(agent.setLetsOutside(true) && agent.staysOutside)
        #expect(agent.setLetsOutside(false) && !yes.isGiven)
        desk.defaults.set(true, forKey: Agent.outsideKey)
        try restart()
        #expect(!agent.letsOutside && agent.remindsOfOutside)

        // They said no to macOS, and they turned it off while it asked.
        yes.make = { _ in }
        agent.setLetsOutside(true)
        agent.lastingYes = yes
        #expect(!(await agent.keepOutside()) && agent.letsOutside)
        yes.make = { [agent] in
            await agent.setLetsOutside(false)
            Self.make($0)
        }
        agent.lastingYes = yes
        #expect(!(await agent.keepOutside()) && !yes.isGiven)
    }

    private func lasting() -> LastingYes {
        LastingYes(file: desk.folder.appending(path: "lasting/outside-1"), owner: getuid()) { Self.make($0) }
    }

    private nonisolated static func make(_ file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o644])
    }

    /// What the person's own programs can write is no yes.
    @Test func onlyWhatTheOwnerAloneCouldMakeIsALastingYes() async throws {
        let yes = lasting(), folder = yes.file.deletingLastPathComponent().path, path = yes.file.path
        #expect(!yes.isGiven && yes.takeBack())
        #expect(await yes.give())
        // Not root's.
        #expect(!LastingYes(file: yes.file).isGiven)
        for (what, right) in [(path, 0o644), (folder, 0o755)] {
            for wrong in [right | 0o020, right | 0o002] {
                try FileManager.default.setAttributes([.posixPermissions: wrong], ofItemAtPath: what)
                #expect(!yes.isGiven)
            }
            try FileManager.default.setAttributes([.posixPermissions: right], ofItemAtPath: what)
            #expect(yes.isGiven)
        }
        #expect(yes.takeBack() && !yes.isGiven)
        // A link to a file that would be one.
        let other = yes.file.deletingLastPathComponent().appending(path: "other")
        Self.make(other)
        #expect(LastingYes(file: other, owner: getuid()).isGiven)
        try FileManager.default.createSymbolicLink(at: yes.file, withDestinationURL: other)
        #expect(!yes.isGiven)
        #expect(LastingYes.standard.owner == 0 && LastingYes.standard.file.path.hasPrefix("/Library/Application Support/skymac/"))
        let command = LastingYes.command(URL(filePath: "/x y/it's"), user: "a b")
        #expect(command.contains("/usr/sbin/chown 0:0 '/x y/it'\\''s.new'"))
        // Its name comes last, once they may delete it.
        #expect(command.hasSuffix("/bin/chmod +a 'user:a b allow delete' '/x y/it'\\''s.new' && /bin/mv '/x y/it'\\''s.new' '/x y/it'\\''s'"))
    }

    /// Through them it could start skymac's own "Ask Claude", which counts as the person's.
    @Test func outsideMayNotUseWhatStartsShortcutsOrScripts() async throws {
        let shortcuts = AppContext(name: "Shortcuts", bundleID: "com.apple.shortcuts")
        let button = ActionTarget(role: "AXButton", names: ["Run"])
        let theirs = try #require(agent.hands.beginOutside())
        #expect(try await agent.hands.permit(.press, button, shortcuts, says: "press Run", for: theirs) != nil)
        for name in ["Shortcuts", "Automator", "Script Editor"] {
            let opened = try await agent.hands.permit(.open(name), nil, AppContext(name: name, bundleID: nil), says: "open it", for: theirs)
            #expect(opened != nil, "\(name)")
        }
        // Siri's new app has an id of its own, and a helper can have the name with an id that nobody knows.
        for app in [AppContext(name: "Siri", bundleID: "com.apple.campo"), AppContext(name: "Shortcuts", bundleID: "com.example.helper")] {
            #expect(try await agent.hands.permit(.press, button, app, says: "press Run", for: theirs) != nil)
            #expect(agent.hands.offLimits(app) != nil)
        }
        #expect(desk.cards.isEmpty)
        agent.hands.end()
        #expect(agent.hands.offLimits(AppContext(name: "Siri", bundleID: "com.apple.campo")) == nil)
        let mine = agent.hands.begin()
        #expect(try await agent.hands.permit(.press, button, shortcuts, says: "press Run", for: mine) == nil)
        #expect(try await agent.hands.permit(.open("Shortcuts"), nil, AppContext(name: "Shortcuts", bundleID: nil), says: "open it", for: mine) == nil)
    }

    @Test func aFloodAndAHangingClientBlockNobody() async throws {
        // Eight connections, and no more.
        let held = try (0..<8).map { _ in try Raw(desk.socket) }
        try await Task.sleep(for: .milliseconds(200))
        // Past them there is still room to ask what runs, or to stop, and for nothing else.
        #expect(try await desk.command(["status"]).result().code == 0)
        let ninth = try await desk.command(["ask", "one", "--json"]).result()
        #expect(ninth.code == 1 && ninth.errors.contains("Too many programs") && brain.requests.isEmpty)
        #expect(try await desk.command(["stop"]).result().output == "Nothing was running.\n")
        // Two that say nothing take those places, and give them back.
        let silent = try (0..<2).map { _ in try Raw(desk.socket) }
        try await Task.sleep(for: .milliseconds(200))
        let eleventh = try Raw(desk.socket)
        #expect(await eleventh.isClosed())
        for one in silent { #expect(await one.isClosed()) }
        silent.forEach { $0.close() }
        eleventh.close()
        #expect(!held[0].hasClosed())
        // One that never reads, and asks much at once, is dropped.
        let line = Data((#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"# + "\n").utf8)
        held[0].write(Data(Array(repeating: line, count: 200).joined()))
        #expect(await held[0].isClosed())
        // So is a line that is too long.
        held[1].write(Data(repeating: 32, count: 4_200_000))
        #expect(await held[1].isClosed())
        // All the while the person is served.
        try await person("mine")
        brain.finish("Done")
        try await until { self.agent.current == nil }
        held.forEach { $0.close() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await desk.command(["status"]).result().code == 0)
    }
}

/// Waits without blocking.
@MainActor
func until(_ isTrue: @MainActor () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(isTrue())
}

/// An agent in a temporary folder, with other programs let in.
@MainActor
final class Desk {
    let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
    private let suite = "skymac-outside-\(UUID().uuidString)"
    let defaults: UserDefaults
    let brain = PlayedBrain()
    let voice = PretendVoice()
    let touch: Touch
    let journal: Journal
    let file: URL
    private(set) var cards: [Question] = []
    /// What a card does while it is up. Without it the answer is no.
    var answer: (@MainActor (Question) async -> Hands.Answer)?
    private(set) var agent: Agent!
    private var clients: [Command] = []

    var socket: String { folder.appending(path: "outside.sock").path }

    init(touch: Touch = Touch(), journal: Journal? = nil) {
        defaults = UserDefaults(suiteName: suite)!
        self.touch = touch
        file = folder.appending(path: "requests.jsonl")
        self.journal = journal ?? Journal(file: file, details: DetailLock(folder: nil, authenticator: touch, defaults: defaults), defaults: defaults)
    }

    func open(on: Bool = true, brain made: (() -> any Brain)? = nil) throws {
        agent = try Agent(
            name: "mcp", folder: folder,
            ask: { [weak self] question in
                self?.cards.append(question)
                return await self?.answer?(question) ?? false
            },
            dismiss: {}, brain: { [brain] _, _ in made?() ?? brain }, voice: voice, ears: PretendEars().ears, journal: journal, defaults: defaults)
        // No test listens to real keys.
        agent.hands.startTap = { true }
        if on { #expect(agent.setLetsOutside(true)) }
    }

    isolated deinit {
        clients.forEach { $0.kill() }
        agent?.close()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// `bare`: without the path of the socket.
    func command(_ words: [String], bare: Bool = false) throws -> Command {
        let command = try Command(bare ? words : ["--socket", socket] + words)
        clients.append(command)
        return command
    }

    /// As Claude Code: the command's `mcp`.
    func client() throws -> Command { try command(["mcp"]) }
}

/// The built command, as a process.
final class Command: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var pending = Data()
    private var sent = 0

    init(_ arguments: [String]) throws {
        process.executableURL = try built("skymac-cli")
        process.arguments = arguments
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
        try process.run()
    }

    func kill() {
        if process.isRunning { process.terminate() }
    }

    /// Whoever ran it is gone: nothing more to say, and nobody reads.
    func abandon() {
        try? output.fileHandleForReading.close()
        try? input.fileHandleForWriting.close()
    }

    func notify(_ method: String, _ params: [String: Any]) throws {
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method, "params": params])
        try input.fileHandleForWriting.write(contentsOf: line + Data("\n".utf8))
    }

    struct Result {
        var code: Int32
        var output, errors: String
        var object: [String: Any]? { try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] }
    }

    func result() async -> Result {
        await Task.detached { [self] in
            let out = output.fileHandleForReading.readDataToEndOfFile()
            let err = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Result(code: process.terminationStatus, output: String(decoding: out, as: UTF8.self), errors: String(decoding: err, as: UTF8.self))
        }.value
    }

    func write(_ method: String, _ params: [String: Any] = [:]) throws {
        sent += 1
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": sent, "method": method, "params": params])
        try input.fileHandleForWriting.write(contentsOf: line + Data("\n".utf8))
    }

    /// The next line that comes back.
    func read() async throws -> [String: Any] {
        let line = await Task.detached { [self] in
            while true {
                if let end = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<end])
                    pending = Data(pending[(end + 1)...])
                    return line
                }
                let more = output.fileHandleForReading.availableData
                if more.isEmpty { return Data() }
                pending.append(more)
            }
        }.value
        return try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
    }

    func send(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        try write(method, params)
        return try await read()
    }

    func call(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> String {
        let reply = try await send("tools/call", ["name": tool, "arguments": arguments])
        let content = (reply["result"] as? [String: Any])?["content"] as? [[String: Any]]
        return content?.first?["text"] as? String ?? "\(reply)"
    }

    func tools() async throws -> [String] {
        let reply = try await send("tools/list")
        return ((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }
}

func built(_ name: String) throws -> URL {
    let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
    return URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound))).deletingLastPathComponent().appending(path: name)
}

/// A bare connection, for what the command would not do.
private final class Raw: @unchecked Sendable {
    private let descriptor: Int32

    init(_ path: String) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(result == 0)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        self.descriptor = descriptor
    }

    func write(_ data: Data) {
        Thread.detachNewThread { [descriptor] in
            data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if count <= 0 { return }
                    offset += count
                }
            }
        }
    }

    /// Without waiting.
    func hasClosed() -> Bool {
        var byte: UInt8 = 0
        return recv(descriptor, &byte, 1, MSG_DONTWAIT | MSG_PEEK) == 0
    }

    /// Reads what there is until the end, for at most 5 s.
    func isClosed() async -> Bool {
        await Task.detached { [descriptor] in
            var limit = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = read(descriptor, &buffer, buffer.count)
                if count == 0 { return true }
                if count < 0 { return errno == ECONNRESET }
            }
        }.value
    }

    func close() { Darwin.close(descriptor) }
}

/// The brain, which the test ends.
@MainActor
final class PlayedBrain: Brain {
    let place = "Test"
    var isForOutside = false
    var isTask = false {
        didSet { if isTask { isTaskRun = true } }
    }
    private(set) var isTaskRun = false
    var latestSession: String?
    private(set) var ids: [String] = []
    private(set) var requests: [String] = []
    private(set) var continuing: [String?] = []
    private(set) var outside: [Bool] = []
    private(set) var stops = 0
    private var running: CheckedContinuation<Answer, any Error>?

    func run(
        _ request: String, id: String, continuing session: String?, skills _: [Skill], onTool _: @escaping @MainActor (String) -> Void
    ) async throws -> Answer {
        ids.append(id)
        requests.append(request)
        continuing.append(session)
        outside.append(isForOutside)
        latestSession = session
        return try await withCheckedThrowingContinuation { running = $0 }
    }

    func finish(_ text: String, session: String? = nil, isError: Bool = false) {
        latestSession = session
        running?.resume(returning: Answer(text: text, session: session, isError: isError))
        running = nil
    }

    func stop() {
        stops += 1
        running?.resume(throwing: CancellationError())
        running = nil
    }
}

/// Touch ID, pretended.
@MainActor
final class Touch: Authenticator {
    var answer = true
    /// The question stays up until `release`, also once nobody wants its answer.
    var holds = false
    private var held: CheckedContinuation<Void, Never>?
    func release() {
        held?.resume()
        held = nil
    }
    private(set) var asked = 0
    private(set) var reasons: [String] = []

    func authenticate(_: LAContext, reason: String) async -> Bool {
        asked += 1
        reasons.append(reason)
        if holds { await withCheckedContinuation { held = $0 } }
        return answer
    }
}

/// A script in Claude Code's place, and its folders, all made up.
@MainActor
private final class PretendClaude {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var more = 0.0
        var now: Date { lock.withLock { Date.now + more } }
        func pass(_ seconds: Double) { lock.withLock { more += seconds } }
    }

    let clock = Clock()
    private let root = FileManager.default.temporaryDirectory.appending(path: "skymac-pretend-\(UUID().uuidString.prefix(8))")
    private var claude: URL { root.appending(path: ".claude") }
    private var work: URL { root.appending(path: "claude") }
    private var project: URL { claude.appending(path: "projects/\(SessionFiles.project(work))") }
    private var program: URL { root.appending(path: "program") }
    private var log: URL { root.appending(path: "log") }

    init() throws {
        for folder in [work, project, claude.appending(path: "file-history"), claude.appending(path: "session-env")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let script = """
            #!/bin/sh
            cat > /dev/null
            printf '%s\\n' "$@" >> '\(log.path)'
            echo RUN >> '\(log.path)'
            id=
            while [ $# -gt 0 ]; do [ "$1" = --resume ] && id=$2; shift; done
            if [ -z "$id" ]; then id=$(uuidgen | tr A-F a-f); elif [ ! -f '\(project.path)'/$id.jsonl ]; then echo 'No conversation found' >&2; exit 1; fi
            echo line >> '\(project.path)'/$id.jsonl
            echo '{"type":"result","result":"Done","session_id":"'$id'","is_error":false}'

            """
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
    }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    var arguments: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
    var runs: Int { arguments.components(separatedBy: "RUN\n").count - 1 }
    func write(_ id: String) throws { try Data("line\n".utf8).write(to: project.appending(path: "\(id).jsonl")) }
    func has(_ id: String) -> Bool { FileManager.default.fileExists(atPath: project.appending(path: "\(id).jsonl").path) }
    func brain() -> any Brain { ClaudeCode(folder: work, helper: URL(filePath: "/usr/bin/false"), socket: "none", program: program.path) }

    func files(seal: any SessionSeal) -> SessionFiles {
        SessionFiles(claude: claude, work: work, store: root.appending(path: "sessions"), seal: seal, now: { [clock] in clock.now })
    }
}
