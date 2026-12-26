// From DeskDive (macos/DeskDive/Intents.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppIntents

struct TalkToClaude: AppIntent {
    static let title: LocalizedStringResource = "Talk to Claude"
    static let description = IntentDescription(
        "Listens to you, lets Claude do it on this Mac, and speaks the answer.")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared.talk()
        return .result()
    }
}

struct AskClaude: AppIntent {
    static let title: LocalizedStringResource = "Ask Claude"
    static let description = IntentDescription(
        "Lets Claude do what the text says on this Mac, and speaks the answer.")

    @Parameter(title: "Text", inputOptions: .init(multiline: true))
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Ask Claude \(\.$text)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try AppDelegate.shared.hand(text)
        return .result()
    }
}

struct ClaudeMissing: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "Claude Code isn’t installed. Get it from claude.com/claude-code."
    }
}

struct ToolsMissing: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "skymac’s tools didn’t start. Quit skymac and open it again. Nothing was sent to Claude."
    }
}

struct SkymacShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TalkToClaude(),
            phrases: ["Talk to Claude with \(.applicationName)", "Talk with \(.applicationName)"],
            shortTitle: "Talk to Claude", systemImageName: "waveform")
    }
}
