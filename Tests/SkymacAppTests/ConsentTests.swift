import Foundation
import SkymacCore
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// The `consent` tool, what a grant is bound to and what ends it, through the agent and the real command. The card,
/// Touch ID and the apps are pretended, the folders are temporary, and no app is started or used.
@MainActor
@Suite(.serialized) final class AgentConsentTests {
    private let desk = Desk()
    private var agent: Agent { desk.agent }
    private var brain: PlayedBrain { desk.brain }
    private var cards: [Consent.Request] = []

    init() throws {
        try desk.open()
        agent.hands.installed = { name in Consent.App(name: name, bundleID: "com.apple.\(name.lowercased())", path: "/Applications/\(name).app", signer: "apple") }
        agent.hands.prove = { _ in true }
        agent.hands.consenter = { [weak self] request in
            self?.cards.append(request)
            return Set(request.items.indices)
        }
    }

    private static func shortcuts() -> sending [String: Any] { ["why": "to make a test shortcut", "items": [["kind": "use", "app": "Shortcuts"]]] }
    private static func mail() -> sending [String: Any] { ["why": "to tidy up", "items": [["kind": "press", "app": "Mail", "text": "Delete", "times": 2]]] }

    private func person(_ words: String) async throws -> String {
        let count = brain.requests.count
        agent.ask(words, speaking: false, typed: true)
        try await until { self.brain.requests.count > count }
        return try #require(brain.ids.last)
    }

    private func finish(_ session: String) async throws {
        brain.finish("Done", session: session)
        try await until { self.agent.current == nil }
    }

    @Test func theCommandsMcpAsksAndTheGrantEndsWithItsConnection() async throws {
        agent.outsideIdle = 0.2
        let (client, other) = (try desk.client(), try desk.client())
        #expect(try await client.tools().contains("consent"))
        #expect(try await client.call("consent", Self.shortcuts()).contains("Work in Shortcuts"))
        #expect(cards.count == 1 && cards[0].isOutside && cards[0].why == "to make a test shortcut")
        let grant = try #require(agent.hands.openGrants.first)
        #expect(grant.isOutside && agent.refusesWaysIn)
        // It stays when look and act of the connection end by themselves, and is not asked again.
        try await until { self.agent.current == nil }
        #expect(try await client.call("consent", Self.shortcuts()).contains("open already"))
        try await until { self.agent.current == nil }
        // Another connection has its own.
        _ = try await other.call("consent", Self.mail())
        #expect(Set(agent.hands.openGrants.map(\.session)).count == 2)
        client.kill()
        try await until { !self.agent.hands.openGrants.contains { $0.id == grant.id } }
        #expect(agent.hands.openGrants.count == 1 && agent.refusesWaysIn)
        #expect(agent.setLetsOutside(false))
        #expect(agent.hands.openGrants.isEmpty)
    }

    @Test func anAskGetsItThroughItsOwnClaude() async throws {
        let command = try desk.command(["ask", "make a test shortcut"])
        try await until { !self.brain.requests.isEmpty }
        let id = try #require(brain.ids.last)
        #expect(!agent.tools.hidden(for: id).contains("consent"))
        #expect(await agent.tools.call("consent", Self.shortcuts(), for: id).text.contains("Work in Shortcuts"))
        #expect(cards.first?.isOutside == true && agent.hands.openGrants.first?.isOutside == true)
        brain.finish("Done", session: UUID().uuidString)
        _ = await command.result()
        // The command is gone, and its connection with it.
        try await until { self.agent.hands.openGrants.isEmpty }
    }

    @Test func thePersonsConversationKeepsItAndANewOneDoesNot() async throws {
        let session = UUID().uuidString
        var id = try await person("one")
        #expect(await agent.tools.call("consent", Self.mail(), for: id).isError == false)
        try await finish(session)
        let grant = try #require(agent.hands.openGrants.first)
        #expect(!grant.isOutside && !agent.refusesWaysIn)
        id = try await person("two")
        #expect(agent.hands.openGrants.map(\.id) == [grant.id] && agent.hands.session == grant.session)
        try await finish(session)
        // Another conversation is put in its place, also by going on with an older one.
        #expect(agent.resume(UUID()))
        #expect(agent.hands.openGrants.isEmpty)
    }

    @Test func stopQuitAndTheSwitchEndIt() async throws {
        for end in ["stop", "stop with nothing at work", "switch", "quit"] {
            // The word "stop" alone would be a rule.
            let id = try await person("try \(end)")
            _ = await agent.tools.call("consent", ["why": "w", "items": [["kind": "press", "app": "Mail", "text": end]]], for: id)
            #expect(agent.hands.openGrants.count == 1, "\(end)")
            if end != "stop" { try await finish(UUID().uuidString) }
            switch end {
            case "switch": agent.setMayAskForMore(false)
            case "quit": agent.close()
            default: agent.stop()
            }
            #expect(agent.hands.openGrants.isEmpty, "\(end)")
            if end == "switch" {
                let next = try await person("off")
                #expect(agent.tools.hidden(for: next).contains("consent"))
                #expect(await agent.tools.call("consent", Self.mail(), for: next).text.contains("not offered"))
                agent.setMayAskForMore(true)
                #expect(!agent.tools.hidden(for: next).contains("consent"))
                try await finish(UUID().uuidString)
            }
        }
    }

    @Test func aRuleUsesNothingThatWasAllowed() async throws {
        let id = try await person("one")
        _ = await agent.tools.call("consent", Self.mail(), for: id)
        try await finish(UUID().uuidString)
        #expect(agent.hands.begin() != id && agent.hands.session == nil)
    }

    @Test func shortcutsAndLinksAreRefusedWhileOutsideHoldsSomethingStrong() async throws {
        let client = try desk.client()
        _ = try await client.call("consent", Self.shortcuts())
        try #require(agent.refusesWaysIn)
        WaysIn.agent = agent
        defer { WaysIn.agent = nil }
        #expect(throws: AccessOpen.self) { try WaysIn.check() }
        // It throws before anything of the app is touched.
        let ask = AskClaude()
        ask.text = "do it"
        await #expect(throws: AccessOpen.self) { _ = try await ask.perform() }
        #expect(brain.requests.isEmpty)
        agent.hands.endConsent()
        // A shortcut that was started can still be running.
        #expect(throws: AccessOpen.self) { try WaysIn.check() }
        agent.hands.now = { .now + Consent.lasts }
        #expect(!agent.refusesWaysIn)
        #expect(throws: Never.self) { try WaysIn.check() }
    }

    @Test func theJournalAndTheIslandSayWhatHappened() async throws {
        var shown: [Island.Access?] = []
        agent.onIsland = { if case .access(let access) = $0 { shown.append(access) } }
        agent.hands.consenter = { _ in [0] }
        let id = try await person("one")
        _ = await agent.tools.call("consent", ["why": "w", "items": [["kind": "press", "app": "Mail", "text": "Delete"], ["kind": "press", "app": "Terminal", "text": "OK"]]], for: id)
        #expect(shown.last??.apps == ["Mail"])
        try await finish(UUID().uuidString)
        // What comes after the request is written to it too: the last use, and nothing is left.
        let item = try #require(agent.hands.openGrants.first?.items.first)
        agent.hands.use(item.id, app: "Mail")
        #expect(shown.last! == nil && agent.hands.openGrants.isEmpty)
        var entry = try #require(desk.journal.entries.first)
        #expect(entry.access?.map(\.what) == [.asked, .asked, .allowed, .refused, .used, .ended])
        #expect(entry.access?.map(\.app) == ["Mail", "Terminal", "Mail", "Terminal", "Mail", "Mail"] && entry.access?.last?.ending == "used up")
        // What was only asked about was not worked in.
        #expect(entry.apps.isEmpty && ActivityWords.access(entry.access![5]) == "Ended · Mail · a press · since it was used up")
        // In the clear there is no name of a control.
        desk.journal.flush()
        let stored = try String(contentsOf: desk.file, encoding: .utf8)
        #expect(!stored.contains("Delete") && stored.contains("\"used up\""))
        // By name only sealed.
        #expect(await desk.journal.details.unlock())
        #expect(desk.journal.details.details(of: entry)?.access?.contains { $0.hasPrefix("Asked: ") && $0.contains("Delete") } == true)

        // End, after its request.
        let next = try await person("two")
        _ = await agent.tools.call("consent", ["why": "w", "items": [["kind": "press", "app": "Mail", "text": "Send"]]], for: next)
        try await finish(UUID().uuidString)
        agent.hands.endConsent()
        entry = try #require(desk.journal.entries.first)
        #expect(entry.access?.last?.what == .ended && entry.access?.last?.ending == "button")
        #expect(shown.last! == nil)
    }

    @Test func usedIsSaidOnceAndAnEndBetweenTwoStretchesStays() async throws {
        agent.outsideIdle = 0.2
        let client = try desk.client()
        _ = try await client.call("consent", Self.mail())
        let item = try #require(agent.hands.openGrants.first?.items.first)
        agent.hands.use(item.id, app: "Mail")
        try await until { self.agent.current == nil }
        // The last time, after the stretch, and with it the grant is over.
        agent.hands.use(item.id, app: "Mail")
        #expect(desk.journal.entries.first?.access?.map(\.what) == [.asked, .allowed, .used, .ended])
        // The same connection goes on, and what was written since stays.
        _ = try await client.call("consent", ["why": "w"])
        _ = try await client.call("consent", Self.shortcuts())
        try await until { self.agent.current == nil }
        #expect(desk.journal.entries.count == 1)
        #expect(desk.journal.entries.first?.access?.map(\.what) == [.asked, .allowed, .used, .ended, .asked, .allowed])
    }

    @Test func resetAllDoesNotTurnItBackOn() {
        // Reset All removes the stored settings first.
        agent.setMayAskForMore(false)
        desk.defaults.removeObject(forKey: Agent.asksKey)
        agent.settingsWereReset()
        #expect(!agent.mayAskForMore && desk.defaults.object(forKey: Agent.asksKey) as? Bool == false)
        agent.setMayAskForMore(true)
        desk.defaults.removeObject(forKey: Agent.asksKey)
        agent.settingsWereReset()
        #expect(agent.mayAskForMore && !agent.hands.mayAskConsent(true))
        #expect(agent.hands.mayAskConsent(false))
    }

    @Test func nobodyAnswersWithoutACard() async throws {
        let other = Desk()
        try other.open()
        other.agent.hands.installed = agent.hands.installed
        let client = try other.client()
        #expect(try await client.call("consent", Self.shortcuts()).contains("did not allow it"))
        #expect(other.agent.hands.openGrants.isEmpty && other.cards.isEmpty)
        #expect(try await client.call("consent", ["why": "w"]).contains("needs why and items"))
        #expect(try await client.call("consent", ["why": "w", "items": [["kind": "everything"]]]).contains("Each item needs a kind"))
    }
}
