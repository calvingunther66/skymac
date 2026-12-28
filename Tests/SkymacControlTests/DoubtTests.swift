import CoreGraphics
import Foundation
import SkymacCore
import Testing

@testable import SkymacControl

/// The reason to ask that comes with a model's pick. Nothing here acts or needs a permission.
@MainActor
@Suite struct DoubtTests {
    private let doubt = Doubt(why: "no rule could tell which control you meant", who: "your model “mine”")

    @Test func itOnlyAddsAQuestion() {
        #expect(doubt.added(to: .allow) == .ask(doubt.why))
        #expect(doubt.added(to: .ask("it may delete something")) == .ask("it may delete something, and no rule could tell which control you meant"))
        #expect(doubt.added(to: .deny("password managers are off limits")) == .deny("password managers are off limits"))
    }

    @Test func itAlwaysAsksAndADenyStaysADeny() async throws {
        var questions: [Question] = []
        var answer = false
        let hands = Hands(log: ActionLog(nil)) {
            questions.append($0)
            return answer ? .yes : .no
        }
        hands.startTap = { true }
        let request = hands.begin()
        func permit(_ name: String, in bundle: String, doubt: Doubt?) async throws -> StepResult? {
            try await hands.permit(
                .press, ActionTarget(role: "AXButton", names: [name]), AppContext(name: "Post", bundleID: bundle), says: "press “\(name)”", doubt: doubt, for: request)
        }
        // Harmless by itself.
        #expect(try await permit("Count", in: "test.post", doubt: nil) == nil && questions.isEmpty)
        #expect(try await permit("Count", in: "test.post", doubt: doubt) != nil)
        #expect(questions.map(\.why) == [doubt.why] && questions[0].model == "your model “mine”")
        answer = true
        #expect(try await permit("Count", in: "test.post", doubt: doubt) == nil)
        // One card with both reasons.
        #expect(try await permit("Delete", in: "test.post", doubt: doubt) == nil)
        #expect(questions.count == 3 && questions[2].why.hasSuffix(", and \(doubt.why)") && !questions[2].why.hasPrefix(doubt.why))
        // Off limits stays so, and nothing is asked.
        #expect(try await permit("Count", in: "com.apple.systempreferences", doubt: doubt) != nil && questions.count == 3)
    }

    @Test func aControlThatChangedIsNotTheOneThatWasSeen() {
        let seen = Reading.Control(id: "e1", line: 0, role: "AXButton", isActionable: true, names: ["Archive"], value: nil, frame: CGRect(x: 10, y: 10, width: 50, height: 20))
        func isSame(id: String = "e1", role: String = "AXButton", name: String = "Archive", x: Double = 10, width: Double = 50, isEnabled: Bool = true) -> Bool {
            var now = Reading(lines: [])
            now.controls = [Reading.Control(
                id: id, line: 0, role: role, isActionable: true, names: [name], value: nil, frame: CGRect(x: x, y: 10, width: width, height: 20), isEnabled: isEnabled)]
            return Hands.isSame(seen, in: now)
        }
        #expect(isSame() && isSame(x: 11) && isSame(width: 49))
        #expect(!isSame(x: 11.5) && !isSame(width: 52) && !isSame(name: "Delete") && !isSame(role: "AXLink") && !isSame(id: "e2") && !isSame(isEnabled: false))
    }
}
