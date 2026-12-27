import Foundation
import RecorderCore
import RecorderRestart
import RecorderShared

// The crash and recovery reports that skymac leaves, and what the person has already seen of them. The banners of
// the old dashboard showed these; Now's "Needs you" is their place.

enum DashboardCrashReportSource: String, Equatable {
    case watchdogAutoQuit = "watchdog_auto_quit"
    case macOSDiagnosticReport = "macos_diagnostic_report"
}

struct DashboardCrashReportSummary: Equatable {
    let source: DashboardCrashReportSource
    let fileName: String
    let fileURL: URL
    let capturedAt: Date

    var acknowledgmentIdentifier: String {
        "\(source.rawValue):\(fileURL.resolvingSymlinksInPath().path)"
    }
}

struct WALFailureCrashReportSummary: Equatable {
    let fileName: String
    let fileURL: URL
    let capturedAt: Date
}

struct StorageHealthBannerState: Equatable {
    enum Severity: String {
        case warning
        case critical
    }

    let severity: Severity
    let availableGB: Double
    let shouldStop: Bool

    var signature: String {
        "\(severity.rawValue)|\(shouldStop)"
    }

    var messageText: String {
        let availableText = String(format: "%.2f", availableGB)

        if shouldStop {
            return "Recording stopped because storage is critically low (\(availableText) GB free). Free up disk space before restarting capture."
        }

        switch severity {
        case .warning:
            return "Storage is running low (\(availableText) GB free). Free space soon to avoid interrupted recording."
        case .critical:
            return "Storage is critically low (\(availableText) GB free). Recording may stop soon if space is not freed."
        }
    }
}

extension DashboardViewModel {
    nonisolated private static var recentCrashReportWindow: TimeInterval { 7 * 24 * 60 * 60 }
    nonisolated private static var walFailureCrashRecentWindow: TimeInterval { 7 * 24 * 60 * 60 }
    nonisolated private static var diagnosticCrashReportDirectories: [String] {
        [
            NSString(string: "~/Library/Logs/DiagnosticReports").expandingTildeInPath,
            "/Library/Logs/DiagnosticReports"
        ]
    }

    nonisolated static func loadRecentCrashReport(
        fileManager: FileManager = .default,
        crashReportDirectory: String = EmergencyDiagnostics.crashReportDirectory,
        diagnosticReportDirectories: [String] = DashboardViewModel.diagnosticCrashReportDirectories,
        now: Date = Date(),
        acknowledgedReportIdentifiers: Set<String> = [],
        acknowledgedBeforeDate: Date? = nil
    ) -> DashboardCrashReportSummary? {
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .creationDateKey
        ]

        let emergencyDirectoryURL = URL(fileURLWithPath: crashReportDirectory, isDirectory: true)
        let emergencyReports = loadEmergencyCrashReports(
            fileManager: fileManager,
            directoryURL: emergencyDirectoryURL,
            resourceKeys: resourceKeys,
            now: now
        )
        let diagnosticReports = diagnosticReportDirectories.flatMap { directory in
            loadDiagnosticCrashReports(
                fileManager: fileManager,
                directoryURL: URL(fileURLWithPath: directory, isDirectory: true),
                resourceKeys: resourceKeys,
                now: now
            )
        }

        return (emergencyReports + diagnosticReports)
            .sorted { $0.capturedAt > $1.capturedAt }
            .first {
                !isCrashReportAcknowledged(
                    $0,
                    acknowledgedIdentifiers: acknowledgedReportIdentifiers,
                    acknowledgedBeforeDate: acknowledgedBeforeDate
                )
            }
    }

    nonisolated private static func loadEmergencyCrashReports(
        fileManager: FileManager,
        directoryURL: URL,
        resourceKeys: Set<URLResourceKey>,
        now: Date
    ) -> [DashboardCrashReportSummary] {
        guard let fileURLs = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let prefix = "skymac-emergency-watchdog_auto_quit-"

        return fileURLs.compactMap { fileURL -> DashboardCrashReportSummary? in
            let fileName = fileURL.lastPathComponent
            guard fileName.hasPrefix(prefix), fileURL.pathExtension == "txt" else {
                return nil
            }

            let resourceValues = try? fileURL.resourceValues(forKeys: resourceKeys)
            if resourceValues?.isRegularFile == false {
                return nil
            }

            let capturedAt = resourceValues?.contentModificationDate
                ?? resourceValues?.creationDate
                ?? parseWatchdogCrashTimestamp(from: fileName)
                ?? .distantPast

            guard now.timeIntervalSince(capturedAt) <= recentCrashReportWindow else {
                return nil
            }

            return DashboardCrashReportSummary(
                source: .watchdogAutoQuit,
                fileName: fileName,
                fileURL: fileURL,
                capturedAt: capturedAt
            )
        }
    }

    nonisolated private static func loadDiagnosticCrashReports(
        fileManager: FileManager,
        directoryURL: URL,
        resourceKeys: Set<URLResourceKey>,
        now: Date
    ) -> [DashboardCrashReportSummary] {
        guard let fileURLs = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return fileURLs.compactMap { fileURL -> DashboardCrashReportSummary? in
            let fileName = fileURL.lastPathComponent
            guard isDiagnosticCrashReportFileName(fileName) else {
                return nil
            }

            let resourceValues = try? fileURL.resourceValues(forKeys: resourceKeys)
            if resourceValues?.isRegularFile == false {
                return nil
            }

            let capturedAt = resourceValues?.contentModificationDate
                ?? resourceValues?.creationDate
                ?? parseDiagnosticCrashTimestamp(from: fileName)
                ?? .distantPast

            guard now.timeIntervalSince(capturedAt) <= recentCrashReportWindow else {
                return nil
            }

            return DashboardCrashReportSummary(
                source: .macOSDiagnosticReport,
                fileName: fileName,
                fileURL: fileURL,
                capturedAt: capturedAt
            )
        }
    }

    nonisolated static func loadRecentWALFailureCrash(
        fileManager: FileManager = .default,
        crashReportDirectory: String = EmergencyDiagnostics.crashReportDirectory,
        now: Date = Date(),
        acknowledgedFileNames: Set<String> = [],
        acknowledgedBeforeDate: Date? = nil
    ) -> WALFailureCrashReportSummary? {
        let reports = loadRecentWALFailureCrashReports(
            fileManager: fileManager,
            crashReportDirectory: crashReportDirectory,
            now: now
        )
        return reports.first { report in
            if let acknowledgedBeforeDate, report.capturedAt <= acknowledgedBeforeDate {
                return false
            }
            return !acknowledgedFileNames.contains(report.fileName)
        }
    }

    nonisolated private static func loadRecentWALFailureCrashReports(
        fileManager: FileManager = .default,
        crashReportDirectory: String = EmergencyDiagnostics.crashReportDirectory,
        now: Date = Date()
    ) -> [WALFailureCrashReportSummary] {
        let directoryURL = URL(fileURLWithPath: crashReportDirectory, isDirectory: true)
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .creationDateKey
        ]

        guard let fileURLs = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let prefix = "skymac-emergency-wal_unavailable-"

        let reports = fileURLs.compactMap { fileURL -> WALFailureCrashReportSummary? in
            let fileName = fileURL.lastPathComponent
            guard fileName.hasPrefix(prefix), fileURL.pathExtension == "txt" else {
                return nil
            }

            let resourceValues = try? fileURL.resourceValues(forKeys: resourceKeys)
            if resourceValues?.isRegularFile == false {
                return nil
            }

            let capturedAt = resourceValues?.contentModificationDate
                ?? resourceValues?.creationDate
                ?? parseWALFailureTimestamp(from: fileName)
                ?? .distantPast

            guard now.timeIntervalSince(capturedAt) <= walFailureCrashRecentWindow else {
                return nil
            }

            return WALFailureCrashReportSummary(
                fileName: fileName,
                fileURL: fileURL,
                capturedAt: capturedAt
            )
        }
        .sorted { $0.capturedAt > $1.capturedAt }

        return reports
    }

    nonisolated private static func parseWatchdogCrashTimestamp(from fileName: String) -> Date? {
        let prefix = "skymac-emergency-watchdog_auto_quit-"
        let suffix = ".txt"

        guard fileName.hasPrefix(prefix), fileName.hasSuffix(suffix) else {
            return nil
        }

        let timestamp = String(fileName.dropFirst(prefix.count).dropLast(suffix.count))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.date(from: timestamp)
    }

    nonisolated private static func isDiagnosticCrashReportFileName(_ fileName: String) -> Bool {
        let normalized = fileName.lowercased()
        let pathExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        guard pathExtension == "ips" || pathExtension == "crash" else {
            return false
        }

        // The app's own reports go on with the date, those of its helpers with their name.
        return ["skymac-", "skymac_"].contains { normalized.hasPrefix($0) && normalized.dropFirst($0.count).first?.isNumber == true }
    }

    nonisolated private static func parseDiagnosticCrashTimestamp(from fileName: String) -> Date? {
        let baseName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent

        let timestamp: String
        if baseName.hasPrefix("Skymac-") {
            timestamp = String(baseName.dropFirst("Skymac-".count))
        } else if baseName.hasPrefix("Skymac_") {
            let remainder = String(baseName.dropFirst("Skymac_".count))
            guard let firstComponent = remainder.split(separator: "_").first else {
                return nil
            }
            timestamp = String(firstComponent)
        } else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: timestamp)
    }

    nonisolated private static func isCrashReportAcknowledged(
        _ report: DashboardCrashReportSummary,
        acknowledgedIdentifiers: Set<String>,
        acknowledgedBeforeDate: Date?
    ) -> Bool {
        if let acknowledgedBeforeDate, report.capturedAt <= acknowledgedBeforeDate {
            return true
        }

        return acknowledgedIdentifiers.contains(report.acknowledgmentIdentifier)
            || acknowledgedIdentifiers.contains(report.fileName)
    }

    nonisolated private static func parseWALFailureTimestamp(from fileName: String) -> Date? {
        let prefix = "skymac-emergency-wal_unavailable-"
        let suffix = ".txt"

        guard fileName.hasPrefix(prefix), fileName.hasSuffix(suffix) else {
            return nil
        }

        let timestamp = String(fileName.dropFirst(prefix.count).dropLast(suffix.count))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.date(from: timestamp)
    }

    // MARK: - Seen

    /// The newest crash that the person has not put away.
    nonisolated static func unseenCrashReport(in store: UserDefaults, now: Date = Date()) -> DashboardCrashReportSummary? {
        var seen = Set(store.stringArray(forKey: "acknowledgedCrashReportIDs") ?? [])
        seen.formUnion(store.stringArray(forKey: "acknowledgedWatchdogCrashReportFileNames") ?? [])
        if let one = store.string(forKey: "acknowledgedWatchdogCrashReportFileName") { seen.insert(one) }
        return loadRecentCrashReport(
            now: now, acknowledgedReportIdentifiers: seen, acknowledgedBeforeDate: date(store, "acknowledgedCrashReportCutoffTimestampMs"))
    }

    nonisolated static func putAway(_ report: DashboardCrashReportSummary, in store: UserDefaults) {
        var seen = Set(store.stringArray(forKey: "acknowledgedCrashReportIDs") ?? [])
        seen.insert(report.acknowledgmentIdentifier)
        store.set(seen.sorted(), forKey: "acknowledgedCrashReportIDs")
        keep(report.capturedAt, "acknowledgedCrashReportCutoffTimestampMs", in: store)
    }

    /// The newest failed recovery that the person has not put away.
    nonisolated static func unseenWALFailure(in store: UserDefaults, now: Date = Date()) -> WALFailureCrashReportSummary? {
        var seen = Set(store.stringArray(forKey: "acknowledgedWALFailureCrashReportFileNames") ?? [])
        if let one = store.string(forKey: "acknowledgedWALFailureCrashReportFileName") { seen.insert(one) }
        return loadRecentWALFailureCrash(
            now: now, acknowledgedFileNames: seen, acknowledgedBeforeDate: date(store, "acknowledgedWALFailureCrashReportCutoffTimestampMs"))
    }

    nonisolated static func putAway(_ report: WALFailureCrashReportSummary, in store: UserDefaults) {
        var seen = Set(store.stringArray(forKey: "acknowledgedWALFailureCrashReportFileNames") ?? [])
        seen.insert(report.fileName)
        store.set(seen.sorted(), forKey: "acknowledgedWALFailureCrashReportFileNames")
        keep(report.capturedAt, "acknowledgedWALFailureCrashReportCutoffTimestampMs", in: store)
    }

    nonisolated private static func date(_ store: UserDefaults, _ key: String) -> Date? {
        (store.object(forKey: key) as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }

    nonisolated private static func keep(_ date: Date, _ key: String, in store: UserDefaults) {
        let latest = max(Self.date(store, key) ?? .distantPast, date)
        store.set(Int64(latest.timeIntervalSince1970 * 1000), forKey: key)
        store.synchronize()
    }
}
