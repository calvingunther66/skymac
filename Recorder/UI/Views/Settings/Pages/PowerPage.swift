import SkymacLook
import SwiftUI

/// When and how fast text is read from the pictures. Plain values.
struct PowerPage<AppPicker: View>: View {
    @Binding var isPaused: Bool
    @Binding var onlyPluggedIn: Bool
    @Binding var waitsInLowPower: Bool
    @Binding var level: Int
    @Binding var fullWhenPluggedIn: Bool
    var isOnPower = true
    var isLowPower = false
    var apps: [ExcludedAppInfo] = []
    /// The listed apps are the only ones read, not the ones left out.
    var readsOnlyThese = false
    var removeApp: (ExcludedAppInfo) -> Void = { _ in }
    @Binding var isPickingApp: Bool
    var openHealth: () -> Void = {}
    @ViewBuilder var appPicker: AppPicker

    private var isFull: Bool { fullWhenPluggedIn && isOnPower }

    var body: some View {
        PageSection(title: "When") {
            SettingToggle(
                "Pause text reading", help: "Pictures are still taken, and read later.", id: SettingsView.powerOCRCardTargetID, isOn: $isPaused)
            if !isPaused {
                SettingToggle("Read text only when plugged in", id: "power.pluggedIn", isOn: $onlyPluggedIn)
                SettingToggle("Wait in Low Power Mode", id: "power.lowPower", isOn: $waitsInLowPower)
            }
            HStack {
                SettingNote(now)
                Spacer(minLength: 12)
                Button("Open Health", action: openHealth)
            }
        }
        PageSection(title: "How fast") {
            SettingRow(
                "Text reading speed", help: isFull ? "At full speed while plugged in. Your own choice is \(Self.name(level))." : Self.meaning(level),
                id: SettingsView.powerOCRPriorityTargetID
            ) {
                Picker("Text reading speed", selection: $level) {
                    ForEach(1...5, id: \.self) { Text(Self.name($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(isFull)
            }
            SettingToggle("Read at full speed when plugged in", id: "power.autoMax", isOn: $fullWhenPluggedIn)
        }
        PageSection(title: "Apps") {
            SettingRow(
                "Apps whose text is read", help: apps.isEmpty ? "All of them." : readsOnlyThese ? "Only these." : "All but these.", id: "power.appFilter"
            ) {
                Button("Choose Apps…") { isPickingApp = true }.popover(isPresented: $isPickingApp) { appPicker }
            }
            ForEach(apps) { app in
                HStack {
                    Text(app.name)
                    Spacer(minLength: 12)
                    Button("Remove") { removeApp(app) }.accessibilityLabel("Remove \(app.name)")
                }
            }
        }
    }

    private var now: String {
        if isPaused { "Text reading is paused." }
        else if onlyPluggedIn && !isOnPower { "On battery: text waits to be read." }
        else if waitsInLowPower && isLowPower { "Low Power Mode is on: text waits to be read." }
        else { "Text is read as pictures arrive." }
    }

    static func name(_ level: Int) -> String {
        switch level {
        case 1: "Efficiency"
        case 2: "Light"
        case 4: "Performance"
        case 5: "Max"
        default: "Balanced"
        }
    }

    static func meaning(_ level: Int) -> String {
        switch level {
        case 1: "Uses little of the processor, but can fall behind and stay behind."
        case 2: "Uses little of the processor, and catches up when the Mac is idle."
        case 4: "Short heavy bursts. Stays current in busy work."
        case 5: "Heavy spikes. Text can be searched almost at once."
        default: "Keeps up with most work."
        }
    }
}
