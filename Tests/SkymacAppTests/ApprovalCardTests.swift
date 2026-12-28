import AppKit
import SkymacControl
import SwiftUI
import Testing

@testable import SkymacApp

@MainActor
@Suite struct ApprovalCardTests {
    private func click(_ type: CGEventType, source: CGEventSource?) -> NSEvent? {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left).flatMap(NSEvent.init)
    }

    @Test func aProgramCannotSayYes() throws {
        var answers = 0
        let button = RealButtonView("Allow", true) { answers += 1 }
        button.frame = NSRect(x: 0, y: 0, width: 100, height: 34)
        #expect(button.accessibilityPerformPress() == false)
        for source in [nil, CGEventSource(stateID: .hidSystemState), CGEventSource(stateID: .combinedSessionState), CGEventSource(stateID: .privateState)] {
            let (down, up) = (try #require(click(.leftMouseDown, source: source)), try #require(click(.leftMouseUp, source: source)))
            #expect(!RealClick.made(down))
            button.mouseDown(with: down)
            button.mouseUp(with: up)
        }
        #expect(answers == 0)
    }

    @Test func aKeyIsNotAClick() { #expect(!RealClick.made(nil)) }

    private static func forTask() -> Question {
        var question = Question(app: "Shortcuts", what: "press “Run”", why: "it may run a shortcut or a script")
        question.who = "Claude Code"
        question.offer = "Also other steps in Shortcuts that may run a shortcut or a script, and ones skymac cannot identify, such as unknown shortcuts and Are you sure buttons, until 7:20 PM"
        return question
    }

    private func views(in view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + views(in: $0) } }

    @Test func allowForThisTaskTakesNoClickOfAProgramAndSaysWhatItCovers() async throws {
        var answers: [Hands.Answer] = []
        let host = NSHostingView(rootView: CardView(question: Self.forTask()) { answers.append($0) }.fixedSize())
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let buttons = views(in: host).compactMap { $0 as? RealButtonView }
        try #require(buttons.map(\.title) == ["Don’t Allow", "Allow for This Task", "Allow"])
        #expect(buttons[1].accessibilityHelp() == Self.forTask().offer && buttons[1].toolTip == Self.forTask().offer)
        for button in buttons {
            #expect(button.accessibilityPerformPress() == false)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(click(type, source: CGEventSource(stateID: .hidSystemState)))
                if type == .leftMouseDown { button.mouseDown(with: event) } else { button.mouseUp(with: event) }
            }
        }
        #expect(answers.isEmpty)
    }

    /// Only with SKYMAC_WINDOW_PICTURES. No window is shown.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil)) func drawsTheCardForATask() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let card = ApprovalCard(Self.forTask())
            let host = try #require(card.panel.contentView)
            card.panel.appearance = NSAppearance(named: appearance)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now + 0.3)
            card.panel.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "approval-card-task-\(look).png"))
            #expect(!card.panel.isVisible)
        }
    }
}
