import RecorderSearch
import RecorderShared
import SkymacLook
import SwiftUI

/// Who describes screens, the person's own OpenRouter key, and what is sent where. Plain values; it never holds the stored key.
struct AIPage: View {
    @Binding var keyInput: String
    var hasStoredKey = false
    var keyWasRefused = false
    var isTesting = false
    var status: String?
    var statusIsProblem = false
    var saveKey: () -> Void = {}
    var test: () -> Void = {}
    var removeKey: () -> Void = {}
    var getKey: () -> Void = {}
    var models: [String] = []
    /// A model's slug, or "custom".
    @Binding var modelChoice: String
    @Binding var customModel: String
    var applyModel: () -> Void = {}
    @Binding var contextFrames: Double
    @Binding var temperature: Double
    @Binding var describes: Bool
    var usualIndexingModel: String
    @Binding var indexingChoice: String
    @Binding var customIndexingModel: String
    var applyIndexingModel: () -> Void = {}
    var isRestarting = false
    var restartStatus: String?
    var restartIndexing: () -> Void = {}
    var describedBy: Binding<DescriptionProvider> = .constant(.openRouter)
    /// The person's shortcuts, once `shortcutsRead`.
    var shortcuts: [AppleShortcut] = []
    var shortcutsRead = false
    /// The identifier of the one picked, empty for none, and its name.
    var shortcut: Binding<String> = .constant("")
    var shortcutName = ""
    var refreshShortcuts: () -> Void = {}
    var testShortcut: () -> Void = {}
    var isTestingShortcut = false
    var shortcutResult: String?
    var shortcutResultIsProblem = false
    /// What describing is doing now, and today's numbers.
    var activity: String?
    var onlyWhileAway: Binding<Bool> = .constant(true)
    var appleBudget: Binding<Int> = .constant(DescriptionProvider.usualAppleBudget)

    /// A refused key counts: pressing Test is what asks macOS for it.
    var canTest: Bool { !isTesting && (hasStoredKey || keyWasRefused || !keyInput.isEmpty) }

    private var usesApple: Bool { describedBy.wrappedValue == .apple }
    private var isGone: Bool { shortcutsRead && !shortcut.wrappedValue.isEmpty && !shortcuts.contains { $0.id == shortcut.wrappedValue } }
    var canTestShortcut: Bool { !isTestingShortcut && shortcuts.contains { $0.id == shortcut.wrappedValue } }

    var body: some View {
        PageSection(title: "Cloud descriptions") {
            SettingToggle(
                "Describe pictures in the cloud",
                help: usesApple
                    ? "Sends screenshots to Apple’s cloud. Each is first read on this Mac, and at most \(appleBudget.wrappedValue) requests of 5 are then sent a day, not counting those without an answer. Apps whose text is not read are never sent."
                    : "Sends screenshots to OpenRouter. Each is first read on this Mac, and at most 600 a day are then sent, plus up to 100 for searches in the timeline. Apps whose text is not read are never sent.",
                id: "ai.indexing", isOn: $describes)
            // Shown with the switch off too, so that the choice can be made before anything is sent.
            SettingRow("Described by", help: "Who is sent the pictures. Never both.", id: "ai.describedBy") {
                Picker("Described by", selection: describedBy) {
                    Text("OpenRouter").tag(DescriptionProvider.openRouter)
                    Text("Apple Cloud Pro").tag(DescriptionProvider.apple)
                }
                .labelsHidden().fixedSize()
            }
            if usesApple { appleRows }
            if describes, !usesApple {
                SettingRow("Model for descriptions", help: "It must take pictures.", id: "ai.indexingModel") {
                    Picker("Model for descriptions", selection: $indexingChoice) {
                        Text("NVIDIA Nemotron 3 Nano Omni (free)").tag(usualIndexingModel)
                        Text("Another Model…").tag("custom")
                    }
                    .labelsHidden().fixedSize()
                }
                if indexingChoice == "custom" { slug("Model slug for descriptions", $customIndexingModel, applyIndexingModel) }
            }
            if describes, let activity { SettingNote(activity) }
            if describes {
                HStack {
                    Button(isRestarting ? "Restarting…" : "Restart Describing", action: restartIndexing).disabled(isRestarting)
                        .help("Forgets the waiting time after failures, and starts again with what is left. Apple’s limit for the day stays.")
                    if let restartStatus { SettingNote(restartStatus) }
                }
            }
        }
        PageSection(title: "Key") {
            SettingRow("OpenRouter key", help: keyHelp, id: "ai.key") {
                HStack {
                    SecureField(hasStoredKey ? "A new key" : "sk-or-v1-…", text: $keyInput).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(saveKey)
                    Button("Save", action: saveKey).disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                Button("Test Connection", action: test).disabled(!canTest)
                Button("Get a Key…", action: getKey)
                if hasStoredKey { Button("Remove Key…", action: removeKey) }
                if isTesting { ProgressView().controlSize(.small).accessibilityLabel("Testing") }
            }
            if let status {
                Label(status, systemImage: statusIsProblem ? "exclamationmark.triangle" : "checkmark")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        PageSection(title: "Questions about your history") {
            SettingRow("Model for questions about history", help: "Not the model that works your Mac.", id: "ai.model") {
                Picker("Model for questions about history", selection: $modelChoice) {
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                    Text("Another Model…").tag("custom")
                }
                .labelsHidden().fixedSize()
            }
            if modelChoice == "custom" { slug("Model slug", $customModel, applyModel) }
            SettingSlider(
                label: "Screens sent with a question", help: "Their text, window titles and web addresses. No pictures.", id: "ai.contextFrames",
                value: $contextFrames, range: 5...50, step: 5, text: "\(Int(contextFrames)) screens")
            SettingSlider(
                label: "Temperature", help: "Lower keeps answers closer to what was recorded.", id: "ai.temperature", value: $temperature,
                range: 0...1, step: 0.1, text: String(format: "%.1f of 1", temperature))
        }
    }

    @ViewBuilder private var appleRows: some View {
        SettingToggle(
            "Only while I’m away", help: "Sends only after 5 minutes without a key or the pointer, or while the screen is locked.",
            id: "ai.appleAwayOnly", isOn: onlyWhileAway)
        SettingRow("At most a day", help: "Apple’s daily limit is shared with your Family Sharing group.", id: "ai.appleBudget") {
            Picker("At most a day", selection: appleBudget) {
                ForEach(DescriptionProvider.appleBudgets, id: \.self) { Text("\($0) requests").tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        SettingNote("Pictures of your screen leave this Mac for Apple’s Private Cloud Compute, which by Apple’s word keeps nothing and shows nothing to Apple.")
        SettingNote("In Shortcuts, make one with a single action, Use Model: set it to Cloud Pro and give it the Shortcut Input. Whoever can change that shortcut can change where your pictures go, and skymac cannot see what is in it.")
        SettingRow("Shortcut", help: "Yours. Skymac makes none and picks none.", id: "ai.shortcut") {
            Picker("Shortcut", selection: shortcut) {
                Text("None Chosen").tag("")
                ForEach(shortcuts) { Text($0.name).tag($0.id) }
                if !shortcut.wrappedValue.isEmpty, !shortcuts.contains(where: { $0.id == shortcut.wrappedValue }) {
                    Text(shortcutName).tag(shortcut.wrappedValue)
                }
            }
            .labelsHidden().fixedSize()
        }
        if isGone {
            Label("The shortcut “\(shortcutName)” is gone. Nothing is sent until you choose one.", systemImage: "exclamationmark.triangle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Refresh", action: refreshShortcuts)
            Button("Test", action: testShortcut).disabled(!canTestShortcut)
                .help("Sends one picture that skymac draws itself, never one of yours.")
            if isTestingShortcut { ProgressView().controlSize(.small).accessibilityLabel("Testing") }
        }
        if let shortcutResult {
            Label(shortcutResult, systemImage: shortcutResultIsProblem ? "exclamationmark.triangle" : "checkmark")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var keyHelp: String {
        if keyWasRefused { "A key is saved, but macOS did not let skymac read it. Press Test Connection and allow it when macOS asks." }
        else if hasStoredKey { "A key is saved in your keychain." }
        else { "Kept in your keychain." }
    }

    private func slug(_ title: String, _ text: Binding<String>, _ apply: @escaping () -> Void) -> some View {
        HStack {
            TextField(title, text: text).textFieldStyle(.roundedBorder).onSubmit(apply)
            Button("Use", action: apply)
        }
    }
}
