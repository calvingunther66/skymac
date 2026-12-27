import SkymacLook
import SwiftUI

/// What is left out of the recording, and deleting what is recent. Plain values.
struct PrivacyPage<PrivateSetup: View, AppPicker: View>: View {
    let excludedApps: [ExcludedAppInfo]
    var removeApp: (ExcludedAppInfo) -> Void = { _ in }
    @Binding var isPickingApp: Bool
    @Binding var blacksOutPrivate: Bool
    @Binding var usesPatterns: Bool
    @Binding var titlePatterns: String
    @Binding var addressPatterns: String
    @Binding var scrubsSecrets: Bool
    var hasMasterKey = false
    @Binding var hidesPhrases: Bool
    @Binding var phraseInput: String
    var phrases: [String] = []
    var addPhrase: () -> Void = {}
    var removePhrase: (String) -> Void = { _ in }
    var deleting: QuickDeleteOption?
    var quickDelete: (QuickDeleteOption) -> Void = { _ in }
    @ViewBuilder var privateSetup: PrivateSetup
    @ViewBuilder var appPicker: AppPicker

    var body: some View {
        PageSection(title: "Apps") {
            SettingRow("Apps that are never recorded", help: excludedApps.isEmpty ? "None yet." : nil, id: "privacy.excludedApps") {
                Button("Add App…") { isPickingApp = true }.popover(isPresented: $isPickingApp) { appPicker }
            }
            ForEach(excludedApps) { app in
                HStack {
                    Text(app.name)
                    Spacer(minLength: 12)
                    Button("Remove") { removeApp(app) }.accessibilityLabel("Remove \(app.name)")
                }
            }
        }
        PageSection(title: "Windows") {
            SettingToggle("Black out private windows", help: "Private and incognito windows of browsers.", id: "privacy.privateWindows", isOn: $blacksOutPrivate)
            if blacksOutPrivate { privateSetup }
            SettingToggle(
                "Black out windows by name or address", help: "Text to look for, one per line, in either case. Firefox does not tell its address.",
                id: "privacy.patterns", isOn: $usesPatterns)
            if usesPatterns {
                patterns("Window titles with", $titlePatterns)
                patterns("Web addresses with", $addressPatterns)
            }
        }
        PageSection(title: "Text") {
            SettingToggle(
                "Remove secrets and card numbers from text",
                help: "Keys, tokens, addresses with passwords and card numbers become [REDACTED] in searchable text, in new recordings only. It works by patterns: it can miss some. "
                    + (hasMasterKey
                        ? "Those lines are also scrambled in the recording, and your master key shows them again."
                        : "Without a master key the originals are not kept."),
                id: "privacy.scrubSecrets", isOn: $scrubsSecrets)
            SettingToggle(
                "Hide chosen words",
                help: "Hidden from search and the timeline. The text is encrypted with your master key; the picture is only scrambled in a way that can be undone, which is no security boundary."
                    + (hasMasterKey ? "" : " Turning it on first makes a master key in your keychain."),
                id: "privacy.phrases", isOn: $hidesPhrases)
            if hidesPhrases {
                HStack {
                    TextField("Word or phrase", text: $phraseInput).textFieldStyle(.roundedBorder).onSubmit(addPhrase)
                    Button("Add", action: addPhrase).disabled(phraseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ForEach(phrases, id: \.self) { phrase in
                    HStack {
                        Text(phrase)
                        Spacer(minLength: 12)
                        Button("Remove") { removePhrase(phrase) }.accessibilityLabel("Remove \(phrase)")
                    }
                }
            }
        }
        PageSection(title: "Delete") {
            SettingRow("Delete recent recordings", help: "For good. It asks first.", id: "privacy.quickDelete") {
                HStack {
                    if deleting != nil { ProgressView().controlSize(.small).accessibilityLabel("Deleting") }
                    button("Last 5 Minutes…", .fiveMinutes)
                    button("Last Hour…", .oneHour)
                    button("Last 24 Hours…", .oneDay)
                }
            }
        }
    }

    private func button(_ title: String, _ option: QuickDeleteOption) -> some View {
        Button(title) { quickDelete(option) }.disabled(deleting != nil)
    }

    private func patterns(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingNote(title)
            TextEditor(text: text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                .accessibilityLabel(title)
        }
    }
}
