import AppKit
import LocalAuthentication
import SkymacCore
import SwiftUI
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// The card with its boxes, and Touch ID after it. No card is put on the screen, and the context asks nobody.
@MainActor
@Suite(.serialized) struct ConsentCardTests {
    static func request(_ count: Int = 3, outside: Bool = false, until: Date = .now + 1800) -> Consent.Request {
        func app(_ name: String, _ path: String) -> Consent.App { Consent.App(name: name, bundleID: "com.apple.\(name.lowercased())", path: path, signer: "apple") }
        let shortcuts = app("Shortcuts", "/System/Applications/Shortcuts.app"), mail = app("Mail", "/System/Applications/Mail.app")
        let terminal = app("Terminal", "/System/Applications/Utilities/Terminal.app")
        let items = [
            Consent.Item(kind: .use, app: shortcuts, may: [.run, .delete]), Consent.Item(kind: .press, app: mail, text: "Delete", times: 5),
            Consent.Item(kind: .type, app: terminal, text: "git status\n", dialog: "Run it?"), Consent.Item(kind: .open, app: nil, text: "file:///Users/me/notes.txt"),
            Consent.Item(kind: .keys, app: mail, text: "cmd+shift+d", times: 2), Consent.Item(kind: .press, app: mail, text: "Send"),
            Consent.Item(kind: .press, app: shortcuts, text: "Run", times: 3), Consent.Item(kind: .press, app: mail, text: "Empty Trash"),
        ]
        return Consent.Request(why: "to make a test shortcut and tidy up the mail that came with it", isOutside: outside, items: Array(items.prefix(count)), until: until)
    }

    /// Waits for the card's answer while `then` does to it what a person or a program would.
    private func answer(_ card: ConsentCard, within seconds: Double = 5, _ then: () -> Void) async -> Set<Int> {
        let waiting = Task { await card.answered(within: seconds) }
        await Task.yield()
        then()
        return await waiting.value
    }

    private func views(in view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + views(in: $0) } }

    @Test func everyBoxStartsTickedAndOneClickAllowsThemAll() async {
        let card = ConsentCard(Self.request())
        card.now = { .now + 1 }
        #expect(card.ticked == [0, 1, 2] && ConsentView.allow(3, of: 3) == "Allow")
        #expect(await answer(card) { card.allow() } == [0, 1, 2])
    }

    @Test func aBoxCanBeUntickedAndAllowSaysHowManyAreLeft() async {
        let card = ConsentCard(Self.request())
        card.now = { .now + 1 }
        #expect(card.panel.sharingType == .none && !card.panel.canBecomeKey && !card.panel.isVisible)
        let yes = await answer(card) {
            // With nothing ticked Allow does nothing.
            for index in 0..<3 { card.toggle(index) }
            #expect(card.ticked.isEmpty)
            card.allow()
            card.toggle(0)
            card.toggle(2)
            card.toggle(2)
            card.toggle(1)
            card.toggle(7)
            #expect(ConsentView.allow(card.ticked.count, of: 3) == "Allow 2 of 3")
            card.allow()
        }
        #expect(yes == [0, 1])
    }

    @Test func aListLongerThanTheCardIsAllowedOnlyOnceItsEndWasSeen() async throws {
        #expect(ConsentCard(Self.request()).sawAll)
        let items = (0..<8).map { Consent.Item(kind: .type, app: nil, text: String(repeating: "a long line of text ", count: 12) + "\($0)") }
        let card = ConsentCard(Consent.Request(why: "w", isOutside: false, items: items, until: .now + 1800))
        card.now = { .now + 1 }
        #expect(!card.sawAll && !card.panel.isVisible)
        // Laying it out is not seeing it. Scrolling to the end is.
        let content = try #require(card.panel.contentView)
        card.panel.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!card.sawAll)
        let scroll = try #require(views(in: content).compactMap { $0 as? NSScrollView }.first), all = try #require(scroll.documentView)
        all.scroll(NSPoint(x: 0, y: all.isFlipped ? all.bounds.height : 0))
        try await until { card.sawAll }
        let yes = await answer(card) {
            card.toggle(7)
            card.allow()
        }
        #expect(yes == Set(0..<7))
        // A card that nobody scrolled gives nothing.
        let unseen = ConsentCard(card.request)
        unseen.now = card.now
        #expect(await answer(unseen, within: 0.2) { unseen.allow() }.isEmpty)
    }

    @Test func aClickMeantForWhatWasThereBeforeCountsForNothing() async {
        let card = ConsentCard(Self.request())
        let yes = await answer(card, within: 0.2) {
            card.toggle(0)
            #expect(card.ticked == [0, 1, 2])
            card.allow()
        }
        #expect(yes.isEmpty)
    }

    @Test func noAndNoAnswerAndStopAreNo() async {
        for end in ["no", "time", "stop"] {
            let card = ConsentCard(Self.request())
            card.now = { .now + 1 }
            let yes = await answer(card, within: end == "time" ? 0.05 : 5) {
                card.toggle(0)
                if end == "no" { card.deny() }
                // Stop, a lock and the end of a request come this way.
                if end == "stop" { ApprovalCard.dismiss() }
            }
            #expect(yes.isEmpty && ConsentCard.open == nil, "\(end)")
        }
    }

    @Test func boxesAndAllowTakeNoClickOfAProgramNorAKeyNorAccessibility() async throws {
        let card = ConsentCard(Self.request())
        card.now = { .now + 1 }
        let content = try #require(card.panel.contentView)
        card.panel.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let boxes = views(in: content).compactMap { $0 as? RealBoxView }, buttons = views(in: content).compactMap { $0 as? RealButtonView }
        try #require(boxes.count == 3 && buttons.count == 2)
        let yes = await answer(card, within: 0.3) {
            for view in boxes as [NSView] + buttons {
                #expect(view.accessibilityPerformPress() == false && !view.acceptsFirstResponder)
                view.setAccessibilityValue(true)
                for source in [nil, CGEventSource(stateID: .hidSystemState), CGEventSource(stateID: .combinedSessionState), CGEventSource(stateID: .privateState)] {
                    let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: middle, mouseButton: .left).flatMap(NSEvent.init) else { continue }
                        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
                        card.panel.sendEvent(event)
                    }
                }
                for key in [36, 49] as [UInt16] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true).flatMap(NSEvent.init) else { continue }
                    view.keyDown(with: event)
                    _ = view.performKeyEquivalent(with: event)
                }
            }
        }
        #expect(yes.isEmpty && card.ticked == [0, 1, 2])
        #expect(boxes.allSatisfy { $0.isTicked && $0.accessibilityValue() as? NSNumber == 1 && $0.accessibilityRole() == .checkBox })
        #expect(boxes.first?.accessibilityLabel() == card.request.items.first?.words)
    }

    @Test func itsWordsAreSkymacs() {
        let request = Self.request(1, outside: true)
        #expect(ConsentView.title(request) == "Let Claude Code do this task?" && ConsentView.title(Self.request(1)) == "Let Claude do this task?")
        #expect(ConsentView.about(request).contains("from outside skymac") && ConsentView.about(request).contains("Touch ID"))
        #expect(ConsentView.about(request).contains("Until "))
        let covers = ConsentView.covers(request) ?? ""
        #expect(covers.contains("spends money") && covers.contains("sign-in details") && covers.contains("cannot identify"))
        let exact = Consent.Request(why: "w", isOutside: false, items: [Consent.Item(kind: .press, app: nil, text: "a")], until: .now)
        #expect(ConsentView.covers(exact) == nil)
        // A line break of the brain's cannot draw a second row.
        let item = Consent.Item(kind: .press, app: nil, text: "a\nb", dialog: "c\nd\u{2028}e")
        let isOneLine = !item.words.contains { $0.isNewline }
        #expect(isOneLine)
    }

    /// Answers as it is told, or never.
    private final class Pretended: LAContext, @unchecked Sendable {
        var yes: Bool?
        private(set) var asked: [String] = []
        private(set) var isInvalid = false

        override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, (any Error)?) -> Void) {
            #expect(policy == .deviceOwnerAuthentication)
            asked.append(localizedReason)
            if let yes { reply(yes, nil) }
        }

        override func invalidate() { isInvalid = true }
    }

    @Test func touchIDSaysYesOrNoAndNoAnswerIsNo() async throws {
        for yes in [true, false, nil] as [Bool?] {
            let context = Pretended()
            context.yes = yes
            #expect(await ConsentProof.ask(Self.request(), with: context, seconds: yes == nil ? 0.05 : 5) == (yes == true))
            #expect(context.isInvalid && context.asked.count == 1 && !ConsentProof.isAsking)
        }
        // Stop takes it away, and while it is up no other card opens.
        let context = Pretended()
        let waiting = Task { await ConsentProof.ask(Self.request(), with: context) }
        try await until { !context.asked.isEmpty }
        #expect(ConsentProof.isAsking)
        #expect(await ConsentCard.ask(Self.request()).isEmpty)
        #expect(await ConsentProof.ask(Self.request(), with: Pretended()) == false)
        ApprovalCard.dismiss()
        #expect(await waiting.value == false && context.isInvalid)
    }

    /// Only with SKYMAC_WINDOW_PICTURES. No window is shown.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil)) func drawsTheConsentCard() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let noon = Date(timeIntervalSince1970: 1_798_369_200)
        for count in [1, 3, 8, 9] {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                // 9 stands for a list that is longer than the card.
                let long = (0..<8).map { Consent.Item(kind: .type, app: nil, text: String(repeating: "a long line of text ", count: 12) + "\($0)") }
                let request = count == 9 ? Consent.Request(why: "w", isOutside: false, items: long, until: noon) : Self.request(count, outside: count == 8, until: noon)
                let card = ConsentCard(request)
                card.now = { .now + 1 }
                // One is left out, to show the other label.
                if count == 3 { card.toggle(1) }
                let host = try #require(card.panel.contentView)
                card.panel.appearance = NSAppearance(named: appearance)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: .now + 0.3)
                card.panel.setContentSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "consent-card-\(count)-\(look).png"))
                #expect(!card.panel.isVisible)
            }
        }
    }
}
