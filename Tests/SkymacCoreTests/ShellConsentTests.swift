import Foundation
import Testing

@testable import SkymacCore

@Suite struct ShellConsentTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func theItemForCommands() throws {
        let item = Consent.Item(kind: .shell, app: nil)
        #expect(item.title == "Run commands in an empty folder of its own, without the internet" && item.also == "They can’t reach your files, your apps or the network.")
        #expect(!item.isStrong && item.may.isEmpty)
        var consent = Consent()
        let request = Consent.Request(why: "w", isOutside: false, items: [item], until: now + 60)
        #expect(consent.answered(request, ticked: [0], session: "a", now: now) != nil)
        // It is not counted down.
        consent.used(item.id)
        consent.used(item.id)
        #expect(consent.items(session: "a", isOutside: false, now: now).count == 1)
        #expect(consent.items(session: "a", isOutside: true, now: now).isEmpty)
        #expect(throws: Consent.Refused.self) { try consent.toAsk([Consent.Item(kind: .shell, app: nil)], session: "a", isOutside: false, now: now).get() }
    }

    @Test func commandsCanEndAndLeaveTheRestOfTheCard() throws {
        var consent = Consent()
        let items = [Consent.Item(kind: .shell, app: nil), Consent.Item(kind: .open, app: nil, text: "https://example.com")]
        let answered = consent.answered(Consent.Request(why: "w", isOutside: false, items: items, until: now + 60), ticked: [0, 1], session: "a", now: now)
        let grant = try #require(answered)
        let dropped = consent.drop(.shell, of: grant.id)
        let gone = try #require(dropped)
        #expect(gone.id == grant.id && gone.items.map(\.kind) == [.shell])
        #expect(consent.items(session: "a", isOutside: false, now: now).map(\.kind) == [.open])
        let again = consent.drop(.shell, of: grant.id)
        #expect(again == nil)
    }

    @Test func aNoIsRemembered() {
        var consent = Consent()
        consent.answered(Consent.Request(why: "w", isOutside: false, items: [Consent.Item(kind: .shell, app: nil)], until: now + 60), ticked: [], session: "a", now: now)
        #expect(throws: Consent.Refused.self) { try consent.toAsk([Consent.Item(kind: .shell, app: nil)], session: "a", isOutside: false, now: now).get() }
    }
}
