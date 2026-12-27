import SkymacLook
import SwiftUI

/// OpenRouter: the person's own key, and what is sent there. Plain values; it never holds the stored key.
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

    /// A refused key counts: pressing Test is what asks macOS for it.
    var canTest: Bool { !isTesting && (hasStoredKey || keyWasRefused || !keyInput.isEmpty) }

    var body: some View {
        PageSection(title: "Cloud descriptions") {
            SettingToggle(
                "Describe pictures in the cloud",
                help: "Sends screenshots to OpenRouter. Each is first read on this Mac, and at most 600 a day are then sent, plus up to 100 for searches in the timeline. Apps whose text is not read are never sent.",
                id: "ai.indexing", isOn: $describes)
            if describes {
                SettingRow("Model for descriptions", help: "It must take pictures.", id: "ai.indexingModel") {
                    Picker("Model for descriptions", selection: $indexingChoice) {
                        Text("NVIDIA Nemotron 3 Nano Omni (free)").tag(usualIndexingModel)
                        Text("Another Model…").tag("custom")
                    }
                    .labelsHidden().fixedSize()
                }
                if indexingChoice == "custom" { slug("Model slug for descriptions", $customIndexingModel, applyIndexingModel) }
                HStack {
                    Button(isRestarting ? "Restarting…" : "Restart Describing", action: restartIndexing).disabled(isRestarting)
                        .help("Forgets the waiting time after a limit, and starts again with what is left.")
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
