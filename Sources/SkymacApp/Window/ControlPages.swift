import Recorder
import SkymacLook
import SwiftUI

// The pages of the control side's settings. They show its switches and its facts, and have no switch that weakens anything.

struct VoicePage: View {
    @Bindable var settings: VoiceSettings
    var target: String?
    var islandChanged: () -> Void = {}
    @AppStorage("sendsOnPause") private var sendsOnPause = true
    /// `IslandPanel.isWanted`, watched here, so that the status menu's switch shows too.
    @AppStorage("showsIsland") private var showsIsland = true

    var body: some View {
        VoiceRows(
            shortcut: $settings.hotKey, sendsOnPause: $sendsOnPause, showsIsland: $showsIsland, opensAtLogin: $settings.opensAtLogin, target: target
        )
        .onAppear { settings.readOpensAtLogin() }
        .onChange(of: showsIsland) { islandChanged() }
        // The recorder's reminder to start at login reads this.
        .onChange(of: settings.opensAtLogin) { UserDefaults.standard.set(settings.opensAtLogin, forKey: "launchAtLogin") }
    }
}

/// Plain values, so that it can be drawn without a registered shortcut.
struct VoiceRows: View {
    @Binding var shortcut: HotKey.Choice
    @Binding var sendsOnPause: Bool
    @Binding var showsIsland: Bool
    @Binding var opensAtLogin: Bool
    var target: String?

    var body: some View {
        SettingsScroll("Voice and Shortcuts", target: target) {
            PageSection(title: "Talking to skymac") {
                SettingRow("Keyboard shortcut", help: "Starts listening from anywhere.", id: "voice.shortcut") {
                    Picker("Keyboard shortcut", selection: $shortcut) {
                        ForEach(HotKey.Choice.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingToggle("Send when I pause", id: "voice.sendsOnPause", isOn: $sendsOnPause)
            }
            PageSection(title: "While it works") {
                SettingToggle("Show what skymac is doing", id: "voice.island", isOn: $showsIsland)
            }
            PageSection(title: "Startup") {
                SettingToggle("Open at login", id: "voice.openAtLogin", isOn: $opensAtLogin)
            }
        }
    }
}

struct ClaudePage: View {
    /// The last time an answer came back, as far as the journal goes.
    var lastAnswer: Date?
    var target: String?
    var program = ClaudeCode.program
    @AppStorage(MemoryTools.historyKey) private var usesHistory = true

    var body: some View {
        SettingsScroll("Claude", target: target) {
            PageSection(title: "On this Mac") {
                SettingRow("Claude Code", id: "claude.program") {
                    Text(program == nil ? "Not installed" : "Installed").foregroundStyle(.secondary)
                }
                if let program {
                    SettingNote("At \(program).")
                } else {
                    SettingNote("Install it from claude.com/claude-code.")
                }
                if let lastAnswer { SettingNote("The last answer came \(lastAnswer.formatted(date: .abbreviated, time: .shortened)).") }
                SettingNote("Model: \(ClaudeCode.model)")
            }
            PageSection(title: "What it may use") {
                Text("skymac’s own tools to look, act, speak, listen and remember, web search, and reading the Agent Hub. It has no shell and no tools for files.")
                    .fixedSize(horizontal: false, vertical: true)
                SettingToggle("Let Claude look in the history", id: "claude.history", isOn: $usesHistory)
            }
        }
    }
}

struct SafetyPage: View {
    var target: String?

    var body: some View {
        SettingsScroll("Safety", target: target) {
            PageSection(title: "What asks first") {
                lines(
                    "A press that may send, delete, buy or do something else that is hard to take back",
                    "A control without a name, or one that skymac cannot tell apart from a risky one",
                    "Typing into a terminal, or into a field for payment or sign-in details",
                    "Passing something on to the web after reading your screen history")
            }
            .id("safety.asks")
            PageSection(title: "What is never done") {
                lines(
                    "Using password managers, System Settings, or macOS’s own prompts",
                    "Typing into password fields",
                    "Force Quit, locking or logging out",
                    "skymac or Claude controlling themselves")
            }
            .id("safety.never")
            PageSection(title: "The card") {
                Text("Only your own click says yes. A card waits \(Int(ApprovalCard.seconds)) seconds, or \(Int(ApprovalCard.readingSeconds)) seconds when there is something long to read. No answer means no.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id("safety.card")
        }
    }

    private func lines(_ lines: String...) -> some View {
        ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
    }
}
