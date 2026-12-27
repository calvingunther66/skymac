import RecorderShared
import SwiftUI

// The three steps for collecting links, shown under its switch.

extension SettingsView {
    var inPageURLSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("1. Allow automation, one app at a time").font(.callout.weight(.semibold))
            if !hasAccessibilityPermission {
                HStack {
                    SettingNote("Accessibility is needed to tell which window is which.")
                    Spacer(minLength: 12)
                    Button("Allow Accessibility") { requestAccessibilityPermission() }
                    Button("Open System Settings") { openAccessibilitySettings() }
                }
            }
            if inPageURLTargets.isEmpty && unsupportedInPageURLTargets.isEmpty {
                SettingNote(isRefreshingInPageURLTargets ? "Looking for browsers…" : "No supported Safari or Chromium browsers found on this Mac.")
            } else {
                ForEach(inPageURLTargets, id: \.bundleID) { inPageURLPermissionRow(target: $0) }
                ForEach(unsupportedInPageURLTargets, id: \.bundleID) { unsupportedInPageURLTargetRow(target: $0) }
            }
            Button(isRefreshingInPageURLTargets ? "Refreshing…" : "Refresh Browser List") {
                Task { await refreshInPageURLTargets(force: true) }
            }
            .disabled(isRefreshingInPageURLTargets)

            Text("2. Turn on JavaScript from Apple Events").font(.callout.weight(.semibold))
            InPageURLInstructionsDisclosure(title: "Safari", isExpanded: $isSafariInPageInstructionsExpanded) {
                Text("1. Open Safari.")
                Text("2. If the Develop menu is missing, enable it in Safari Settings > Advanced.")
                Text("3. Open Develop > Developer Settings...")
                InPageURLInstructionAssetView(
                    assetName: "SafariInPageURLMenu", fileName: "safari_instructions_1.png", logName: "safari in-page URL menu instructions")
                Text("4. In the Developer tab, turn on Allow JavaScript from Apple Events.")
                InPageURLInstructionAssetView(
                    assetName: "SafariInPageURLToggle", fileName: "safari_instructions_2.png", logName: "safari in-page URL toggle instructions")
                Text("5. When Safari shows the warning dialog, click Allow.")
                InPageURLInstructionAssetView(
                    assetName: "SafariInPageURLAllow", fileName: "safari_instructions_3.png", logName: "safari in-page URL allow instructions")
                InPageURLSecurityWarning(showSafariSpecificLine: true)
            }
            InPageURLInstructionsDisclosure(title: "Chrome, Arc, Edge, Brave and Chromium", isExpanded: $isChromeInPageInstructionsExpanded) {
                if inPageURLTargets.contains(where: { $0.bundleID == "com.vivaldi.Vivaldi" }) {
                    Text("In Vivaldi, enable Settings > Privacy and Security > Apple Events > Allow JavaScript from Apple Events.")
                }
                Text("For Chrome, Arc, Edge, Brave, Chromium, Opera, Comet, Dia, and Thorium, open View > Developer > Allow JavaScript from Apple Events.")
                InPageURLInstructionAssetView(
                    assetName: "InPageURLInstructions", fileName: "safari_instructions.png", logName: "chromium in-page URL instructions")
                InPageURLSecurityWarning(showSafariSpecificLine: false)
            }

            Text("3. Test").font(.callout.weight(.semibold))
            let granted = inPageURLTargets.filter { inPageURLPermissionStateByBundleID[$0.bundleID] == .granted }
            SettingNote("Browsers open \(Self.inPageURLTestURLString). Web apps stay on their page and only check that its address can be read.")
            if granted.isEmpty {
                SettingNote("Nothing is allowed yet. Do step 1 first.")
            } else {
                inPageURLVerificationSection(
                    title: "Browsers", subtitle: nil, targets: granted.filter { !Self.isInPageURLChromiumWebAppBundleID($0.bundleID) })
                inPageURLVerificationSection(
                    title: "Chrome Apps", subtitle: "They use their browser’s JavaScript setting.",
                    targets: granted.filter { Self.isInPageURLChromiumWebAppBundleID($0.bundleID) })
            }
            if let summary = inPageURLVerificationSummary { SettingNote(summary) }
        }
        .task {
            await checkPermissions()
            await refreshInPageURLTargets()
        }
    }

    @ViewBuilder
    func inPageURLVerificationSection(title: String, subtitle: String?, targets: [InPageURLBrowserTarget]) -> some View {
        if !targets.isEmpty {
            Text(title).font(.callout)
            if let subtitle { SettingNote(subtitle) }
            ForEach(targets) { inPageURLVerificationRow(for: $0) }
        }
    }

    func inPageURLVerificationRow(for target: InPageURLBrowserTarget) -> some View {
        let isTesting = inPageURLVerificationBusyBundleIDs.contains(target.bundleID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                browserIcon(target.bundleID, appURL: target.appURL)
                Text(target.displayName)
                Spacer(minLength: 12)
                Button(isTesting ? "Testing…" : "Test") {
                    Log.info(
                        "[InPageURL][SettingsTest][\(target.bundleID)] button_clicked displayName=\(target.displayName) busy=\(isTesting)",
                        category: .ui)
                    Task { await runInPageURLVerification(for: target) }
                }
                .disabled(isTesting)
                .accessibilityLabel("Test \(target.displayName)")
            }
            if let state = inPageURLVerificationByBundleID[target.bundleID] { SettingNote(inPageURLVerificationDescription(state)) }
        }
    }

    func inPageURLPermissionRow(target: InPageURLBrowserTarget) -> some View {
        let state = inPageURLPermissionStateByBundleID[target.bundleID]
        let isRunning = inPageURLRunningBundleIDs.contains(target.bundleID)
        let isGranted = state == .granted
        let isBusy = inPageURLBusyBundleIDs.contains(target.bundleID)
        let title = isBusy ? (isRunning ? "Allowing…" : "Launching…") : isGranted ? "Change" : isRunning ? "Allow" : "Launch"

        return HStack(spacing: 8) {
            browserIcon(target.bundleID, appURL: target.appURL)
            Text(target.displayName)
            Spacer(minLength: 12)
            SettingNote(inPageURLPermissionDescription(for: state))
            Button(title) {
                if isGranted {
                    openAutomationSettings()
                    recordInPageURLMetric(
                        type: .inPageURLPermissionProbe,
                        payload: ["bundleID": target.bundleID, "action": "change_open_settings", "status": "Granted"])
                    return
                }
                Task {
                    if isRunning {
                        await requestInPageURLPermission(for: target)
                    } else {
                        await launchInPageURLTarget(target)
                    }
                }
            }
            .disabled(isBusy || (!isGranted && !hasAccessibilityPermission))
            .accessibilityLabel("\(title) \(target.displayName)")
        }
    }

    func unsupportedInPageURLTargetRow(target: UnsupportedInPageURLTarget) -> some View {
        HStack(spacing: 8) {
            browserIcon(target.bundleID, appURL: target.appURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.displayName).foregroundStyle(.secondary)
                SettingNote(target.reason)
            }
            Spacer(minLength: 12)
            SettingNote("Not supported")
        }
    }

    func browserIcon(_ bundleID: String, appURL: URL?) -> some View {
        Group {
            if let icon = inPageURLIconByBundleID[bundleID] {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "globe")
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
        .onAppear { scheduleInPageURLIconLoad(bundleID: bundleID, appURL: appURL) }
    }
}
