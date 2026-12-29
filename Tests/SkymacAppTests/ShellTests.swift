import Foundation
import SkymacCore
import SkymacMCP
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// Commands through the agent: who is told about the tool, what the card, the island and Activity show. The brain, the
/// card, the runner and the fence are pretended.
@MainActor
@Suite(.serialized) final class AgentShellTests {
    private let desk = Desk()
    private var agent: Agent { desk.agent }
    private var brain: PlayedBrain { desk.brain }

    init() throws {
        try desk.open()
        agent.hands.consenter = { request in Set(request.items.indices) }
        agent.hands.developer = { "/nowhere" }
        agent.hands.checkFence = { _, _ in true }
        agent.hands.runFenced = { _, _ in
            var outcome = Fence.Outcome(ending: .done, code: 2, seconds: 0.4)
            outcome.out.add(Array(("made-up-output " + String(repeating: "o", count: 3000)).utf8))
            return outcome
        }
    }

    private func person() async throws -> String {
        agent.ask("add these up", speaking: false, typed: true)
        try await until { !self.brain.ids.isEmpty && self.agent.hands.request == self.brain.ids.last }
        return try #require(agent.hands.request)
    }

    private static func consent() -> sending [String: Any] { ["why": "to add up", "items": [["kind": "shell"]]] }

    private func list(_ request: String?) async throws -> (tools: [String], kinds: [String], about: String) {
        let server = MCPServer(host: agent.tools)
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let reply = try #require(await server.handle(line, for: request))
        let object = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let tools = try #require((object["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let consent = tools.first { $0["name"] as? String == "consent" } ?? [:]
        let items = (((consent["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["items"] as? [String: Any])?["items"] as? [String: Any]
        let kind = (items?["properties"] as? [String: Any])?["kind"] as? [String: Any]
        return (tools.compactMap { $0["name"] as? String }, kind?["enum"] as? [String] ?? [], consent["description"] as? String ?? "")
    }


    @Test func onlyThePersonsOwnRequestIsToldOfIt() async throws {
        let id = try await person()
        let own = try await list(id)
        #expect(own.tools.contains("shell") && own.kinds.contains("shell") && own.about.contains("run commands"))
        for other in [nil, "another"] {
            let listed = try await list(other)
            #expect(!listed.tools.contains("shell") && !listed.kinds.contains("shell") && !listed.about.contains("shell"))
        }
        // From outside: not listed, and neither the wish nor the call is taken.
        brain.finish("Done")
        try await until { self.agent.current == nil }
        let client = try desk.client()
        #expect(try await !client.tools().contains("shell"))
        #expect(try await client.call("consent", Self.consent()).contains("not offered here"))
        #expect(try await client.call("shell", ["command": "ls"]).contains("no tool of that name"))
        #expect(!ClaudeCode.outsideSystem.contains("shell") && !ClaudeCode.taskSystem.contains("shell") && ClaudeCode.system.contains("kind shell"))
        // With asking switched off it is not listed either.
        agent.setMayAskForMore(false)
        #expect(try await !list(try await person()).tools.contains("shell"))
    }

    @Test func activityHasTheCountsAndSealsTheRest() async throws {
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        let id = try await person()
        #expect(await agent.tools.call("consent", Self.consent(), for: id).isError == false)
        let reply = await agent.tools.call("shell", ["command": "echo made-up-command"], for: id)
        #expect(!reply.isError && reply.text.contains("Exit code 2.") && reply.text.contains("made-up-output"))
        #expect(await agent.tools.call("shell", ["command": "ls", "seconds": "3"], for: id).isError)
        brain.finish("Done")
        try await until { self.agent.current == nil }
        let entry = try #require(desk.journal.entries.first)
        #expect(entry.commands == [Journal.Entry.Command(code: 2, ending: "done", seconds: 0.4)])
        #expect(ActivityWords.commands(entry.commands ?? []) == ["1 command ran", "Exit 2 · 0.4 s"])
        desk.journal.flush()
        agent.hands.log.flush()
        let written = try String(contentsOf: desk.file, encoding: .utf8)
        #expect(!written.contains("made-up"))
        let log = try String(contentsOf: desk.folder.appending(path: "actions.log"), encoding: .utf8)
        #expect(!log.contains("made-up"))
        #expect(events.contains { if case .access(let access?) = $0 { access.commands == 1 } else { false } })
    }

    @Test func theEntryKeepsTheFoldersIdAndNothingOfThePath() async throws {
        let id = try await person()
        #expect(await agent.tools.call("consent", Self.consent(), for: id).isError == false)
        _ = await agent.tools.call("shell", ["command": "ls"], for: id)
        let grant = try #require(agent.hands.commandGrant).uuidString
        let talk = UUID().uuidString
        brain.finish("Done", session: talk)
        try await until { self.agent.current == nil }
        // The next request of the conversation runs under the same yes.
        let second = try await person()
        #expect(await agent.tools.call("shell", ["command": "ls"], for: second).isError == false)
        brain.finish("Done", session: talk)
        try await until { self.agent.current == nil }
        #expect(desk.journal.entries.map(\.commandFolders) == [[grant], [grant]])
        desk.journal.flush()
        let written = try String(contentsOf: desk.file, encoding: .utf8)
        #expect(written.contains("\"commandFolders\":[\"\(grant)\"]") && !written.contains("Shell"))
        let read = Journal(file: desk.file, details: DetailLock(folder: nil, authenticator: desk.touch, defaults: desk.defaults), defaults: desk.defaults)
        await read.load()
        #expect(read.entries.map(\.commandFolders) == [[grant], [grant]])
        // One from before this was kept still reads.
        let old = written.replacingOccurrences(of: "\"commandFolders\":[\"\(grant)\"],", with: "").replacingOccurrences(of: ",\"commandFolders\":[\"\(grant)\"]", with: "")
        #expect(!old.contains("commandFolders"))
        try Data(old.utf8).write(to: desk.file)
        let before = Journal(file: desk.file, details: DetailLock(folder: nil, authenticator: desk.touch, defaults: desk.defaults), defaults: desk.defaults)
        await before.load()
        #expect(before.entries.count == 2 && before.entries.allSatisfy { $0.commandFolders == nil })
    }

    @Test func anEntryKeepsTheFolderOfEveryYes() async throws {
        let id = try await person()
        var grants: [String] = []
        for _ in 0..<2 {
            #expect(await agent.tools.call("consent", Self.consent(), for: id).isError == false)
            // Twice under one yes, which is one folder.
            for _ in 0..<2 { #expect(await agent.tools.call("shell", ["command": "ls"], for: id).isError == false) }
            grants.append(try #require(agent.hands.commandGrant).uuidString)
            agent.hands.endConsent()
        }
        brain.finish("Done", session: UUID().uuidString)
        try await until { self.agent.current == nil }
        #expect(grants[0] != grants[1] && desk.journal.entries.map(\.commandFolders) == [grants])
    }

    @Test func activitySaysUntilWhenTheFilesAreKept() {
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        let day = noon.formatted(.dateTime.day().month(.wide))
        #expect(ActivityWords.files(.kept(until: noon, canOpen: true), now: noon) == "Files are kept until \(day).")
        #expect(ActivityWords.files(.kept(until: noon, canOpen: true), now: noon.addingTimeInterval(1)) == "The files are deleted soon.")
        let waits = " Show Files waits until commands there are done and their files are marked."
        #expect(ActivityWords.files(.kept(until: noon, canOpen: false), now: noon) == "Files are kept until \(day)." + waits)
        #expect(ActivityWords.files(.gone, now: noon) == "The files were deleted.")
    }

    @Test func theSealedDetailsAreCut() {
        let journal = Journal(file: nil, details: DetailLock(folder: nil, authenticator: desk.touch, defaults: desk.defaults), defaults: desk.defaults)
        let notes = RequestNotes(journal)
        let id = UUID().uuidString
        notes.began("words", id: id, origin: .typed, rule: nil, model: nil)
        notes.command(id, String(repeating: "c", count: 5000), nil)
        notes.command(id, "", Hands.CommandRun(code: 0, ending: "done", seconds: 1, out: String(repeating: "o", count: 5000), error: "e"))
        let kept = notes.end(.stopped)
        #expect(kept?.details.commands?.count == 1 && (kept?.details.commands?[0].count ?? 0) < 4100)
        #expect(kept?.details.commands?[0].hasSuffix("Errors:\ne") == true)
        // One that ends after its request has.
        notes.command(id, "", Hands.CommandRun(code: nil, ending: "access", seconds: 2, out: "", error: ""))
        #expect(journal.entries.first?.commands?.map(\.ending) == ["done", "access"])
    }

    @Test func theIslandSaysItAndShowsFilesOnlyForARealPress() {
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = Consent.Item(kind: .shell, app: nil)
        var consent = Consent()
        consent.answered(Consent.Request(why: "w", isOutside: false, items: [grant], until: noon + 24 * 60), ticked: [0], session: "a", now: noon)
        var island = Island()
        _ = island.take(.began(id: "one", text: "add", place: "Claude"), at: noon)
        _ = island.take(.access(Island.Access(consent.open(now: noon), commands: 0)), at: noon)
        #expect(island.accessLine == "Extra access: commands, 24 min")
        _ = island.take(.tool(id: "one", Island.Tool("shell", ["command": "secret words"])), at: noon)
        #expect(island.commandLine == "Running a command" && island.line == "Running a command.")
        _ = island.take(.access(Island.Access(consent.open(now: noon), commands: 3)), at: noon)
        #expect(island.accessLine == "Extra access: 3 commands, 24 min" && island.accessBrief == "Extra access: 3 commands, 24 min")
        #expect(island.take(.showFiles, at: noon + 1) == [.showFiles])
        let state = NowState(island, now: noon)
        #expect(state.hasFiles && state.access == island.accessLine)
    }
}
