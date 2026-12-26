import Foundation
import RecorderShared
import ServiceManagement

/// The recorder was an app of its own, Retrace. This takes over what someone set there, once.
/// The history itself is used where it is.
enum EarlierRecorder {
    static let id = "io.retrace.app"
    private static let doneKey = "adoptedEarlierRecorder"

    static func adopt(into defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }
        guard let old = defaults.persistentDomain(forName: id) else { return }
        for (key, value) in settings(from: old) where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        // The recorder ran from login on, so skymac does.
        if old["launchAtLogin"] as? Bool == true, SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() } catch {
                Log.error("[EarlierRecorder] skymac will not open at login: \(error)", category: .app)
            }
        }
        // macOS may want to ask the person about the key. Then it stays until they do something that needs it.
        Task.detached(priority: .utility) { OpenRouterCredentialsManager.adoptEarlierKey() }
    }

    /// Its settings under skymac's names, without what belonged to that app alone.
    static func settings(from old: [String: Any]) -> [String: Any] {
        let left = [
            "SU", "NS", "Retrace", "com.apple.", "milestone", "retraceColorTheme", "retraceDebugTheme", "retraceFontStyle",
            // What macOS allowed that app, and its crashes and updates.
            "inPageURLPermission", "onboardingAutomation", "crashRecovery", "cachedAppcast",
        ]
        let leftWhole: Set = [
            "showDockIcon", "showMenuBarIcon", "showMenuBarCaptureFeedback", "isRelaunching", "quitConfirmationPreference",
            "unexpectedRecordingStopState", "restartDebuggingActiveSession",
        ]
        var new: [String: Any] = [:]
        for (key, value) in old {
            if leftWhole.contains(key) || left.contains(where: key.hasPrefix) { continue }
            if key == "customRetraceDBLocation" {
                new["customHistoryLocation"] = value
            } else if key.hasPrefix("retrace") {
                new["recorder" + key.dropFirst("retrace".count)] = value
            } else {
                new[key] = value
            }
        }
        return new
    }
}
