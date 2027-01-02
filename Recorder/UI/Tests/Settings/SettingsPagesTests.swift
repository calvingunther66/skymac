import RecorderShared
import XCTest
@testable import Recorder

@MainActor
final class SettingsPagesTests: XCTestCase {
    private var recorderFolder: URL {
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardized
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: recorderFolder.appending(path: path), encoding: .utf8)
    }

    /// Each key, what Settings shows when nothing is stored, and what its reader then does. The reader's side is read
    /// from its source, because running it would read the person's own settings.
    func testEveryDefaultIsItsReadersDefault() throws {
        let table: [(key: String, shown: AnyHashable, expected: AnyHashable, reader: String, line: String)] = [
            ("captureOnWindowChange", SettingsDefaults.captureOnWindowChange, true, "Core/ServiceContainer.swift", #""captureOnWindowChange") as? Bool ?? true"#),
            ("captureOnMouseClick", SettingsDefaults.captureOnMouseClick, false, "Core/ServiceContainer.swift", #""captureOnMouseClick") as? Bool ?? false"#),
            ("captureIntervalSeconds", SettingsDefaults.captureIntervalSeconds, 2.0, "Core/ServiceContainer.swift", #""captureIntervalSeconds") as? Double ?? 2.0"#),
            ("inputEventLoggingEnabled", SettingsDefaults.inputEventLoggingEnabled, false, "Core/ServiceContainer.swift", #""inputEventLoggingEnabled") as? Bool ?? false"#),
            ("captureMousePosition", SettingsDefaults.captureMousePosition, true, "UI/Views/FullscreenTimeline/SimpleTimelineView.swift", #"private var captureMousePosition = true"#),
            ("keepFramesOnMouseMovement", SettingsDefaults.keepFramesOnMouseMovement, true, "Core/ServiceContainer.swift", #""keepFramesOnMouseMovement") as? Bool ?? true"#),
            ("videoQuality", SettingsDefaults.videoQuality, 0.5, "Shared/Protocols/StorageProtocol.swift", #""videoQuality") as? Double ?? 0.5"#),
            ("deleteDuplicateFrames", SettingsDefaults.deleteDuplicateFrames, true, "Core/ServiceContainer.swift", #""deleteDuplicateFrames") as? Bool ?? true"#),
            ("deduplicationThreshold", SettingsDefaults.deduplicationThreshold, CaptureConfig.defaultDeduplicationThreshold, "Core/ServiceContainer.swift", #""deduplicationThreshold") as? Double ?? CaptureConfig.defaultDeduplicationThreshold"#),
            ("pauseReminderDelayMinutes", SettingsDefaults.pauseReminderDelayMinutes, 30.0, "UI/Components/PauseReminderManager.swift", #"return 30 * 60"#),
            ("collectInPageURLsExperimental", SettingsDefaults.collectInPageURLsExperimental, false, "UI/ViewModels/SimpleTimelineViewModel.swift", #"bool(forKey: inPageURLCollectionExperimentalKey)"#),
            ("excludedApps", SettingsDefaults.excludedApps, "", "Core/ServiceContainer.swift", #"if let excludedAppsString = defaults.string(forKey: "excludedApps")"#),
            ("excludePrivateWindows", SettingsDefaults.excludePrivateWindows, false, "Core/ServiceContainer.swift", #""excludePrivateWindows") as? Bool ?? false"#),
            ("enableCustomPatternWindowRedaction", SettingsDefaults.enableCustomPatternWindowRedaction, true, "Core/ServiceContainer.swift", #""enableCustomPatternWindowRedaction") as? Bool ?? true"#),
            ("redactWindowTitlePatterns", SettingsDefaults.redactWindowTitlePatterns, "", "Core/ServiceContainer.swift", #"parseRedactionPatterns(defaults.string(forKey: "redactWindowTitlePatterns"))"#),
            ("redactBrowserURLPatterns", SettingsDefaults.redactBrowserURLPatterns, "", "Core/ServiceContainer.swift", #"parseRedactionPatterns(defaults.string(forKey: "redactBrowserURLPatterns"))"#),
            ("secretScrubberEnabled", false, false, "Processing/FrameProcessingQueue.swift", #"defaults.bool(forKey: ReversibleOCRScrambler.secretScrubberEnabledDefaultsKey)"#),
            ("phraseLevelRedactionEnabled", SettingsDefaults.phraseLevelRedactionEnabled, false, "Core/AppCoordinator.swift", #"object(forKey: Self.phraseLevelRedactionEnabledKey) as? Bool ?? false"#),
            ("phraseLevelRedactionPhrases", SettingsDefaults.phraseLevelRedactionPhrases, "[]", "Processing/FrameProcessingQueue.swift", #"phraseRedactionPhrasesDefaultsKey = "phraseLevelRedactionPhrases""#),
            ("retentionDays", SettingsDefaults.retentionDays, 0, "Core/ServiceContainer.swift", #""retentionDays") as? Int ?? 0"#),
            ("useRewindData", SettingsDefaults.useRewindData, false, "Core/ServiceContainer.swift", #"defaults.bool(forKey: "useRewindData")"#),
            ("ocrEnabled", SettingsDefaults.ocrEnabled, true, "Core/AppCoordinator.swift", #""ocrEnabled") as? Bool ?? true"#),
            ("ocrOnlyWhenPluggedIn", SettingsDefaults.ocrOnlyWhenPluggedIn, false, "Core/AppCoordinator.swift", #"bool(forKey: "ocrOnlyWhenPluggedIn")"#),
            ("ocrPauseInLowPowerMode", SettingsDefaults.ocrPauseInLowPowerMode, false, "Core/AppCoordinator.swift", #"bool(forKey: "ocrPauseInLowPowerMode")"#),
            ("ocrProcessingLevel", SettingsDefaults.ocrProcessingLevel, 3, "Core/AppCoordinator.swift", #""ocrProcessingLevel") as? NSNumber)?.intValue ?? 3"#),
            ("autoMaxOCR", SettingsDefaults.autoMaxOCR, false, "Core/AppCoordinator.swift", #"bool(forKey: "autoMaxOCR")"#),
            ("ocrAppFilterMode", SettingsDefaults.ocrAppFilterMode.rawValue, "all", "Core/AppCoordinator.swift", #""ocrAppFilterMode") ?? "all""#),
            ("ocrFilteredApps", SettingsDefaults.ocrFilteredApps, "", "Core/AppCoordinator.swift", #""ocrFilteredApps") ?? """#),
            ("openRouterSelectedModel", OpenRouterConfig.default.model, "anthropic/claude-3.5-sonnet", "UI/ViewModels/SearchViewModel.swift", #"return "anthropic/claude-3.5-sonnet""#),
            ("openRouterMaxContextFrames", OpenRouterConfig.default.maxContextFrames, 25, "UI/ViewModels/SearchViewModel.swift", #"maxFrames > 0 ? maxFrames : 25"#),
            ("openRouterTemperature", OpenRouterConfig.default.temperature, 0.2, "UI/ViewModels/SearchViewModel.swift", #""openRouterTemperature") as? Double) ?? 0.2"#),
            ("semanticIndexingEnabled", false, false, "Processing/SemanticIndexer.swift", #"bool(forKey: OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey)"#),
            (DescriptionProvider.defaultsKey, DescriptionProvider.openRouter.rawValue, "openRouter", "Shared/DescriptionProvider.swift", #"flatMap(DescriptionProvider.init(rawValue:)) ?? .openRouter"#),
            (DescriptionProvider.appleAwayOnlyKey, true, true, "Shared/DescriptionProvider.swift", #"object(forKey: appleAwayOnlyKey) as? Bool ?? true"#),
            (DescriptionProvider.appleBudgetKey, DescriptionProvider.usualAppleBudget, 20, "Shared/DescriptionProvider.swift", #"appleBudgets.contains(stored) ? stored : usualAppleBudget"#),
            ("openRouterIndexingModel", OpenRouterCredentialsManager.defaultIndexingModel, "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free", "Processing/SemanticIndexer.swift", #"return OpenRouterCredentialsManager.defaultIndexingModel"#),
            ("theme", SettingsDefaults.theme.rawValue, "Auto", "UI/Components/AppTheme.swift", #"default: NSApp.appearance = nil"#),
            ("recorderFontStyle", SettingsDefaults.fontStyle.rawValue, "sans", "UI/Components/AppTheme.swift", #"return .sans"#),
            ("dashboardAppUsageViewMode", SettingsDefaults.dashboardAppUsageViewMode, "list", "UI/Views/Pages/ScreenHistoryHost.swift", #"private var viewMode = "list""#),
            ("timelineColoredBorders", SettingsDefaults.timelineColoredBorders, false, "UI/Views/FullscreenTimeline/TimelineTapeView.swift", #"bool(forKey: "timelineColoredBorders")"#),
            ("scrubbingAnimationDuration", SettingsDefaults.scrubbingAnimationDuration, 0.10, "UI/Views/FullscreenTimeline/TimelineTapeView.swift", #"private var scrubbingAnimationDuration: Double = 0.10"#),
            ("scrollSensitivity", SettingsDefaults.scrollSensitivity, 0.50, "UI/ViewModels/SimpleTimelineViewModel.swift", #"store.double(forKey: "scrollSensitivity") : 0.50"#),
            ("timelineScrollOrientation", SettingsDefaults.timelineScrollOrientation.rawValue, "horizontal", "UI/Views/FullscreenTimeline/TimelineWindowController.swift", #""timelineScrollOrientation") ?? "horizontal""#),
            ("showVideoControls", SettingsDefaults.showVideoControls, false, "UI/ViewModels/SimpleTimelineViewModel.swift", #"bool(forKey: "showVideoControls")"#),
            ("showFrameIDs", SettingsDefaults.showFrameIDs, false, "UI/ViewModels/SimpleTimelineViewModel.swift", #"bool(forKey: "showFrameIDs")"#),
            ("enableFrameIDSearch", SettingsDefaults.enableFrameIDSearch, false, "UI/ViewModels/SimpleTimelineViewModel.swift", #"bool(forKey: "enableFrameIDSearch")"#),
        ]
        XCTAssertEqual(Set(table.map(\.key)).count, table.count)
        for row in table {
            XCTAssertEqual(row.shown, row.expected, row.key)
            XCTAssertTrue(try source(row.reader).contains(row.line), "\(row.key): \(row.reader) no longer has \(row.line)")
        }
    }

    func testEveryRowIsFoundByItsLabel() {
        XCTAssertEqual(Set(SettingsCatalog.rows.map(\.id)).count, SettingsCatalog.rows.count)
        for row in SettingsCatalog.rows {
            XCTAssertTrue(SettingsCatalog.rows(matching: row.label).contains { $0.id == row.id }, row.label)
        }
    }

    func testTheOldWordsStillFindRows() {
        let old = [
            "capture on window change", "log input events", "capture mouse position", "deduplication", "pause reminder", "in-page urls",
            "excluded apps", "incognito", "redact on keyword", "scrub secrets", "quick delete", "retention policy", "rewind cutoff",
            "database folder", "ocr priority", "only when plugged in", "create tag", "api key", "visual indexing", "dark mode",
            "scroll orientation", "show video controls", "database schema", "reset all", "delete all data", "frame rate", "export", "apps not recorded", "sensitive text",
            "searchable text", "manual phrases", "ocr redaction", "pictures sent with a question", "system monitor", "open dashboard",
        ]
        for words in old { XCTAssertFalse(SettingsCatalog.rows(matching: words).isEmpty, words) }
    }

    /// A key that macOS refused skymac can only be unlocked by pressing Test.
    func testARefusedKeyCanStillBeTested() {
        func page(hasStoredKey: Bool = false, refused: Bool = false) -> AIPage {
            AIPage(
                keyInput: .constant(""), hasStoredKey: hasStoredKey, keyWasRefused: refused, modelChoice: .constant(""),
                customModel: .constant(""), contextFrames: .constant(25), temperature: .constant(0), describes: .constant(true),
                usualIndexingModel: "", indexingChoice: .constant(""), customIndexingModel: .constant(""))
        }
        XCTAssertFalse(page().canTest)
        XCTAssertTrue(page(refused: true).canTest)
        XCTAssertTrue(page(hasStoredKey: true).canTest)
    }

    func testEveryRowIsOnAPage() throws {
        let folder = recorderFolder.appending(path: "UI/Views/Settings/Pages")
        let pages = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        // These are written by their names.
        let named = [
            SettingsView.pauseReminderIntervalTargetID: "pauseReminderIntervalTargetID",
            SettingsView.timelineScrollOrientationTargetID: "timelineScrollOrientationTargetID",
            SettingsView.powerOCRCardTargetID: "powerOCRCardTargetID",
            SettingsView.powerOCRPriorityTargetID: "powerOCRPriorityTargetID",
        ]
        for row in SettingsCatalog.rows {
            XCTAssertTrue(pages.contains(named[row.id] ?? "\"\(row.id)\""), row.id)
        }
    }

    func testEveryRouteTargetIsARowOfItsTab() {
        var routes: [RecorderRoute] = []
        let observers = RecorderRoute.observe { route, _ in routes.append(route) }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        for name: Notification.Name in [
            .openSettingsPauseReminderInterval, .openSettingsPowerOCRCard, .openSettingsPowerOCRPriority, .openSettingsTimelineScrollOrientation,
        ] {
            NotificationCenter.default.post(name: name, object: nil)
        }

        let targets = routes.compactMap { route -> (SettingsTab, String)? in
            if case .settings(let tab, let target?) = route { (tab, target) } else { nil }
        }
        XCTAssertEqual(targets.count, 4)
        for (tab, target) in targets { XCTAssertEqual(SettingsCatalog.tab(of: target), tab, target) }
    }
}
