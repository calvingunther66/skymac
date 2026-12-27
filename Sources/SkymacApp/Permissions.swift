import AVFoundation
import AppKit
import ApplicationServices
import Recorder
import SkymacLook
import SwiftUI

/// What macOS has to allow. Only a person can answer its questions: skymac asks,
/// and never clicks a prompt or a switch itself.
enum Permission: String, CaseIterable, Identifiable {
    case microphone, accessibility, screenRecording, inputMonitoring

    var id: Self { self }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        case .inputMonitoring: "Input Monitoring"
        }
    }

    var reason: String {
        switch self {
        case .microphone: "To hear a request. Speech becomes text on this Mac and is not kept."
        case .accessibility: "To find buttons and fields, and to use them for you. macOS 27.4 lists it as System & App Protection Override."
        case .screenRecording: "To record your screen on this Mac, so that you can go back to it and show Claude how something is done."
        case .inputMonitoring: "To record where you click and which shortcuts you press. What you type is never recorded, only how much."
        }
    }

    var isGranted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .inputMonitoring: CGPreflightListenEventAccess()
        }
    }

    /// Lets macOS ask, and opens System Settings when it will not. For Accessibility it
    /// stays silent after one refusal and does not say so, so Settings always opens.
    @MainActor
    func request() async {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                openSettings()
            }
        case .accessibility:
            // The value of kAXTrustedCheckOptionPrompt, which Swift 6 cannot read safely.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            if !isGranted { openSettings() }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .inputMonitoring:
            if !CGRequestListenEventAccess() { openSettings() }
        }
    }

    @MainActor
    func openSettings() {
        let pane =
            switch self {
            case .microphone: "Privacy_Microphone"
            case .accessibility: "Privacy_Accessibility"
            case .screenRecording: "Privacy_ScreenCapture"
            case .inputMonitoring: "Privacy_ListenEvent"
            }
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

struct PermissionsView: View {
    @State private var granted: Set<Permission> = []

    var body: some View {
        PermissionRows(granted: granted) { permission in
            Task {
                await permission.request()
                refresh()
            }
        }
        // macOS does not announce these changes.
        .task {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() {
        let now = Set(Permission.allCases.filter(\.isGranted))
        if now != granted { granted = now }
    }
}

/// Plain values, so that it can be drawn without asking macOS.
struct PermissionRows: View {
    var granted: Set<Permission> = []
    var allow: (Permission) -> Void = { _ in }

    var body: some View {
        PageScroll(WindowPage.permissions.title) {
            Text("skymac works on this Mac with these permissions. You can take them back in System Settings at any time.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Permission.allCases) { permission in
                    Divider()
                    SettingRow(permission.title, help: permission.reason) {
                        if granted.contains(permission) {
                            Label("Allowed", systemImage: "checkmark").foregroundStyle(.secondary)
                        } else {
                            Button("Allow…") { allow(permission) }.accessibilityLabel("Allow \(permission.title)")
                        }
                    }
                }
            }
            PageSection(title: "If it does not work") {
                SettingRow(
                    "skymac is not in the list, or is still not allowed",
                    help: "In System Settings, click + and choose Skymac. If it is in the list already, remove it there with − first. Then quit skymac and open it again."
                ) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                }
            }
        }
    }
}
