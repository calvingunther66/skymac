import SkymacLook
import SwiftUI

/// What is recorded and when. Plain values, so that it can be drawn without a history.
struct RecordingPage<WebSetup: View>: View {
    @Binding var capturesOnWindowChange: Bool
    @Binding var capturesOnClick: Bool
    @Binding var interval: Double
    @Binding var logsInput: Bool
    @Binding var keepsPointer: Bool
    @Binding var keepsPointerFrames: Bool
    @Binding var videoQuality: Double
    @Binding var deduplication: Double
    @Binding var reminderMinutes: Double
    @Binding var collectsLinks: Bool
    var hasInputMonitoring = true
    var videoQualityText: String
    var deduplicationText: String
    var deduplicationMeaning: String
    var estimate: String
    var estimateDirection: SettingsView.StorageEstimateDeltaDirection?
    @ViewBuilder var webSetup: WebSetup

    var body: some View {
        PageSection(title: "When a picture is taken") {
            SettingToggle("Capture when the window changes", help: "At once when you switch apps or windows.", id: "capture.windowChange", isOn: $capturesOnWindowChange)
            SettingToggle(
                "Capture after a click", help: hasInputMonitoring ? "Shortly after a left click." : "Shortly after a left click. Needs Input Monitoring.",
                id: "capture.mouseClick", isOn: $capturesOnClick)
            SettingRow("Capture on a timer", id: "capture.interval") { CaptureIntervalPicker(selectedInterval: $interval) }
            SettingToggle(
                "Log clicks, scrolls and shortcuts",
                help: "With typing counts, never the characters you type. An extra picture on every click. Needs Input Monitoring; Accessibility adds what was clicked. Secure fields, excluded apps and private windows are never logged.",
                id: "capture.inputEvents", isOn: $logsInput)
        }
        PageSection(title: "What is kept") {
            SettingSlider(label: "Video quality", id: "capture.videoQuality", value: $videoQuality, range: 0...1, step: 0.05, text: videoQualityText)
            SettingSlider(
                label: "Skip pictures that look the same", help: deduplicationMeaning, id: "capture.deduplication", value: $deduplication,
                range: 0.98...1, step: SettingsView.deduplicationThresholdSliderStep, text: deduplicationText)
            SettingToggle("Keep where the pointer was", help: "It shows in the timeline, and takes more space.", id: "capture.mousePosition", isOn: $keepsPointer)
            SettingToggle(
                "Keep pictures when only the pointer moved", help: keepsPointer ? nil : "Needs “Keep where the pointer was”.",
                id: "capture.mouseMovement", isOn: $keepsPointerFrames
            )
            .disabled(!keepsPointer)
            SettingRow("Estimated storage", help: "A guess from these settings, not a measurement.", id: "capture.estimate") {
                HStack(spacing: 6) {
                    Text(estimate).monospacedDigit()
                    if let estimateDirection {
                        Image(systemName: estimateDirection == .increase ? "arrow.up" : "arrow.down")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(estimateDirection == .increase ? "Went up" : "Went down")
                    }
                }
            }
        }
        PageSection(title: "When recording is stopped") {
            SettingRow("Remind me again after", help: "After you choose “Remind Me Later”.", id: SettingsView.pauseReminderIntervalTargetID) {
                PauseReminderDelayPicker(selectedMinutes: $reminderMinutes)
            }
        }
        PageSection(title: "Web pages") {
            SettingToggle(
                "Collect links on web pages", help: "Experimental. Reads the visible links with AppleScript.", id: "capture.inPageURLs",
                isOn: $collectsLinks)
            if collectsLinks { webSetup }
        }
    }
}

struct CaptureIntervalPicker: View {
    @Binding var selectedInterval: Double
    static let intervals: [Double] = [2, 5, 10, 15, 30, 60, 0]

    var body: some View {
        Picker("Capture on a timer", selection: $selectedInterval) {
            // A stored value of another kind still shows.
            ForEach(Self.intervals.contains(selectedInterval) ? Self.intervals : Self.intervals + [selectedInterval], id: \.self) {
                Text(Self.intervalLabel($0)).tag($0)
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    static func intervalLabel(_ interval: Double) -> String {
        if interval <= 0 {
            return "None"
        }
        if interval >= 60 {
            return "\(Int(interval / 60))m"
        }
        return "\(Int(interval))s"
    }
}

struct PauseReminderDelayPicker: View {
    @Binding var selectedMinutes: Double

    private static let options: [(minutes: Double, label: String)] = [
        (1, "1 minute"), (5, "5 minutes"), (15, "15 minutes"), (30, "30 minutes"), (60, "1 hour"),
        (120, "2 hours"), (240, "4 hours"), (480, "8 hours"), (0, "Never"),
    ]

    var body: some View {
        Picker("Remind me again after", selection: $selectedMinutes) {
            ForEach(Self.options, id: \.minutes) { Text($0.label).tag($0.minutes) }
            if !Self.options.contains(where: { $0.minutes == selectedMinutes }) { Text("\(Int(selectedMinutes)) minutes").tag(selectedMinutes) }
        }
        .labelsHidden()
        .fixedSize()
    }
}
