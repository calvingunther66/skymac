import SkymacLook
import SwiftUI

struct ShortcutSlot: Identifiable {
    let kind: SettingsView.ManagedShortcutKind
    let label: String
    let shortcut: Binding<SettingsShortcutKey>
    let isRecording: Binding<Bool>
    var others: [SettingsShortcutKey] = []
    var isUsual = true

    var id: String {
        switch kind {
        case .timeline: "general.shortcut.timeline"
        case .dashboard: "general.shortcut.dashboard"
        case .recording: "general.shortcut.recording"
        case .systemMonitor: "general.shortcut.monitor"
        case .comment: "general.shortcut.comment"
        }
    }
}

/// Shortcuts, looks and the timeline. Plain values.
struct GeneralPage: View {
    let shortcuts: [ShortcutSlot]
    var shortcutProblem: String?
    var record: (ShortcutSlot) -> Void = { _ in }
    var restore: (ShortcutSlot) -> Void = { _ in }
    var clear: (ShortcutSlot) -> Void = { _ in }
    var captured: (ShortcutSlot) -> Void = { _ in }
    var taken: () -> Void = {}
    @Binding var theme: ThemePreference
    @Binding var fontStyle: RecorderFontStyle
    @Binding var coloredBorders: Bool
    @Binding var orientation: TimelineScrollOrientation
    @Binding var sensitivity: Double
    var sensitivityText: String
    var sensitivityMeaning: String
    @Binding var scrubbing: Double
    var scrubbingText: String
    var scrubbingMeaning: String

    var body: some View {
        PageSection(title: "Shortcuts that work everywhere") {
            ForEach(shortcuts) { slot in row(slot) }
            if let shortcutProblem { Label(shortcutProblem, systemImage: "exclamationmark.triangle").font(.callout) }
        }
        PageSection(title: "Looks") {
            SettingRow("Appearance", help: "Auto follows your Mac.", id: "general.theme") {
                Picker("Appearance", selection: $theme) {
                    ForEach(ThemePreference.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            SettingRow("Timeline font", id: "general.font") {
                Picker("Timeline font", selection: $fontStyle) {
                    ForEach(RecorderFontStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            SettingToggle("Colored borders on timeline buttons", id: "general.coloredBorders", isOn: $coloredBorders)
        }
        PageSection(title: "Scrolling the timeline") {
            SettingRow("Scroll the timeline", help: orientation.description + ".", id: SettingsView.timelineScrollOrientationTargetID) {
                Picker("Scroll the timeline", selection: $orientation) {
                    ForEach(TimelineScrollOrientation.allCases) { Text($0.shortLabel).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            SettingSlider(
                label: "Scroll sensitivity", help: sensitivityMeaning, id: "general.scrollSensitivity", value: $sensitivity, range: 0.1...1, step: 0.05,
                text: sensitivityText)
            SettingSlider(
                label: "Scrubbing animation", help: scrubbingMeaning, id: "general.scrubbing", value: $scrubbing, range: 0...0.2, step: 0.01,
                text: scrubbingText)
        }
    }

    private func row(_ slot: ShortcutSlot) -> some View {
        let shortcut = slot.shortcut.wrappedValue
        let isRecording = slot.isRecording.wrappedValue
        return SettingRow(slot.label, id: slot.id) {
            HStack {
                Button {
                    record(slot)
                } label: {
                    Text(isRecording ? "Press keys…" : shortcut.isEmpty ? "None" : (shortcut.modifierSymbols + [shortcut.key]).joined(separator: " "))
                        .frame(minWidth: 90)
                }
                .accessibilityLabel("Change the shortcut for \(slot.label)")
                .background(
                    SettingsShortcutCaptureField(
                        isRecording: slot.isRecording, capturedShortcut: slot.shortcut, otherShortcuts: slot.others, onDuplicateAttempt: taken,
                        onShortcutCaptured: { captured(slot) }
                    )
                    .frame(width: 0, height: 0))
                Button("Default") { restore(slot) }.disabled(slot.isUsual || isRecording).accessibilityLabel("Default shortcut for \(slot.label)")
                Button("Clear") { clear(slot) }.disabled(shortcut.isEmpty || isRecording).accessibilityLabel("Clear the shortcut for \(slot.label)")
            }
        }
    }
}
