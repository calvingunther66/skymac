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
    var inPageURLCollectionCard: some View {
        ModernSettingsCard(title: "In-Page URLs", icon: "link.badge.plus") {
            VStack(alignment: .leading, spacing: 16) {
                ModernToggleRow(
                    title: "Collect in-page URLs",
                    subtitle: "Collect visible links from browser pages using AppleScript automation.",
                    isOn: $collectInPageURLsExperimental,
                    badge: "Experimental"
                )
                .onChange(of: collectInPageURLsExperimental) { enabled in
                    recordInPageURLMetric(
                        type: .inPageURLCollectionToggle,
                        payload: ["enabled": enabled]
                    )
                    if enabled {
                        Task {
                            await checkPermissions()
                            await refreshInPageURLTargets()
                        }
                    } else {
                        inPageURLVerificationByBundleID = [:]
                        inPageURLVerificationBusyBundleIDs = []
                        inPageURLVerificationSummary = nil
                    }
                }

                if collectInPageURLsExperimental {
                    Divider().overlay(Color.recorderBorder)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Step 1: Grant automation access one app at a time")
                            .font(.recorderCalloutMedium)
                            .foregroundColor(.recorderPrimary)

                        if !hasAccessibilityPermission {
                            HStack(spacing: 8) {
                                RecorderSymbol("exclamationmark.triangle.fill", size: 12)
                                    .foregroundColor(.recorderWarning)
                                Text("Accessibility is required for stable browser/window context.")
                                    .font(.recorderMeta)
                                    .foregroundColor(.recorderMuted)
                            }

                            ModernPermissionRow(
                                label: "Accessibility",
                                status: .notDetermined,
                                enableAction: { requestAccessibilityPermission() },
                                openSettingsAction: { openAccessibilitySettings() }
                            )
                        }

                        if inPageURLTargets.isEmpty && unsupportedInPageURLTargets.isEmpty {
                            if isRefreshingInPageURLTargets {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Scanning installed Safari/Chromium browsers...")
                                        .font(.recorderMeta)
                                        .foregroundColor(.recorderMuted)
                                }
                            } else {
                                Text("No supported Safari/Chromium browsers found on this Mac.")
                                    .font(.recorderMeta)
                                    .foregroundColor(.recorderMuted)
                            }
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(inPageURLTargets.enumerated()), id: \.element.bundleID) { index, target in
                                    inPageURLPermissionRow(target: target)
                                    if index < inPageURLTargets.count - 1 || !unsupportedInPageURLTargets.isEmpty {
                                        Divider().overlay(Color.recorderBorder)
                                    }
                                }
                                ForEach(Array(unsupportedInPageURLTargets.enumerated()), id: \.element.bundleID) { index, target in
                                    unsupportedInPageURLTargetRow(target: target)
                                    if index < unsupportedInPageURLTargets.count - 1 {
                                        Divider().overlay(Color.recorderBorder)
                                    }
                                }
                            }
                            .background(Color.recorderSurfaceSunken)
                            .overlay(
                                RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                                    .stroke(Color.recorderBorder, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: .radiusMd, style: .continuous))
                        }

                        HStack {
                            Spacer()
                            Button(action: {
                                Task { await refreshInPageURLTargets(force: true) }
                            }) {
                                HStack(spacing: 6) {
                                    if isRefreshingInPageURLTargets {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        RecorderSymbol("arrow.clockwise", size: 10)
                                    }
                                    Text(isRefreshingInPageURLTargets ? "Refreshing..." : "Refresh Browser List")
                                        .font(.recorderCaption2)
                                }
                                .foregroundColor(.recorderInk2)
                            }
                            .buttonStyle(.plain)
                            .disabled(isRefreshingInPageURLTargets)
                        }
                    }

                    Divider().overlay(Color.recorderBorder)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Step 2: Enable JavaScript from Apple Events")
                            .font(.recorderCalloutMedium)
                            .foregroundColor(.recorderPrimary)
                        Text("Expand the browser you want setup instructions for.")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)

                        VStack(spacing: 10) {
                            InPageURLInstructionsDisclosure(
                                title: "Safari Instructions",
                                isExpanded: $isSafariInPageInstructionsExpanded
                            ) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("1. Open Safari.")
                                    Text("2. If the Develop menu is missing, enable it in Safari Settings > Advanced.")
                                    Text("3. Open Develop > Developer Settings...")

                                    InPageURLInstructionAssetView(
                                        assetName: "SafariInPageURLMenu",
                                        fileName: "safari_instructions_1.png",
                                        logName: "safari in-page URL menu instructions"
                                    )

                                    Text("4. In the Developer tab, turn on Allow JavaScript from Apple Events.")

                                    InPageURLInstructionAssetView(
                                        assetName: "SafariInPageURLToggle",
                                        fileName: "safari_instructions_2.png",
                                        logName: "safari in-page URL toggle instructions"
                                    )

                                    Text("5. When Safari shows the warning dialog, click Allow.")

                                    InPageURLInstructionAssetView(
                                        assetName: "SafariInPageURLAllow",
                                        fileName: "safari_instructions_3.png",
                                        logName: "safari in-page URL allow instructions"
                                    )
                                }
                                .font(.recorderMeta)
                                .foregroundColor(.recorderInk2)

                                InPageURLSecurityWarning(showSafariSpecificLine: true)
                            }

                            InPageURLInstructionsDisclosure(
                                title: "Chrome / Arc / Edge / Brave / Chromium Instructions",
                                isExpanded: $isChromeInPageInstructionsExpanded
                            ) {
                                VStack(alignment: .leading, spacing: 10) {
                                    if inPageURLTargets.contains(where: { $0.bundleID == "com.vivaldi.Vivaldi" }) {
                                        Text("In Vivaldi, enable Settings > Privacy and Security > Apple Events > Allow JavaScript from Apple Events.")
                                            .font(.recorderMeta)
                                            .foregroundColor(.recorderInk2)
                                    }

                                    Text("For Chrome, Arc, Edge, Brave, Chromium, Opera, Comet, Dia, and Thorium, open View > Developer > Allow JavaScript from Apple Events.")
                                        .font(.recorderMeta)
                                        .foregroundColor(.recorderInk2)

                                    InPageURLInstructionAssetView(
                                        assetName: "InPageURLInstructions",
                                        fileName: "safari_instructions.png",
                                        logName: "chromium in-page URL instructions"
                                    )
                                }

                                InPageURLSecurityWarning(showSafariSpecificLine: false)
                            }
                        }
                        .padding(.top, 4)
                    }

                    Divider().overlay(Color.recorderBorder)

                    VStack(alignment: .leading, spacing: 8) {
                        let grantedTargets = inPageURLTargets.filter {
                            inPageURLPermissionStateByBundleID[$0.bundleID] == .granted
                        }
                        let browserTargets = grantedTargets.filter { !Self.isInPageURLChromiumWebAppBundleID($0.bundleID) }
                        let chromeAppTargets = grantedTargets.filter { Self.isInPageURLChromiumWebAppBundleID($0.bundleID) }

                        Text("Step 3: Test granted browsers and Chrome apps")
                            .font(.recorderCalloutMedium)
                            .foregroundColor(.recorderPrimary)
                        Text("Test URL: \(Self.inPageURLTestURLString)")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)
                        Text("Standard browsers open the test page. PWAs stay on their current page and only verify that a URL can be scraped.")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)

                        if grantedTargets.isEmpty {
                            Text("No granted automation permissions found yet. Complete Step 1 first.")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                if !browserTargets.isEmpty {
                                    inPageURLVerificationSection(
                                        title: "Browsers",
                                        subtitle: nil,
                                        targets: browserTargets
                                    )
                                }

                                if !chromeAppTargets.isEmpty {
                                    inPageURLVerificationSection(
                                        title: "Chrome Apps",
                                        subtitle: "These inherit the host browser's JavaScript from Apple Events setting.",
                                        targets: chromeAppTargets
                                    )
                                }
                            }
                        }

                        if let summary = inPageURLVerificationSummary {
                            Text(summary)
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }
                    }
                }
            }
        }
        .task(id: collectInPageURLsExperimental) {
            guard collectInPageURLsExperimental else { return }
            await checkPermissions()
            await refreshInPageURLTargets()
        }
    }

    @ViewBuilder
    func inPageURLVerificationSection(
        title: String,
        subtitle: String?,
        targets: [InPageURLBrowserTarget]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.recorderCaption2Bold)
                .foregroundColor(.recorderPrimary)

            if let subtitle {
                Text(subtitle)
                    .font(.recorderMeta)
                    .foregroundColor(.recorderMuted)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(targets) { target in
                    inPageURLVerificationRow(for: target)
                }
            }
        }
    }

    @ViewBuilder
    func inPageURLVerificationRow(for target: InPageURLBrowserTarget) -> some View {
        let isTesting = inPageURLVerificationBusyBundleIDs.contains(target.bundleID)
        let verificationState = inPageURLVerificationByBundleID[target.bundleID]

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Group {
                    if let icon = inPageURLIconByBundleID[target.bundleID] {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 16, height: 16)
                    } else {
                        RecorderSymbol("globe", size: 12)
                            .foregroundColor(.recorderSecondary)
                            .frame(width: 16, height: 16)
                    }
                }

                Text(target.displayName)
                    .font(.recorderCaptionMedium)
                    .foregroundColor(.recorderPrimary)

                Spacer()

                Button(action: {
                    Log.info(
                        "[InPageURL][SettingsTest][\(target.bundleID)] button_clicked displayName=\(target.displayName) busy=\(isTesting)",
                        category: .ui
                    )
                    Task { await runInPageURLVerification(for: target) }
                }) {
                    HStack(spacing: 8) {
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            RecorderSymbol("checkmark.circle", size: 12)
                        }
                        Text(isTesting ? "Testing..." : "Test")
                    }
                }
                .buttonStyle(RecorderButtonStyle(.primary, size: .sm))
                .disabled(isTesting)
            }

            if let verificationState {
                HStack(spacing: 8) {
                    switch verificationState {
                    case .pending:
                        ProgressView()
                            .controlSize(.small)
                    case .success:
                        RecorderSymbol("checkmark.circle.fill", size: 12)
                            .foregroundColor(.recorderSuccess)
                    case .warning:
                        RecorderSymbol("exclamationmark.triangle.fill", size: 12)
                            .foregroundColor(.recorderWarning)
                    case .failed:
                        RecorderSymbol("xmark.circle.fill", size: 12)
                            .foregroundColor(.recorderDanger)
                    }
                    Text(inPageURLVerificationDescription(verificationState))
                        .font(.recorderMeta)
                        .foregroundColor(.recorderInk2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.recorderSurfaceSunken)
        .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
        .onAppear {
            scheduleInPageURLIconLoad(bundleID: target.bundleID, appURL: target.appURL)
        }
    }

    @ViewBuilder
    func inPageURLPermissionRow(target: InPageURLBrowserTarget) -> some View {
        let permissionState = inPageURLPermissionStateByBundleID[target.bundleID]
        let isRunning = inPageURLRunningBundleIDs.contains(target.bundleID)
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

            Text(target.displayName)
                .font(.recorderCalloutMedium)
                .foregroundColor(.recorderPrimary)

            Spacer()

            inPageURLPermissionBadge(for: permissionState)

            Button(action: {
                if isGranted {
                    openAutomationSettings()
                    recordInPageURLMetric(
                        type: .inPageURLPermissionProbe,
                        payload: [
                            "bundleID": target.bundleID,
                            "action": "change_open_settings",
                            "status": "Granted"
                        ]
                    )
                    return
                }
                Task {
                    if isRunning {
                        await requestInPageURLPermission(for: target)
                    } else {
                        await launchInPageURLTarget(target)
                    }
                }
            }) {
                if inPageURLBusyBundleIDs.contains(target.bundleID) {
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
            .disabled(
                inPageURLBusyBundleIDs.contains(target.bundleID) ||
                (!isGranted && !hasAccessibilityPermission)
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onAppear {
            scheduleInPageURLIconLoad(bundleID: target.bundleID, appURL: target.appURL)
        }
    }

    @ViewBuilder
    func unsupportedInPageURLTargetRow(target: UnsupportedInPageURLTarget) -> some View {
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
                    .foregroundColor(.recorderInk2)
                Text(target.reason)
                    .font(.recorderMeta)
                    .foregroundColor(.recorderMuted)
            }

            Spacer()

            Text("Does Not Support")
                .font(.recorderCaption2Bold)
                .foregroundColor(.recorderInk2)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.recorderSurfaceSunken)
                .clipShape(Capsule(style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .opacity(0.85)
        .onAppear {
            scheduleInPageURLIconLoad(bundleID: target.bundleID, appURL: target.appURL)
        }
    }

    @ViewBuilder
    func inPageURLPermissionBadge(for state: InPageURLPermissionState?) -> some View {
        let text = inPageURLPermissionDescription(for: state)
        let tone: RecorderBadgeTone = {
            switch state {
            case .granted?: return .good
            case .denied?: return .critical
            case .needsConsent?: return .warning
            case .unavailable(_)?, nil: return .neutral
            }
        }()
        RecorderBadge(text, tone: tone)
    }
}
