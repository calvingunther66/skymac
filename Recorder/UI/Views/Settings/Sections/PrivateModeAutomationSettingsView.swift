import SwiftUI
import RecorderShared
import AppKit
import RecorderCore
import RecorderDatabase
import Carbon.HIToolbox
import ScreenCaptureKit
import SQLCipher
import ServiceManagement
import Darwin
import Carbon
import UniformTypeIdentifiers

extension SettingsView {
    @ViewBuilder
    var privateModeAutomationSetupSection: some View {
        let hasDeniedTargets = privateModeAutomationTargets.contains {
            privateModeAutomationPermissionStateByBundleID[$0.bundleID] == .denied
        }
        let hasNeedsConsentTargets = privateModeAutomationTargets.contains {
            privateModeAutomationPermissionStateByBundleID[$0.bundleID] == .needsConsent
        }
        let accessibilityState: InPageURLPermissionState = hasAccessibilityPermission ? .granted : .needsConsent

        VStack(alignment: .leading, spacing: 10) {
            Text("Step 1: Compatible browsers")
                .font(.recorderCaption2Bold)
                .foregroundColor(.recorderPrimary)

            if privateModeAXCompatibleTargets.isEmpty {
                Text("No compatible browsers detected.")
                    .font(.recorderMeta)
                    .foregroundColor(.recorderMuted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(privateModeAXCompatibleTargets.enumerated()), id: \.element.bundleID) { index, target in
                        privateModeAXCompatibleBrowserRow(
                            target: target,
                            accessibilityState: accessibilityState
                        )
                        if index < privateModeAXCompatibleTargets.count - 1 {
                            Divider().overlay(Color.recorderBorder)
                        }
                    }
                }
            }

            Divider().overlay(Color.recorderBorder)

            Text("Step 2: Grant Additional Permissions for these browsers")
                .font(.recorderCaption2Bold)
                .foregroundColor(.recorderPrimary)

            if privateModeAutomationTargets.isEmpty {
                if isRefreshingPrivateModeAutomationTargets {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Scanning for browsers that require mode-based private detection...")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                    }
                } else {
                    Text("No installed browsers currently require `mode`-based private detection.")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(privateModeAutomationTargets.enumerated()), id: \.element.bundleID) { index, target in
                        privateModeAutomationPermissionRow(target: target)
                        if index < privateModeAutomationTargets.count - 1 {
                            Divider().overlay(Color.recorderBorder)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button(action: {
                    Task { await refreshPrivateModeAutomationTargets(force: true) }
                }) {
                    HStack(spacing: 6) {
                        if isRefreshingPrivateModeAutomationTargets {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            RecorderSymbol("arrow.clockwise", size: 10)
                        }
                        Text(isRefreshingPrivateModeAutomationTargets ? "Refreshing..." : "Refresh Browser List")
                            .font(.recorderCaption2)
                    }
                    .foregroundColor(.recorderInk2)
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingPrivateModeAutomationTargets)
            }

            if hasDeniedTargets || hasNeedsConsentTargets {
                Text(hasDeniedTargets ? "One or more browsers are currently denied." : "At least one browser still needs Allow.")
                    .font(.recorderCaption2)
                    .foregroundColor(hasDeniedTargets ? .recorderDanger : .recorderWarning)
            }
        }
    }

    @ViewBuilder
    func privateModeAXCompatibleBrowserRow(
        target: PrivateModeAutomationTarget,
        accessibilityState: InPageURLPermissionState
    ) -> some View {
        HStack(spacing: 12) {
            Group {
                if let icon = inPageURLIconByBundleID[target.bundleID] {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 20, height: 20)
                } else {
                    RecorderSymbol("globe", size: 12)
                        .foregroundColor(.recorderSecondary)
                        .frame(width: 20, height: 20)
                }
            }

            Text(target.displayName)
                .font(.recorderCalloutMedium)
                .foregroundColor(.recorderPrimary)

            Spacer()

            inPageURLPermissionBadge(for: accessibilityState)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onAppear {
            scheduleInPageURLIconLoad(bundleID: target.bundleID, appURL: target.appURL)
        }
    }

    @ViewBuilder
    func privateModeAutomationPermissionRow(target: PrivateModeAutomationTarget) -> some View {
        let permissionState = privateModeAutomationPermissionStateByBundleID[target.bundleID]
        let isRunning = privateModeAutomationRunningBundleIDs.contains(target.bundleID)
        let isGranted = permissionState == .granted
        let buttonTitle = isGranted ? "Change" : (isRunning ? "Allow" : "Launch")
        let buttonBusyTitle = isRunning ? "Allowing..." : "Launching..."

        HStack(spacing: 12) {
            Group {
                if let icon = inPageURLIconByBundleID[target.bundleID] {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 20, height: 20)
                } else {
                    RecorderSymbol("globe", size: 12)
                        .foregroundColor(.recorderSecondary)
                        .frame(width: 20, height: 20)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(target.displayName)
                    .font(.recorderCalloutMedium)
                    .foregroundColor(.recorderPrimary)
            }

            Spacer()

            inPageURLPermissionBadge(for: permissionState)

            Button(action: {
                if isGranted || permissionState == .denied {
                    openAutomationSettings()
                    recordPrivateWindowRedactionMetric(
                        action: isGranted ? "change_permission_open_settings" : "denied_permission_open_settings",
                        browserBundleID: target.bundleID,
                        permissionState: permissionState
                    )
                    return
                }

                Task {
                    if isRunning {
                        await requestPrivateModeAutomationPermission(for: target)
                    } else {
                        await launchPrivateModeAutomationTarget(target)
                    }
                }
            }) {
                if privateModeAutomationBusyBundleIDs.contains(target.bundleID) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(buttonBusyTitle)
                    }
                } else {
                    Text(buttonTitle)
                }
            }
            .buttonStyle(RecorderButtonStyle(.primary, size: .sm))
            .disabled(privateModeAutomationBusyBundleIDs.contains(target.bundleID))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onAppear {
            scheduleInPageURLIconLoad(bundleID: target.bundleID, appURL: target.appURL)
        }
    }
}
