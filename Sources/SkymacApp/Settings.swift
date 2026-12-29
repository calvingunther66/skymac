// From DeskDive (macos/DeskDive/Settings.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import ServiceManagement

/// Both Shift keys pressed together and let go, with no other key. Other apps seldom use it, and typing capitals is not it.
struct ShiftPair {
    /// When the first of the two went down, and whether both were down since.
    private var since: Double?
    private var hadBoth = false

    /// A modifier key changed. `lastKey` is when any other key was last pressed. True once, as the first of the two is let go.
    mutating func hear(left: Bool, right: Bool, others: Bool, at now: Double, lastKey: Double) -> Bool {
        guard left || right, !others else {
            // Both can go up in one event.
            defer { (since, hadBoth) = (nil, false) }
            return !others && ends(now, lastKey)
        }
        if left, right {
            // One that is held for a while is for typing.
            hadBoth = hadBoth || since.map { now - $0 <= 0.4 } ?? true
            since = since ?? now
            return false
        }
        if hadBoth {
            // The other is still down, and must not begin a new pair.
            defer { (since, hadBoth) = (-.infinity, false) }
            return ends(now, lastKey)
        }
        since = since ?? now
        return false
    }

    private func ends(_ now: Double, _ lastKey: Double) -> Bool {
        guard hadBoth, let since else { return false }
        return now - since <= 1 && lastKey < since
    }
}

/// A system-wide shortcut. One with Space needs no permission. Both Shift keys need Accessibility, which skymac has anyway.
/// Neither sees what is typed.
@MainActor
final class HotKey {
    enum Choice: String, CaseIterable {
        case bothShifts, optionShiftSpace, controlShiftSpace, controlOptionSpace, none

        var title: String {
            switch self {
            case .bothShifts: "Both ⇧ keys together"
            case .optionShiftSpace: "⌥⇧Space"
            case .controlShiftSpace: "⌃⇧Space"
            case .controlOptionSpace: "⌃⌥Space"
            case .none: "None"
            }
        }

        fileprivate var modifiers: Int? {
            switch self {
            case .optionShiftSpace: optionKey | shiftKey
            case .controlShiftSpace: controlKey | shiftKey
            case .controlOptionSpace: controlKey | optionKey
            case .bothShifts, .none: nil
            }
        }
    }

    /// Other assistants answer to Space with Option or Control.
    static let standard = Choice.bothShifts

    private static var pressed: () -> Void = {}
    private var registered: EventHotKeyRef?
    private var monitors: [Any] = []
    private var pair = ShiftPair()
    private var choice = Choice.none
    private var trust: (any NSObjectProtocol)?

    init(_ action: @escaping () -> Void) {
        Self.pressed = action
        var event = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                MainActor.assumeIsolated { HotKey.pressed() }
                return noErr
            }, 1, &event, nil, nil)
        // A monitor from before skymac was allowed Accessibility stays deaf.
        trust = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.choice == .bothShifts else { return }
                self.register(.bothShifts)
            }
        }
    }

    /// Only which modifier keys are down, and when a key was last pressed. Never which.
    private func watchShifts() {
        func heard(_ event: NSEvent) {
            let flags = event.modifierFlags
            let now = ProcessInfo.processInfo.systemUptime
            let lastKey = now - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
            // The bits that tell the left key from the right one: NX_DEVICELSHIFTKEYMASK and NX_DEVICERSHIFTKEYMASK.
            if pair.hear(
                left: flags.rawValue & 0x2 != 0, right: flags.rawValue & 0x4 != 0, others: !flags.isDisjoint(with: [.command, .option, .control, .function]),
                at: now, lastKey: lastKey)
            {
                Self.pressed()
            }
        }
        // The first hears it in other apps, the second in skymac's own windows.
        let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in MainActor.assumeIsolated { heard(event) } }
        let here = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            MainActor.assumeIsolated { heard(event) }
            return event
        }
        monitors = [elsewhere, here].compactMap(\.self)
    }

    func register(_ choice: Choice) {
        if let registered { UnregisterEventHotKey(registered) }
        registered = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        (self.choice, pair) = (choice, ShiftPair())
        if choice == .bothShifts { return watchShifts() }
        guard let modifiers = choice.modifiers else { return }
        RegisterEventHotKey(
            UInt32(kVK_Space), UInt32(modifiers), EventHotKeyID(signature: 0x534B_594D, id: 1),
            GetApplicationEventTarget(), 0, &registered)
    }
}

@MainActor
@Observable
final class VoiceSettings {
    private let key: HotKey

    var hotKey: HotKey.Choice {
        didSet {
            UserDefaults.standard.set(hotKey.rawValue, forKey: "hotKey")
            key.register(hotKey)
        }
    }

    /// macOS keeps this one, and shows it in System Settings.
    var opensAtLogin: Bool {
        didSet {
            guard opensAtLogin != oldValue, opensAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if opensAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("Open at Login: \(error)")
            }
        }
    }

    /// Reset All removed what was stored.
    func wasReset() { hotKey = HotKey.standard }

    /// Reset All and System Settings change it too.
    func readOpensAtLogin() { opensAtLogin = SMAppService.mainApp.status == .enabled }

    init(_ action: @escaping () -> Void) {
        key = HotKey(action)
        hotKey =
            UserDefaults.standard.string(forKey: "hotKey").flatMap(HotKey.Choice.init)
            ?? HotKey.standard
        opensAtLogin = SMAppService.mainApp.status == .enabled
        key.register(hotKey)
    }
}
