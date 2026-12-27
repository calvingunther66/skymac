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

public struct SettingsView: View {
    enum ManagedShortcutKind: Hashable {
        case timeline
        case dashboard
        case recording
        case systemMonitor
        case comment
    }

    struct StorageEstimateRange: Equatable {
        let lowGB: Double
        let highGB: Double

        var midpointGB: Double {
            (lowGB + highGB) / 2.0
        }
    }

    enum StorageEstimateDeltaDirection: Equatable {
        case increase
        case decrease
    }

    // MARK: - Properties

    let onboardingManager = OnboardingManager()
    @StateObject var shellViewModel: SettingsShellViewModel

    // MARK: - Initialization

    /// skymac's window has the sidebar and chooses the tab. A change of these moves to it.
    let requestedTab: SettingsTab?
    let requestedTargetID: String?

    public init(initialTab: SettingsTab? = nil, initialScrollTargetID: String? = nil) {
        (requestedTab, requestedTargetID) = (initialTab, initialScrollTargetID)
        _shellViewModel = StateObject(
            wrappedValue: SettingsShellViewModel(
                initialTab: initialTab,
                initialScrollTargetID: initialScrollTargetID
            )
        )
    }

    @State var isConfirmingPageReset = false
    @State var isConfirmingMasterKeyReset = false
    @State var hasLoadedTags = false
    @State var tagsProblem: String?
    @AppStorage(ReversibleOCRScrambler.secretScrubberEnabledDefaultsKey, store: UserDefaults(suiteName: ReversibleOCRScrambler.settingsSuiteName))
    var scrubsSecrets = false

    // MARK: General Settings
    @AppStorage("launchAtLogin", store: settingsStore) var launchAtLogin = SettingsDefaults.launchAtLogin
    @AppStorage("theme", store: settingsStore) var theme: ThemePreference = SettingsDefaults.theme
    @AppStorage("timelineColoredBorders", store: settingsStore) var timelineColoredBorders: Bool = SettingsDefaults.timelineColoredBorders
    @AppStorage("scrubbingAnimationDuration", store: settingsStore) var scrubbingAnimationDuration: Double = SettingsDefaults.scrubbingAnimationDuration
    @AppStorage("scrollSensitivity", store: settingsStore) var scrollSensitivity: Double = SettingsDefaults.scrollSensitivity
    @AppStorage("timelineScrollOrientation", store: settingsStore) var timelineScrollOrientation: TimelineScrollOrientation = SettingsDefaults.timelineScrollOrientation
    @AppStorage("dashboardAppUsageViewMode", store: settingsStore) var dashboardAppUsageViewMode: String = SettingsDefaults.dashboardAppUsageViewMode

    // Font style - tracked as @State to trigger view refresh on change
    @State var fontStyle: RecorderFontStyle = RecorderFont.currentStyle

    // Keyboard shortcuts
    @State var timelineShortcut = SettingsShortcutKey(from: .defaultTimeline)
    @State var dashboardShortcut = SettingsShortcutKey(from: .defaultDashboard)
    @State var recordingShortcut = SettingsShortcutKey(from: .defaultRecording)
    @State var isRecordingTimelineShortcut = false
    @State var isRecordingDashboardShortcut = false
    @State var isRecordingRecordingShortcut = false
    @State var systemMonitorShortcut = SettingsShortcutKey(from: .defaultSystemMonitor)
    @State var isRecordingSystemMonitorShortcut = false
    @State var commentShortcut = SettingsShortcutKey(from: .defaultCommentCapture)
    @State var isRecordingCommentShortcut = false
    @State var shortcutError: String? = nil
    @State var recordingTimeoutTask: Task<Void, Never>? = nil

    // MARK: Capture Settings
    @AppStorage("pauseReminderDelayMinutes", store: settingsStore) var pauseReminderDelayMinutes: Double = SettingsDefaults.pauseReminderDelayMinutes
    @AppStorage("captureIntervalSeconds", store: settingsStore) var captureIntervalSeconds: Double = SettingsDefaults.captureIntervalSeconds
    @AppStorage("captureMousePosition", store: settingsStore) var captureMousePosition: Bool = SettingsDefaults.captureMousePosition
    @AppStorage("videoQuality", store: settingsStore) var videoQuality: Double = SettingsDefaults.videoQuality
    @AppStorage("deleteDuplicateFrames", store: settingsStore) var deleteDuplicateFrames: Bool = SettingsDefaults.deleteDuplicateFrames
    @AppStorage("deduplicationThreshold", store: settingsStore) var deduplicationThreshold: Double = SettingsDefaults.deduplicationThreshold
    @AppStorage("keepFramesOnMouseMovement", store: settingsStore) var keepFramesOnMouseMovement = SettingsDefaults.keepFramesOnMouseMovement
    @AppStorage("captureOnWindowChange", store: settingsStore) var captureOnWindowChange: Bool = SettingsDefaults.captureOnWindowChange
    @AppStorage("captureOnMouseClick", store: settingsStore) var captureOnMouseClick: Bool = SettingsDefaults.captureOnMouseClick
    @AppStorage("inputEventLoggingEnabled", store: settingsStore) var inputEventLoggingEnabled: Bool = SettingsDefaults.inputEventLoggingEnabled
    @AppStorage("collectInPageURLsExperimental", store: settingsStore) var collectInPageURLsExperimental: Bool = SettingsDefaults.collectInPageURLsExperimental
    @AppStorage("inPageURLPermissionCache", store: settingsStore) var inPageURLPermissionCacheRaw = ""
    @State var lastNonZeroCaptureIntervalSeconds = SettingsDefaults.captureIntervalSeconds
    @State var isProgrammaticCaptureIntervalChange = false
    @State var isProgrammaticWindowChangeCaptureToggleChange = false
    @State var lastObservedStorageEstimateRange: StorageEstimateRange?
    @State var storageEstimateDeltaDirection: StorageEstimateDeltaDirection?

    // MARK: Storage Settings
    @AppStorage("retentionDays", store: settingsStore) var retentionDays: Int = SettingsDefaults.retentionDays
    @State var retentionSettingChanged = false
    @State var retentionChangeProgress: CGFloat = 0  // Progress for auto-dismiss animation (0 to 1)
    @State var retentionChangeTimer: Timer?
    @State var showRetentionConfirmation = false
    @State var pendingRetentionDays: Int?
    @State var previewRetentionDays: Int?  // Visual preview while selecting
    @AppStorage("maxStorageGB", store: settingsStore) var maxStorageGB: Double = SettingsDefaults.maxStorageGB
    @AppStorage("useRewindData", store: settingsStore) var useRewindData: Bool = SettingsDefaults.useRewindData
    @State var rewindCutoffDateSelection: Date = Calendar.current.startOfDay(
        for: ServiceContainer.rewindCutoffDate(in: settingsStore)
    )
    @State var isRefreshingRewindCutoff = false
    @State var settingsToastMessage: String?
    @State var settingsToastVisible = false
    @State var settingsToastIsError = false
    @State var settingsToastDismissTask: Task<Void, Never>?
    @State var rewindCutoffRefreshTask: Task<Void, Never>?

    // Database location settings
    @AppStorage("customHistoryLocation", store: settingsStore) var customHistoryLocation: String?
    @AppStorage("customRewindDBLocation", store: settingsStore) var customRewindDBLocation: String?
    @State var rewindDBLocationChanged = false

    // Track the skymac DB path the app was launched with (to know if restart is needed)
    @State var launchedWithRecorderDBPath: String?
    @State var launchedPathInitialized = false

    // MARK: Privacy Settings
    @AppStorage("excludedApps", store: settingsStore) var excludedAppsString = SettingsDefaults.excludedApps
    @AppStorage("excludePrivateWindows", store: settingsStore) var excludePrivateWindows = SettingsDefaults.excludePrivateWindows
    @AppStorage("enableCustomPatternWindowRedaction", store: settingsStore) var enableCustomPatternWindowRedaction = SettingsDefaults.enableCustomPatternWindowRedaction
    @AppStorage("redactWindowTitlePatterns", store: settingsStore) var redactWindowTitlePatternsRaw = SettingsDefaults.redactWindowTitlePatterns
    @AppStorage("redactBrowserURLPatterns", store: settingsStore) var redactBrowserURLPatternsRaw = SettingsDefaults.redactBrowserURLPatterns
    @AppStorage("phraseLevelRedactionPhrases", store: settingsStore) var phraseLevelRedactionPhrasesRaw = SettingsDefaults.phraseLevelRedactionPhrases
    @State var phraseLevelRedactionInput = ""
    @State var phraseLevelRedactionEnabled = SettingsDefaults.phraseLevelRedactionEnabled
    @State var phraseLevelRedactionToggleInitialized = false
    @State var hasMasterKeyInKeychain = false
    @State var pendingMasterKeyFeature: MasterKeyProtectedFeature?
    @State var masterKeySetupSession: MasterKeySetupSession?
    @State var isCreatingMasterKey = false
    @State var animateMasterKeyCreatedState = false

    // Computed property to manage excluded apps as array
    var excludedApps: [ExcludedAppInfo] {
        get {
            PrivacySettingsViewModel.decodeExcludedApps(from: excludedAppsString)
        }
        set {
            excludedAppsString = PrivacySettingsViewModel.encodeExcludedApps(newValue)
        }
    }

    // MARK: Developer Settings
    @AppStorage("showFrameIDs", store: settingsStore) var showFrameIDs = SettingsDefaults.showFrameIDs
    @AppStorage("enableFrameIDSearch", store: settingsStore) var enableFrameIDSearch = SettingsDefaults.enableFrameIDSearch
    @AppStorage("showVideoControls", store: settingsStore) var showVideoControls = SettingsDefaults.showVideoControls

    // MARK: OCR Power Settings
    @AppStorage("ocrEnabled", store: settingsStore) var ocrEnabled = SettingsDefaults.ocrEnabled
    @AppStorage("ocrOnlyWhenPluggedIn", store: settingsStore) var ocrOnlyWhenPluggedIn = SettingsDefaults.ocrOnlyWhenPluggedIn
    @AppStorage("ocrPauseInLowPowerMode", store: settingsStore) var ocrPauseInLowPowerMode = SettingsDefaults.ocrPauseInLowPowerMode
    @AppStorage("ocrProcessingLevel", store: settingsStore) var ocrProcessingLevel = SettingsDefaults.ocrProcessingLevel
    @AppStorage("ocrAppFilterMode", store: settingsStore) var ocrAppFilterMode: OCRAppFilterMode = SettingsDefaults.ocrAppFilterMode
    @AppStorage("ocrFilteredApps", store: settingsStore) var ocrFilteredAppsString = SettingsDefaults.ocrFilteredApps
    @AppStorage("autoMaxOCR", store: settingsStore) var autoMaxOCR = SettingsDefaults.autoMaxOCR
    @State var excludedAppsPopoverShown = false
    @State var installedAppsForExcludedRedaction: [(bundleID: String, name: String)] = []
    @State var otherAppsForExcludedRedaction: [(bundleID: String, name: String)] = []
    @State var ocrFilteredAppsPopoverShown = false
    @State var installedAppsForOCR: [(bundleID: String, name: String)] = []
    @State var currentPowerSource: PowerStateMonitor.PowerSource = .unknown
    @State var isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled

    // MARK: Tag Management
    @State var tagsForSettings: [Tag] = []
    @State var tagSegmentCounts: [TagID: Int] = [:]
    @State var tagColorsForSettings: [TagID: Color] = [:]
    @State var tagToDelete: Tag? = nil
    @State var showTagDeleteConfirmation = false
    @State var newTagName: String = ""
    @State var newTagColor: Color = TagColorStore.suggestedColor(for: "")
    @State var isCreatingTag = false
    @State var tagCreationError: String? = nil

    // Check if skymac database location is accessible
    var recorderDBAccessible: Bool {
        let path = customHistoryLocation ?? AppPaths.defaultStorageRoot
        return FileManager.default.fileExists(atPath: path)
    }

    // Resolve Rewind folder path from custom setting (supports legacy file-path values)
    var rewindFolderPath: String {
        guard let customPath = customRewindDBLocation else {
            return AppPaths.defaultRewindStorageRoot
        }
        return Self.normalizeRewindFolderPath(customPath)
    }

    // Check if Rewind database folder is accessible
    var rewindDBAccessible: Bool {
        let dbPath = "\(rewindFolderPath)/db-enc.sqlite3"
        return FileManager.default.fileExists(atPath: dbPath)
    }

    var hasCustomRewindCutoffDate: Bool {
        Calendar.current.startOfDay(for: rewindCutoffDateSelection)
            != Calendar.current.startOfDay(for: SettingsDefaults.rewindCutoffDate)
    }

    var defaultRewindCutoffDateDescription: String {
        SettingsDefaults.rewindCutoffDate.formatted(date: .long, time: .omitted)
    }

    var customRewindCutoffWarningText: String {
        let formattedCutoff = rewindCutoffDateSelection.formatted(date: .abbreviated, time: .omitted)
        return "When Rewind data is enabled, any native skymac data before \(formattedCutoff) will not be available."
    }

    // Permission states
    @State var hasScreenRecordingPermission = false
    @State var hasAccessibilityPermission = false
    @State var hasListenEventAccess = false
    @State var isProgrammaticMouseClickCaptureToggleChange = false
    @State var isProgrammaticInputEventLoggingToggleChange = false
    @State var inPageURLTargets: [InPageURLBrowserTarget] = []
    @State var inPageURLPermissionStateByBundleID: [String: InPageURLPermissionState] = [:]
    @State var inPageURLBusyBundleIDs: Set<String> = []
    @State var inPageURLRunningBundleIDs: Set<String> = []
    @State var inPageURLIconByBundleID: [String: NSImage] = [:]
    @State var inPageURLIconLoadTasksByBundleID: [String: Task<Void, Never>] = [:]
    @State var inPageURLVerificationByBundleID: [String: InPageURLVerificationState] = [:]
    @State var inPageURLVerificationBusyBundleIDs: Set<String> = []
    @State var isRefreshingInPageURLTargets = false
    @State var inPageURLVerificationSummary: String? = nil
    @State var isSafariInPageInstructionsExpanded = false
    @State var isChromeInPageInstructionsExpanded = false
    @State var unsupportedInPageURLTargets: [UnsupportedInPageURLTarget] = []
    @State var privateModeAXCompatibleTargets: [PrivateModeAutomationTarget] = []
    @State var privateModeAutomationTargets: [PrivateModeAutomationTarget] = []
    @State var privateModeAutomationPermissionStateByBundleID: [String: InPageURLPermissionState] = [:]
    @State var privateModeAutomationBusyBundleIDs: Set<String> = []
    @State var privateModeAutomationRunningBundleIDs: Set<String> = []
    @State var isRefreshingPrivateModeAutomationTargets = false

    // Quick delete state
    @State var quickDeleteConfirmation: QuickDeleteOption? = nil
    @State var deletingOption: QuickDeleteOption? = nil
    @State var isDeleting = false

    // Danger zone confirmation states
    @State var showingResetConfirmation = false
    @State var showingDeleteConfirmation = false

    // Database schema display
    @State var showingDatabaseSchema = false
    @State var databaseSchemaText: String = ""

    // App coordinator for deletion operations
    @EnvironmentObject var coordinatorWrapper: AppCoordinatorWrapper


    // MARK: - Body

    // The rows that links lead to. Their ids are also in `SettingsCatalog`.
    static let pauseReminderIntervalTargetID = "settings.pauseReminderInterval"
    static let timelineScrollOrientationTargetID = "settings.timelineScrollOrientation"
    static let powerOCRCardTargetID = "settings.powerOCRCard"
    static let powerOCRPriorityTargetID = "settings.powerOCRPriority"
    static let inPageURLPermissionProbeQueue = DispatchQueue(
        label: "skymac.recorder.settings.inPageURLPermissionProbe",
        qos: .utility,
        attributes: .concurrent
    )
    nonisolated static let inPageURLKnownBrowserBundleIDs: [String] = AppInfo.supportedBrowserBundleIDOrder
    nonisolated static let inPageURLUnsupportedBundleIDs: [String] = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxbeta",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "com.duckduckgo.macos.browser",
        "com.sigmaos.sigmaos.macos",
        "com.openai.atlas",
        "app.zen-browser.zen",
    ]
    nonisolated static let inPageURLChromiumHostBundleIDPrefixes: [String] = AppInfo.chromiumHostBrowserBundleIDPrefixes
    static let inPageURLTestURLString = "https://en.wikipedia.org/wiki/Cat"
    static let inPageURLNoMatchingWindowToken = "__NO_MATCHING_WINDOW__"
    nonisolated static let privateModeAutomationFallbackBundleIDs: [String] = [
        "com.vivaldi.Vivaldi",
        "com.sigmaos.sigmaos.macos",
    ]
    nonisolated static let privateModeAXCompatibleBrowserBundleIDs: [String] = [
        "com.apple.Safari",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "org.chromium.Chromium",
        "org.mozilla.firefox",
        "org.mozilla.firefoxbeta",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "com.operasoftware.Opera",
        "company.thebrowser.Browser",
        "ai.perplexity.comet",
        "company.thebrowser.dia",
        "com.duckduckgo.macos.browser",
        "com.nicklockwood.Thorium",
    ]

    nonisolated static var privateModeAutomationRequiredBundleIDs: [String] {
        privateModeAutomationFallbackBundleIDs
    }

    nonisolated static var privateModeAXCompatibleBundleIDs: [String] {
        privateModeAXCompatibleBrowserBundleIDs
    }

    func persistShortcutChange(_ kind: ManagedShortcutKind) {
        Task { await saveShortcut(kind) }
    }

    public var body: some View {
        let _ = UIDiagnostics.render("SettingsView.body")
        SettingsScroll(
            shellViewModel.selectedTab.pageTitle, target: shellViewModel.pendingScrollTargetID,
            arrived: { shellViewModel.pendingScrollTargetID = nil }
        ) {
            page
            if let reset = resetPrompt {
                Button("Reset This Page…") { isConfirmingPageReset = true }
                    .confirmationDialog("Reset \(shellViewModel.selectedTab.pageTitle) to its defaults?", isPresented: $isConfirmingPageReset) {
                        Button("Reset", role: .destructive, action: resetPage)
                    } message: {
                        Text(reset)
                    }
            }
        }
        // A new page starts at the top.
        .id(shellViewModel.selectedTab)
        .onAppear {
            // Capture the skymac DB path the app was launched with (only once)
            if !launchedPathInitialized {
                launchedWithRecorderDBPath = customHistoryLocation
                launchedPathInitialized = true
            }

            initializeProtectedFeatureStateIfNeeded()

            // What the reminder to start at login reads, as macOS has it.
            let systemLaunchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            if launchAtLogin != systemLaunchAtLoginEnabled {
                launchAtLogin = systemLaunchAtLoginEnabled
            }

            postSelectedTabNotification(shellViewModel.selectedTab)
        }
        .onDisappear {
            stopRecordingShortcuts()
            settingsToastDismissTask?.cancel()
            settingsToastDismissTask = nil
            rewindCutoffRefreshTask?.cancel()
            rewindCutoffRefreshTask = nil
            cancelAllInPageURLIconLoads()
        }
        .onChange(of: requestedTab) { _, tab in
            if let tab { shellViewModel.selectedTab = tab }
        }
        .onChange(of: requestedTargetID) { _, target in
            if let target { requestNavigation(to: target) }
        }
        .onChange(of: shellViewModel.selectedTab) { _, tab in postSelectedTabNotification(tab) }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsPower)) { _ in shellViewModel.selectedTab = .power }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsTags)) { _ in shellViewModel.selectedTab = .tags }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsAI)) { _ in shellViewModel.selectedTab = .ai }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsPauseReminderInterval)) { _ in
            requestNavigation(to: Self.pauseReminderIntervalTargetID)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsTimelineScrollOrientation)) { _ in
            requestNavigation(to: Self.timelineScrollOrientationTargetID)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsPowerOCRCard)) { _ in
            requestNavigation(to: Self.powerOCRCardTargetID)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsPowerOCRPriority)) { _ in
            requestNavigation(to: Self.powerOCRPriorityTargetID)
        }
        .alert(item: $pendingMasterKeyFeature) { feature in
            Alert(
                title: Text(feature.setupPromptTitle),
                message: Text(feature.setupPromptMessage),
                primaryButton: .default(Text(isCreatingMasterKey ? "Creating..." : "Create Master Key")) {
                    createMasterKeyForPendingFeature(feature)
                },
                secondaryButton: .cancel {
                    recordMasterKeyMetric(action: "cancel_prompt", source: feature.metricSource)
                }
            )
        }
        .sheet(item: $masterKeySetupSession) { session in
            masterKeySetupSheet(session)
                .interactiveDismissDisabled()
        }
        .overlay(alignment: .top) {
            if let message = settingsToastMessage {
                Label(message, systemImage: settingsToastIsError ? "exclamationmark.triangle" : "checkmark")
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color(nsColor: .separatorColor)))
                    .padding(.top, 12)
                    .opacity(settingsToastVisible ? 1 : 0)
            }
        }
    }

    func requestNavigation(to targetID: String) {
        shellViewModel.go(to: targetID)
    }

    func postSelectedTabNotification(_ tab: SettingsTab) {
        NotificationCenter.default.post(name: .settingsSelectedTabDidChange, object: nil, userInfo: ["tab": tab.rawValue])
    }

    var privateWindowRedactionBinding: Binding<Bool> {
        Binding(
            get: { excludePrivateWindows },
            set: { enabled in
                setPrivateWindowRedactionEnabled(enabled)
            }
        )
    }

    var phraseLevelRedactionBinding: Binding<Bool> {
        Binding(
            get: { phraseLevelRedactionEnabled },
            set: { enabled in
                setPhraseLevelRedactionEnabled(enabled)
            }
        )
    }
}
