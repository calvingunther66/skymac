import SwiftUI

// What private windows of some browsers need besides, shown under its switch.

extension SettingsView {
    var privateModeAutomationSetupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("1. Browsers that work with Accessibility").font(.callout.weight(.semibold))
            if privateModeAXCompatibleTargets.isEmpty { SettingNote("No compatible browsers found.") }
            ForEach(privateModeAXCompatibleTargets, id: \.bundleID) { target in
                HStack(spacing: 8) {
                    browserIcon(target.bundleID, appURL: target.appURL)
                    Text(target.displayName)
                    Spacer(minLength: 12)
                    SettingNote(hasAccessibilityPermission ? "Ready" : "Needs Accessibility")
                }
            }
            Text("2. Browsers that also need automation").font(.callout.weight(.semibold))
            if privateModeAutomationTargets.isEmpty {
                SettingNote(isRefreshingPrivateModeAutomationTargets ? "Looking for browsers…" : "None of the installed browsers needs it.")
            }
            ForEach(privateModeAutomationTargets, id: \.bundleID) { privateModeAutomationPermissionRow(target: $0) }
            if privateModeAutomationTargets.contains(where: { privateModeAutomationPermissionStateByBundleID[$0.bundleID] == .denied }) {
                Label("One or more browsers are denied.", systemImage: "exclamationmark.triangle").font(.callout)
            } else if privateModeAutomationTargets.contains(where: { privateModeAutomationPermissionStateByBundleID[$0.bundleID] == .needsConsent }) {
                Label("At least one browser still needs Allow.", systemImage: "exclamationmark.triangle").font(.callout)
            }
            Button(isRefreshingPrivateModeAutomationTargets ? "Refreshing…" : "Refresh Browser List") {
                Task { await refreshPrivateModeAutomationTargets(force: true) }
            }
            .disabled(isRefreshingPrivateModeAutomationTargets)
        }
        .task {
            await checkPermissions()
            await refreshPrivateModeAutomationTargets()
        }
    }

    func privateModeAutomationPermissionRow(target: PrivateModeAutomationTarget) -> some View {
        let state = privateModeAutomationPermissionStateByBundleID[target.bundleID]
        let isRunning = privateModeAutomationRunningBundleIDs.contains(target.bundleID)
        let isGranted = state == .granted
        let isBusy = privateModeAutomationBusyBundleIDs.contains(target.bundleID)
        let title = isBusy ? (isRunning ? "Allowing…" : "Launching…") : isGranted ? "Change" : isRunning ? "Allow" : "Launch"

        return HStack(spacing: 8) {
            browserIcon(target.bundleID, appURL: target.appURL)
            Text(target.displayName)
            Spacer(minLength: 12)
            SettingNote(inPageURLPermissionDescription(for: state))
            Button(title) {
                if isGranted || state == .denied {
                    openAutomationSettings()
                    recordPrivateWindowRedactionMetric(
                        action: isGranted ? "change_permission_open_settings" : "denied_permission_open_settings",
                        browserBundleID: target.bundleID, permissionState: state)
                    return
                }
                Task {
                    if isRunning {
                        await requestPrivateModeAutomationPermission(for: target)
                    } else {
                        await launchPrivateModeAutomationTarget(target)
                    }
                }
            }
            .disabled(isBusy)
            .accessibilityLabel("\(title) \(target.displayName)")
        }
    }
}
