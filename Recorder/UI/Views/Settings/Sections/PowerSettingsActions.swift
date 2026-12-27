import RecorderCore
import RecorderShared
import SwiftUI

extension SettingsView {
    var ocrFilteredApps: [ExcludedAppInfo] {
        guard !ocrFilteredAppsString.isEmpty,
              let data = ocrFilteredAppsString.data(using: .utf8),
              let apps = try? JSONDecoder().decode([ExcludedAppInfo].self, from: data) else {
            return []
        }
        return apps
    }

    func loadOCRFilteredApps() {
        // Load apps from capture history (database) - these have the actual bundle IDs
        // that match what's recorded during screen capture
        Task {
            do {
                let bundleIDs = try await coordinatorWrapper.coordinator.getDistinctAppBundleIDs()
                let apps: [(bundleID: String, name: String)] = await Task.detached(
                    priority: .utility
                ) { () -> [(bundleID: String, name: String)] in
                    let resolvedApps = bundleIDs
                        .map { bundleID in
                            let name = AppNameResolver.shared.displayName(for: bundleID)
                            return (bundleID: bundleID, name: name)
                        }
                    return resolvedApps.sorted {
                        $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                }.value

                await MainActor.run {
                    installedAppsForOCR = apps
                }
            } catch {
                Log.error("[SettingsView] Failed to load apps for OCR filter: \(error)", category: .ui)
                // Fallback to installed apps if database query fails
                let installed = await Task.detached(priority: .utility) {
                    AppNameResolver.shared.getInstalledApps()
                }.value
                await MainActor.run {
                    installedAppsForOCR = installed.map { (bundleID: $0.bundleID, name: $0.name) }
                }
            }
        }
    }

    func removeOCRFilteredApp(_ app: ExcludedAppInfo) {
        var apps = ocrFilteredApps
        apps.removeAll { $0.bundleID == app.bundleID }
        saveOCRFilteredApps(apps)
        // If no apps left, reset to "all apps" mode
        if apps.isEmpty {
            ocrAppFilterMode = .allApps
        }
        notifyPowerSettingsChanged()
    }

    func toggleOCRFilteredApp(_ bundleID: String) {
        var apps = ocrFilteredApps
        if let index = apps.firstIndex(where: { $0.bundleID == bundleID }) {
            // Remove if already selected
            apps.remove(at: index)
            // If no apps left, reset to "all apps" mode
            if apps.isEmpty {
                ocrAppFilterMode = .allApps
            }
        } else {
            // Add the app
            let name = installedAppsForOCR.first(where: { $0.bundleID == bundleID })?.name ?? bundleID
            apps.append(ExcludedAppInfo(bundleID: bundleID, name: name, iconPath: nil))
            // If mode is "allApps", switch to exclude mode when first app is added
            if ocrAppFilterMode == .allApps {
                ocrAppFilterMode = .allExceptTheseApps
            }
        }
        saveOCRFilteredApps(apps)
        notifyPowerSettingsChanged()
    }

    func saveOCRFilteredApps(_ apps: [ExcludedAppInfo]) {
        if let data = try? JSONEncoder().encode(apps),
           let string = String(data: data, encoding: .utf8) {
            ocrFilteredAppsString = string
        } else {
            ocrFilteredAppsString = ""
        }
    }

    func updatePowerSourceStatus() {
        currentPowerSource = PowerStateMonitor.shared.getCurrentPowerSource()
        isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func notifyPowerSettingsChanged() {
        let snapshot = OCRPowerSettingsSnapshot(
            ocrEnabled: ocrEnabled,
            pauseOnBattery: ocrOnlyWhenPluggedIn,
            pauseOnLowPowerMode: ocrPauseInLowPowerMode,
            processingLevel: ocrProcessingLevel,
            appFilterModeRaw: ocrAppFilterMode.rawValue,
            filteredAppsJSON: ocrFilteredAppsString,
            autoMaxOCR: autoMaxOCR
        )

        NotificationCenter.default.post(name: OCRPowerSettingsNotification.didChange, object: snapshot)
    }

    func resetPowerSettings() {
        ocrEnabled = SettingsDefaults.ocrEnabled
        ocrOnlyWhenPluggedIn = SettingsDefaults.ocrOnlyWhenPluggedIn
        ocrPauseInLowPowerMode = SettingsDefaults.ocrPauseInLowPowerMode
        ocrProcessingLevel = SettingsDefaults.ocrProcessingLevel
        ocrAppFilterMode = SettingsDefaults.ocrAppFilterMode
        ocrFilteredAppsString = SettingsDefaults.ocrFilteredApps
        autoMaxOCR = SettingsDefaults.autoMaxOCR
        notifyPowerSettingsChanged()
    }
}
