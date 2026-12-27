import RecorderCore
import RecorderShared
import ServiceManagement

enum CumulativeScreenTimeTracker {
    static func reconciledCumulativeDuration(
        storedCumulativeDuration: TimeInterval,
        incrementalDuration: TimeInterval,
        liveDatabaseDuration: TimeInterval
    ) -> TimeInterval {
        let sanitizedStoredDuration = max(0, storedCumulativeDuration)
        let sanitizedIncrementalDuration = max(0, incrementalDuration)
        let sanitizedLiveDatabaseDuration = max(0, liveDatabaseDuration)

        return max(
            sanitizedStoredDuration + sanitizedIncrementalDuration,
            sanitizedLiveDatabaseDuration
        )
    }
}

/// The one-time reminder to open skymac at login, once 5 hours have been recorded. The hours are counted in the
/// defaults, so that they survive a history that is moved or started again.
@MainActor
enum LaunchOnLoginReminder {
    static let capturedHoursThreshold: TimeInterval = 5 * 60 * 60

    private static let dismissedKey = "launchOnLoginReminderDismissed"
    private static let launchAtLoginKey = "launchAtLogin"
    private static let secondsKey = "recorderCumulativeScreenTimeSeconds"
    private static let countedUntilKey = "recorderLastCountedTimestamp"

    static func isDue(_ coordinator: AppCoordinator) async -> Bool {
        guard !settingsStore.bool(forKey: dismissedKey), !settingsStore.bool(forKey: launchAtLoginKey),
            SMAppService.mainApp.status != .enabled
        else { return false }
        await count(coordinator)
        return settingsStore.double(forKey: secondsKey) >= capturedHoursThreshold
    }

    static func enable() {
        do {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            settingsStore.set(true, forKey: launchAtLoginKey)
            dismiss()
        } catch {
            Log.error("[LaunchOnLoginReminder] Failed to enable launch at login: \(error)", category: .ui)
        }
    }

    /// For good.
    static func dismiss() { settingsStore.set(true, forKey: dismissedKey) }

    /// Adds what was recorded since the last count.
    private static func count(_ coordinator: AppCoordinator) async {
        do {
            let stored = settingsStore.double(forKey: secondsKey)
            let live = try await coordinator.getTotalCapturedDuration()
            let until = settingsStore.double(forKey: countedUntilKey)
            let new = until > 0 ? try await coordinator.getCapturedDurationAfter(date: Date(timeIntervalSince1970: until)) : live
            let total = CumulativeScreenTimeTracker.reconciledCumulativeDuration(
                storedCumulativeDuration: stored, incrementalDuration: new, liveDatabaseDuration: live)
            if total > stored { settingsStore.set(total, forKey: secondsKey) }
            settingsStore.set(Date().timeIntervalSince1970, forKey: countedUntilKey)
        } catch {
            Log.error("[LaunchOnLoginReminder] Failed to count the hours recorded: \(error)", category: .ui)
        }
    }
}
