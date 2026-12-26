import SkymacLook
import SwiftUI

// The pages of the control side's settings. They show its switches and its facts, and have no switch that weakens anything.

struct VoicePage: View {
    @Bindable var settings: VoiceSettings
    var islandChanged: () -> Void = {}
    @AppStorage("sendsOnPause") private var sendsOnPause = true
    /// `IslandPanel.isWanted`, watched here, so that the status menu's switch shows too.
    @AppStorage("showsIsland") private var showsIsland = true

    var body: some View {
        PageScroll("Voice and Shortcuts") {
            PageSection(title: "Talking to skymac") {
                Picker("Keyboard Shortcut", selection: $settings.hotKey) {
                    ForEach(HotKey.Choice.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Toggle("Send When I Pause", isOn: $sendsOnPause)
            }
            PageSection(title: "While it works") {
                Toggle("Show What skymac Is Doing", isOn: $showsIsland)
            }
        }
        .onChange(of: showsIsland) { islandChanged() }
    }
}

struct ClaudePage: View {
    /// The last time an answer came back, as far as the journal goes.
    var lastAnswer: Date?
    @AppStorage(MemoryTools.historyKey) private var usesHistory = true

    var body: some View {
        PageScroll("Claude") {
            PageSection(title: "Claude Code") {
                if let program = ClaudeCode.program {
                    Text("Claude Code is installed, at \(program).").textSelection(.enabled)
                } else {
                    Text("Claude Code is not installed. Install it from claude.com/claude-code.").textSelection(.enabled)
                }
                if let lastAnswer { Text("The last answer came \(lastAnswer.formatted(date: .abbreviated, time: .shortened)).") }
                Text("Model: \(ClaudeCode.model)")
            }
            PageSection(title: "What it may use") {
                Text("skymac’s own tools to look, act, speak, listen and remember, web search, and reading the Agent Hub. It has no shell and no tools for files.")
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Let Claude look in the history", isOn: $usesHistory)
            }
        }
    }
}

struct SafetyPage: View {
    var body: some View {
        PageScroll("Safety") {
            PageSection(title: "What asks first") {
                lines(
                    "A press that may send, delete, buy or do something else that is hard to take back",
                    "A control without a name, or one that skymac cannot tell apart from a risky one",
                    "Typing into a terminal, or into a field for payment or sign-in details",
                    "Passing something on to the web after reading your screen history")
            }
            PageSection(title: "What is never done") {
                lines(
                    "Using password managers, System Settings, or macOS’s own prompts",
                    "Typing into password fields",
                    "Force Quit, locking or logging out",
                    "skymac or Claude controlling themselves")
            }
            PageSection(title: "The card") {
                Text("Only your own click says yes. A card waits \(Int(ApprovalCard.seconds)) seconds, or \(Int(ApprovalCard.readingSeconds)) when there is something long to read. No answer means no.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func lines(_ lines: String...) -> some View {
        ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
    }
}
