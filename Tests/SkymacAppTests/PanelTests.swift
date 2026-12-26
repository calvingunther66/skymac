import SkymacControl
import Testing

@testable import SkymacApp

@MainActor
@Suite struct PanelTests {
    /// Closing the dashboard hides the app. None of these is shown here.
    @Test func hidingTheAppHidesNoneOfThese() {
        #expect(!ApprovalCard(Question(app: "Mail", what: "press “Send”", why: "it sends something")).panel.canHide)
        #expect(!WorkPointer().make().canHide)
        #expect(!VoicePanel(VoiceModel(), settings: nil).canHide)
    }

    @Test func saysWhatIsMissing() {
        #expect(AppDelegate.problem(hasTools: true, hasClaude: true) == nil)
        #expect(AppDelegate.problem(hasTools: true, hasClaude: false) == .claudeMissing)
        #expect(AppDelegate.problem(hasTools: false, hasClaude: true) == .toolsMissing)
        #expect(AppDelegate.problem(hasTools: false, hasClaude: false) == .toolsMissing)
        #expect(String(localized: ToolsMissing().localizedStringResource) != String(localized: ClaudeMissing().localizedStringResource))
    }

    /// The person's words take the big line, so the small one has to say what is wrong.
    @Test func namesTheProblemAlsoBesideTheirWords() {
        let model = VoiceModel()
        for (problem, cause) in [(VoiceModel.Problem.toolsMissing, "skymac’s tools didn’t start. "), (.claudeMissing, "Claude Code isn’t installed. ")] {
            model.phase = .failed(problem)
            model.text = "Open Notes"
            let status = VoiceView(model: model).status
            #expect(status.hasPrefix(cause))
            // Without words it is in the big line, and not said twice.
            model.text = ""
            #expect(cause + VoiceView(model: model).status == status)
        }
    }
}
