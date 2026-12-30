import AppKit
import IOKit.ps
import RecorderCore
import RecorderDatabase
import RecorderRestart
import RecorderShared
import SQLCipher
import UniformTypeIdentifiers

/// Records the screen for as long as skymac runs, and opens the windows that show the history.
/// skymac's app delegate owns it. Only one program may write the history at a time.
@MainActor
public final class RecorderHost: NSObject {
    public enum State: Equatable {
        case starting
        case ready
        /// Nothing is recorded and the history has no windows. The words are for the person.
        case failed(String)
    }

    public static let shared = RecorderHost()
    /// Windows that close while the app quits save nothing more.
    private(set) static var isTerminating = false

    public private(set) var state = State.starting { didSet { onChange() } }
    /// The state, or whether it records, has changed.
    public var onChange: () -> Void = {}

    /// The pages of skymac's window read it too.
    private(set) var coordinatorWrapper: AppCoordinatorWrapper?
    private var control: RecordingControl?
    private var waiting: [() -> Void] = []
    private var lock: CInt = -1
    private var isShuttingDown = false

    private let settingsStore = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard
    private var sleepWakeObservers: [NSObjectProtocol] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var powerSettingsApplyTask: Task<Void, Never>?
    private var powerSettingsObserver: NSObjectProtocol?
    private var lowPowerModeObserver: NSObjectProtocol?
    private var pendingPowerSettingsSnapshot: OCRPowerSettingsSnapshot?
    private var wakeResumeTask: Task<Void, Never>?
    private var cancelledWakeResumeTask: Task<Void, Never>?
    private var screenUnlockObserver: NSObjectProtocol?
    private var lastKnownPowerSource: PowerStateMonitor.PowerSource?
    private var lastKnownLowPowerMode: Bool?
    private var isHandlingSystemSleep = false

    nonisolated private static let watchdogSleepSuspensionSeconds: TimeInterval = 12 * 60 * 60
    nonisolated private static let watchdogWakeGracePeriodSeconds: TimeInterval = 60
    /// Screen capture can fail for a few seconds after a wake.
    private static let wakeResumeAttemptDelays: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(10)]

    // MARK: - Life

    /// Opens the history and records, if recording was on when skymac last ran.
    public func start() async {
        EarlierRecorder.adopt()
        CrashSignalHandler.install()
        RecorderAppearance.applyStoredPreference()
        guard await takeLock() else {
            state = .failed("Another program is recording to the same history. Quit it, then open skymac again.")
            return
        }
        guard await checkStoragePathAvailable() else {
            state = .failed("The folder that holds the history can’t be reached.")
            return
        }
        CrashRecoveryManager.shared.armAtLaunch()
        MainThreadHangDetector.shared.start()
        do {
            let wrapper = AppCoordinatorWrapper()
            coordinatorWrapper = wrapper
            try await wrapper.initialize(autoStartRecording: false)
            configureWatchdog()
            MainThreadWatchdog.shared.start()

            let control = RecordingControl(coordinator: wrapper.coordinator)
            control.onChange = { [weak self] in self?.onChange() }
            self.control = control
            TimelineWindowController.shared.configure(coordinator: wrapper.coordinator)
            DashboardWindowController.shared.configure(coordinator: wrapper.coordinator)
            PauseReminderWindowController.shared.configure(coordinator: wrapper.coordinator)
            setupSleepWakeObservers()
            setupPowerSettingsObserver()
            ProcessCPUMonitor.shared.start()

            let wasRecording = AppCoordinator.shouldAutoStartRecording()
            let mayRecord = await handleMissingMasterKeyRedactionIfNeeded(
                coordinator: wrapper.coordinator, autoStartRequested: wasRecording)
            if wasRecording, mayRecord { await wrapper.autoStartRecordingIfNeeded() }
            await control.setup()

            DashboardViewModel.recordAppLaunch(coordinator: wrapper.coordinator)
            if let source = CrashRecoveryManager.shared.recoveryLaunchSource {
                DashboardViewModel.recordCrashAutoRestart(coordinator: wrapper.coordinator, source: source)
                if source == .watchdogAutoQuit { restartedAfterFreeze = Date() }
            }
            state = .ready
            let requests = waiting
            waiting = []
            for request in requests { request() }
        } catch {
            Log.error("[RecorderHost] Failed to start: \(error)", category: .app)
            state = .failed("The history could not be opened: \(error.localizedDescription)")
        }
    }

    /// True if a crash or a hang ended the last run, and not the person.
    nonisolated public static var isStartAfterCrash: Bool {
        CommandLine.arguments.contains(CrashRecoverySupport.crashRecoveryLaunchArgument)
    }

    /// Before the app quits. Ends within a few seconds, whatever happens.
    public func shutDown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        Self.isTerminating = true
        if state == .ready { TimelineWindowController.shared.saveStateForTermination() }
        await CrashRecoveryManager.shared.prepareForExpectedExit()
        guard state == .ready else { return }
        if await !ProcessCPUMonitor.finishes(within: .seconds(1), { await ProcessCPUMonitor.shared.stopAndFlush() }) {
            Log.warning("[RecorderHost] The system monitor's history was not saved in time", category: .app)
        }
        _ = await TimelineWindowController.shared.forceRecordSessionMetrics(timeoutMs: 350)
        HotkeyManager.shared.shutdown()
        // The lock goes with the process, so that no new skymac meets a half-dead one.
    }

    /// Any Retrace that is still about takes the same lock, so the two never write at once.
    private static let lockPath = "/tmp/io.retrace.app.instance.lock"

    private func takeLock() async -> Bool {
        // After a restart, the last skymac may need a moment to go.
        let result = await SingleInstanceLockRetrier.acquire(
            maxAttempts: 30, retryDelay: .milliseconds(100), existingDescriptor: lock
        ) { SingleInstanceLock.acquire(atPath: Self.lockPath, existingDescriptor: $0) }
        switch result {
        case .acquired(let descriptor, _):
            lock = descriptor
            return true
        case .failedHeldByAnotherProcess:
            return false
        case .failedError(let code, _):
            Log.error("[RecorderHost] The lock could not be taken: \(code)", category: .app)
            return false
        }
    }

    // MARK: - Recording

    public var isRecording: Bool { control?.isRecording ?? false }
    /// Recording is on, but nothing can be saved. It keeps trying.
    public var isInterrupted: Bool { control?.isInterrupted ?? false }
    /// Seconds until a pause ends.
    public var pauseRemaining: Int? { control?.timedPauseRemainingSeconds }
    /// They have started a recording before, so one that is off was paused or stopped by them.
    public var hasRecorded: Bool { control?.hasRecorded ?? false }
    /// Why old screens wait to be read, or nil. One look at the queue.
    public func oldScreensHold() async -> BackgroundWork.Hold? {
        let settings = OCRPowerSettingsSnapshot.fromDefaults(settingsStore)
        guard state == .ready, settings.ocrEnabled, let queue = await coordinatorWrapper?.coordinator.getQueueStatistics() else { return nil }
        let now = BackgroundWork.current()
        return BackgroundWork.oldScreensWait(
            unread: queue.ocrQueueDepth, held: queue.heldCount, onlyPluggedIn: settings.pauseOnBattery, onBattery: !now.onPower,
            hold: BackgroundWork.hold(now))
    }

    public func startRecording() { Task { await control?.startRecordingNow() } }
    /// Without a duration it stays off, also after the next launch.
    public func pauseRecording(for duration: TimeInterval?) { Task { await control?.pauseRecording(for: duration) } }

    private static let clicksKey = "inputEventLoggingEnabled"
    /// Clicks, scrolling, shortcuts and how much was typed. Never what was typed.
    public var recordsClicks: Bool { settingsStore.bool(forKey: Self.clicksKey) }
    /// macOS asks for this apart from Accessibility.
    public var mayRecordClicks: Bool { CGPreflightListenEventAccess() }

    /// Only for a button that says so.
    public func recordClicks() async {
        guard mayRecordClicks || CGRequestListenEventAccess() else { return }
        settingsStore.set(true, forKey: Self.clicksKey)
        guard let coordinator = coordinatorWrapper?.coordinator else { return }
        do {
            let config = await coordinator.getCaptureConfig()
            try await coordinator.updateCaptureConfig(config.updating(inputEventLoggingEnabled: true))
        } catch {
            Log.error("[RecorderHost] Failed to turn on clicks: \(error)", category: .app)
        }
        onChange()
    }

    // MARK: - Windows

    /// Now, or as soon as the history is open.
    private func whenReady(_ action: @escaping () -> Void) {
        if state == .ready { action() } else if state == .starting { waiting.append(action) }
    }

    public func showTimeline() { whenReady { TimelineWindowController.shared.toggle() } }
    public func showSearch() { whenReady { LaunchMenuRouting.showSearch(source: "menu_bar_menu") } }
    public func showDashboard() { whenReady { LaunchMenuRouting.showDashboard() } }
    public func showSettings() { whenReady { LaunchMenuRouting.showSettings() } }
    public func showKeySettings() { whenReady { LaunchMenuRouting.showKeySettings() } }
    /// The descriptions from the cloud wait, because macOS wants to ask the person about the key first.
    public var keyNeedsPerson: Bool {
        settingsStore.bool(forKey: OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey)
            && DescriptionProvider.stored(in: settingsStore) == .openRouter && OpenRouterCredentialsManager.keyNeedsPerson
    }

    /// skymac://timeline, skymac://search and skymac://ask.
    public func open(_ url: URL) {
        whenReady {
            guard let route = DeeplinkHandler.route(for: url) else { return }
            switch route {
            case .ask(let question):
                TimelineWindowController.shared.showAsk(question: question, source: "RecorderHost.open")
            case .timeline(let time):
                if let time { TimelineWindowController.shared.showAndNavigate(to: time) }
                else { TimelineWindowController.shared.show() }
            case .search(let query, let time, let app):
                TimelineWindowController.shared.showSearch(
                    query: query, timestamp: time, appBundleID: app, source: "RecorderHost.open")
            }
        }
    }

    private func configureWatchdog() {
        MainThreadWatchdog.shared.setAutoQuitHandler { blockedSeconds in
            Task.detached(priority: .userInitiated) {
                Log.warning("[Watchdog] Main thread unresponsive for \(blockedSeconds)s. Taking a sample.", category: .ui)
                let sample = await CrashRecoveryManager.captureWatchdogHangSample(trigger: "watchdog_hang_detected")
                EmergencyDiagnostics.capture(
                    trigger: "watchdog_hang_detected", supplementalReportPaths: sample.map { [$0] } ?? [],
                    cleanupSupplementalReports: true)
            }
        }
        MainThreadWatchdog.shared.setRestartHandler { AppRelaunch.restartAfterFreeze(blockedSeconds: $0) }
    }

    /// When skymac started, if it did so by itself because it had frozen.
    public private(set) var restartedAfterFreeze: Date?

    private func handleMissingMasterKeyRedactionIfNeeded(
        coordinator: AppCoordinator,
        autoStartRequested: Bool
    ) async -> Bool {
        let state = await coordinator.missingMasterKeyRedactionState()
        guard state.requiresRecoveryPrompt else { return true }

        let outcome = await MasterKeyRedactionFlowCoordinator.resolveMissingKey(
            coordinator: coordinator,
            state: state,
            defaults: settingsStore,
            configuration: .startup,
            recordMetric: { action, metadata in
                Task {
                    await self.recordMasterKeyLaunchMetric(
                        coordinator: coordinator,
                        action: action,
                        metadata: metadata
                    )
                }
            }
        )

        switch outcome {
        case .recoveredExistingKey, .keyAlreadyAvailable:
            MasterKeyPromptUI.showRecoveredAlert(hasPendingRewrites: state.hasPendingRedactionRewrites)
            return true
        case .createdFreshKey(let recoveryPhrase, let abandonedRewriteCount):
            await presentRecoveryPhraseSavePrompt(
                coordinator: coordinator,
                recoveryPhrase: recoveryPhrase,
                abandonedRewriteCount: abandonedRewriteCount
            )
            return true
        case .deferred:
            if autoStartRequested {
                await recordMasterKeyLaunchMetric(
                    coordinator: coordinator,
                    action: "startup_missing_key_autostart_blocked"
                )
                return false
            }
            return true
        }
    }

    private func presentRecoveryPhraseSavePrompt(
        coordinator: AppCoordinator,
        recoveryPhrase: String,
        abandonedRewriteCount: Int
    ) async {
        let abandonmentMessage: String
        if abandonedRewriteCount > 0 {
            abandonmentMessage = "\n\n\(abandonedRewriteCount) pending redaction rewrite job(s) tied to the missing key were marked failed."
        } else {
            abandonmentMessage = ""
        }

        while true {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.icon = NSApp.applicationIconImage
            alert.messageText = "Save Your Recovery Phrase"
            alert.informativeText = """
                Store this offline and keep it private.

                Anyone with this phrase can recover your protected data. If you lose both this phrase and the Keychain copy on this Mac, that data is gone.\(abandonmentMessage)

                Recovery Phrase:
                \(recoveryPhrase)
                """
            alert.addButton(withTitle: "I Saved It")
            alert.addButton(withTitle: "Copy Phrase")
            alert.addButton(withTitle: "Save TXT")

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                MasterKeyManager.noteRecoveryPhraseShown(defaults: settingsStore)
                await recordMasterKeyLaunchMetric(
                    coordinator: coordinator,
                    action: "startup_missing_key_recovery_acknowledged"
                )
                return
            case .alertSecondButtonReturn:
                NSPasteboard.general.copySecret(recoveryPhrase)
                await recordMasterKeyLaunchMetric(
                    coordinator: coordinator,
                    action: "startup_missing_key_recovery_copied"
                )
            default:
                switch MasterKeyPromptUI.saveRecoveryPhraseDocument(recoveryPhrase) {
                case .saved:
                    await recordMasterKeyLaunchMetric(
                        coordinator: coordinator,
                        action: "startup_missing_key_recovery_downloaded"
                    )
                case .cancelled:
                    await recordMasterKeyLaunchMetric(
                        coordinator: coordinator,
                        action: "startup_missing_key_recovery_download_cancelled"
                    )
                case .failed:
                    await recordMasterKeyLaunchMetric(
                        coordinator: coordinator,
                        action: "startup_missing_key_recovery_download_failed"
                    )
                }
            }
        }
    }

    private func recordMasterKeyLaunchMetric(
        coordinator: AppCoordinator,
        action: String,
        metadata: [String: Any] = [:]
    ) async {
        var payload = metadata
        payload["action"] = action
        payload["source"] = "startup_missing_key_redaction"

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        try? await coordinator.recordMetricEvent(
            metricType: .masterKeyFlow,
            metadata: json
        )
    }

    // MARK: - Storage Path Validation

    /// Pre-flight check to ensure custom storage path is accessible
    /// Returns true if app should continue, false if user chose to quit
    private func checkStoragePathAvailable() async -> Bool {
        let defaults = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard

        // Only check if user has set a custom path (not new users)
        guard let customPath = defaults.string(forKey: "customHistoryLocation") else {
            return true // Using default path, always available
        }

        let fm = FileManager.default
        let expandedPath = NSString(string: customPath).expandingTildeInPath

        // Check if the custom path itself exists
        // User explicitly set this path, so we should verify it's there
        if fm.fileExists(atPath: expandedPath) {
            return true // Custom path exists
        }

        // Custom path doesn't exist - determine the appropriate message
        let parentDir = (expandedPath as NSString).deletingLastPathComponent
        let isDriveDisconnected = !fm.fileExists(atPath: parentDir)

        Log.warning("[RecorderHost] Custom storage path not found: \(expandedPath) (drive disconnected: \(isDriveDisconnected))", category: .app)

        let alert = NSAlert()
        if isDriveDisconnected {
            alert.messageText = "Storage Drive Not Found"
            alert.informativeText = """
                skymac is configured to store data at:
                \(customPath)

                This location is not accessible. The drive may be disconnected.

                What would you like to do?
                """
        } else {
            alert.messageText = "Database Folder Not Found"
            alert.informativeText = """
                skymac is configured to store data at:
                \(customPath)

                This folder no longer exists. It may have been moved or deleted.

                What would you like to do?
                """
        }
        alert.alertStyle = .warning

        alert.addButton(withTitle: "Browse for Folder")
        alert.addButton(withTitle: "Reset to Default Location")
        alert.addButton(withTitle: "Quit")

        let response = alert.runModal()

        switch response {
        case .alertFirstButtonReturn:
            // Browse for folder - open at parent of the missing path
            if let newPath = await browseForDatabaseFolder(startingAt: parentDir) {
                defaults.set(newPath, forKey: "customHistoryLocation")
                defaults.synchronize()
                Log.info("[RecorderHost] User selected new storage location: \(newPath)", category: .app)
                return true
            } else {
                // User cancelled - show dialog again
                return await checkStoragePathAvailable()
            }

        case .alertSecondButtonReturn:
            // Reset to default location
            defaults.removeObject(forKey: "customHistoryLocation")
            defaults.synchronize()
            Log.info("[RecorderHost] Reset to default storage location", category: .app)
            return true

        default:
            // Quit
            Log.info("[RecorderHost] User chose to quit", category: .app)
            NSApp.terminate(nil)
            return false
        }
    }

    /// Shows folder picker for selecting database location
    /// Returns the selected path if valid, nil if cancelled or invalid
    private func browseForDatabaseFolder(startingAt directory: String?) async -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder for the skymac database"
        panel.prompt = "Select"

        // Open at the specified directory if it exists
        if let dir = directory, FileManager.default.fileExists(atPath: dir) {
            panel.directoryURL = URL(fileURLWithPath: dir)
        }

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        let selectedPath = url.path
        let validationResult = await validateRecorderFolderSelection(at: selectedPath)

        switch validationResult {
        case .valid:
            return selectedPath

        case .missingChunks:
            let alert = NSAlert()
            alert.messageText = "Missing Chunks Folder"
            alert.informativeText = "The selected folder has retrace.db but is missing the 'chunks' folder with video files.\n\nskymac may not be able to load existing video frames.\n\nDo you want to continue anyway?"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Continue Anyway")
            alert.addButton(withTitle: "Cancel")

            if alert.runModal() != .alertFirstButtonReturn {
                // User cancelled - let them pick again
                return await browseForDatabaseFolder(startingAt: directory)
            }
            return selectedPath

        case .invalidFolder:
            let alert = NSAlert()
            alert.messageText = "Invalid Folder Selection"
            alert.informativeText = "The selected folder contains other files but is not a valid skymac database folder.\n\nPlease select either:\n• An existing skymac folder (with retrace.db)\n• An empty folder for a new database"
            alert.alertStyle = .critical
            alert.addButton(withTitle: "OK")
            alert.runModal()

            // Let them pick again
            return await browseForDatabaseFolder(startingAt: directory)

        case .unwritableFolder(let error):
            let alert = NSAlert()
            alert.messageText = "Folder Not Writable"
            alert.informativeText = error
            alert.alertStyle = .critical
            alert.addButton(withTitle: "OK")
            alert.runModal()

            // Let them pick again
            return await browseForDatabaseFolder(startingAt: directory)

        case .invalidDatabase(let error):
            let alert = NSAlert()
            alert.messageText = "Invalid skymac Database"
            alert.informativeText = error
            alert.alertStyle = .critical
            alert.addButton(withTitle: "OK")
            alert.runModal()

            // Let them pick again
            return await browseForDatabaseFolder(startingAt: directory)
        }
    }

    private enum RecorderFolderValidationResult: Sendable {
        case valid
        case missingChunks
        case invalidFolder
        case unwritableFolder(error: String)
        case invalidDatabase(error: String)
    }

    private func validateRecorderFolderSelection(at selectedPath: String) async -> RecorderFolderValidationResult {
        await Task.detached(priority: .userInitiated) {
            Self.validateRecorderFolderSelectionSync(at: selectedPath)
        }.value
    }

    nonisolated private static func validateRecorderFolderSelectionSync(at selectedPath: String) -> RecorderFolderValidationResult {
        let fm = FileManager.default
        let dbPath = "\(selectedPath)/retrace.db"
        let chunksPath = "\(selectedPath)/chunks"
        let hasDatabase = fm.fileExists(atPath: dbPath)
        let hasChunks = fm.fileExists(atPath: chunksPath)

        if hasDatabase {
            let verification = verifyRecorderDatabase(at: dbPath)
            guard verification.isValid else {
                return .invalidDatabase(error: verification.error ?? "The selected folder contains a retrace.db file that is not a valid skymac database.")
            }

            if let writeProbeFailure = probeRecorderFolderWriteAccess(at: selectedPath) {
                return .unwritableFolder(error: writeProbeFailure)
            }
            return hasChunks ? .valid : .missingChunks
        }

        let contents = (try? fm.contentsOfDirectory(atPath: selectedPath)) ?? []
        let visibleContents = contents.filter { !$0.hasPrefix(".") }
        guard visibleContents.isEmpty else {
            return .invalidFolder
        }

        if let writeProbeFailure = probeRecorderFolderWriteAccess(at: selectedPath) {
            return .unwritableFolder(error: writeProbeFailure)
        }

        return .valid
    }

    nonisolated private static func probeRecorderFolderWriteAccess(at selectedPath: String) -> String? {
        let probeURL = URL(fileURLWithPath: selectedPath, isDirectory: true)
            .appendingPathComponent(".skymac-write-probe-\(UUID().uuidString)")
        let probeData = Data("skymac-write-probe".utf8)

        do {
            try probeData.write(to: probeURL, options: .atomic)
            try FileManager.default.removeItem(at: probeURL)
            return nil
        } catch {
            try? FileManager.default.removeItem(at: probeURL)
            return "The selected folder is not writable by skymac.\n\nChoose a folder where skymac can create and remove files.\n\nUnderlying error: \(error.localizedDescription)"
        }
    }

    /// Verifies that a file is a valid skymac database (unencrypted SQLite with expected tables)
    nonisolated private static func verifyRecorderDatabase(at path: String) -> (isValid: Bool, error: String?) {
        var db: OpaquePointer?

        // Try to open the database
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            let errorMsg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            sqlite3_close(db)
            return (false, "Failed to open database: \(errorMsg)")
        }

        // Verify we can read from sqlite_master (confirms it's a valid SQLite database)
        var testStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master", -1, &testStmt, nil) == SQLITE_OK,
              sqlite3_step(testStmt) == SQLITE_ROW else {
            sqlite3_finalize(testStmt)
            sqlite3_close(db)
            return (false, "File is not a valid SQLite database.")
        }
        sqlite3_finalize(testStmt)

        // Check for skymac-specific tables (frame, segment, video)
        let requiredTables = ["frame", "segment", "video"]
        for table in requiredTables {
            var stmt: OpaquePointer?
            let query = "SELECT name FROM sqlite_master WHERE type='table' AND name='\(table)'"
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else {
                sqlite3_finalize(stmt)
                sqlite3_close(db)
                return (false, "Database is missing required '\(table)' table. This may not be a skymac database.")
            }
            sqlite3_finalize(stmt)
        }

        sqlite3_close(db)
        return (true, nil)
    }

    // MARK: - Sleep/Wake Handling

    private func setupSleepWakeObservers() {
        guard sleepWakeObservers.isEmpty else {
            return
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter

        let sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleSystemSleep()
            }
        }
        sleepWakeObservers.append(sleepObserver)

        let screensSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleScreensSleep()
            }
        }
        sleepWakeObservers.append(screensSleepObserver)

        let wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleSystemWake()
            }
        }
        sleepWakeObservers.append(wakeObserver)

        let screensWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleScreensWake()
            }
        }
        sleepWakeObservers.append(screensWakeObserver)

        // Unlocking is the one thing the user always does when opening the computer. It is a third, redundant
        // wake trigger: with the pause reminder suppressed while a resume is owed, it guarantees a path back
        // to recording even if neither didWake nor screensDidWake was delivered.
        screenUnlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.startWakeResumeIfNeeded(trigger: "screenUnlocked")
            }
        }

        // Power source change detection - coalesced with sleep/wake observers
        // NSWorkspace doesn't have a direct power change notification, but we can:
        // 1. Check power state on wake (covers most plug/unplug during sleep)
        // 2. Use IOKit's power source notification for real-time detection
        setupPowerSourceMonitoring()
        setupLowPowerModeObserver()

        Log.info("[RecorderHost] Sleep/wake observers registered", category: .app)
    }

    /// Setup IOKit-based power source monitoring for AC/battery changes
    private func setupPowerSourceMonitoring() {
        guard powerSourceRunLoopSource == nil else {
            return
        }

        // Create a run loop source for power source notifications
        let context = Unmanaged.passUnretained(self).toOpaque()

        if let runLoopSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            let host = Unmanaged<RecorderHost>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                await host.handlePowerSourceChange()
            }
        }, context)?.takeRetainedValue() {
            powerSourceRunLoopSource = runLoopSource
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            let initialSource = PowerStateMonitor.shared.getCurrentPowerSource()
            lastKnownPowerSource = initialSource
            Log.info("[RecorderHost] Power source monitoring registered (initial: \(initialSource))", category: .app)
        }
    }

    private func setupLowPowerModeObserver() {
        guard lowPowerModeObserver == nil else {
            return
        }

        lastKnownLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        lowPowerModeObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleLowPowerModeChange()
            }
        }
    }

    private func handlePowerSourceChange() async {
        guard coordinatorWrapper != nil else { return }

        let newSource = PowerStateMonitor.shared.getCurrentPowerSource()
        if let lastKnownPowerSource, lastKnownPowerSource == newSource {
            return
        }
        lastKnownPowerSource = newSource

        Log.info("[RecorderHost] Power source changed to: \(newSource)", category: .app)
        schedulePowerSettingsApply()

        // Notify UI to update power status display
        NotificationCenter.default.post(name: NSNotification.Name("PowerSourceDidChange"), object: newSource)
    }

    private func handleLowPowerModeChange() async {
        guard coordinatorWrapper != nil else { return }

        let isLowPowerEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        if let lastKnownLowPowerMode, lastKnownLowPowerMode == isLowPowerEnabled {
            return
        }
        lastKnownLowPowerMode = isLowPowerEnabled

        Log.info("[RecorderHost] Low Power Mode changed: \(isLowPowerEnabled)", category: .app)
        schedulePowerSettingsApply()
    }

    private func schedulePowerSettingsApply(snapshot: OCRPowerSettingsSnapshot? = nil) {
        if let snapshot {
            pendingPowerSettingsSnapshot = snapshot
        }

        powerSettingsApplyTask?.cancel()
        powerSettingsApplyTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .nanoseconds(Int64(250_000_000)), clock: .continuous)
            } catch {
                return
            }

            guard let self, let wrapper = self.coordinatorWrapper else { return }
            if let snapshot = self.pendingPowerSettingsSnapshot {
                await wrapper.coordinator.applyPowerSettings(snapshot: snapshot)
                self.pendingPowerSettingsSnapshot = nil
            } else {
                await wrapper.coordinator.applyPowerSettings()
            }
            self.powerSettingsApplyTask = nil
        }
    }

    /// Setup observer for power settings changes from Settings UI
    private func setupPowerSettingsObserver() {
        guard powerSettingsObserver == nil else {
            return
        }

        powerSettingsObserver = NotificationCenter.default.addObserver(
            forName: OCRPowerSettingsNotification.didChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                guard self.coordinatorWrapper != nil else { return }
                Log.info("[RecorderHost] Power settings changed, applying...", category: .app)

                if let snapshot = notification.object as? OCRPowerSettingsSnapshot {
                    self.schedulePowerSettingsApply(snapshot: snapshot)
                } else {
                    self.schedulePowerSettingsApply()
                }
            }
        }
    }

    private func handleSystemSleep() async {
        MainThreadWatchdog.shared.suspendAutoQuit(
            for: Self.watchdogSleepSuspensionSeconds,
            reason: "system will sleep"
        )

        guard let wrapper = coordinatorWrapper else { return }
        guard !isHandlingSystemSleep else { return }
        isHandlingSystemSleep = true
        defer { isHandlingSystemSleep = false }

        // Sleeping again mid-resume: drop the in-flight attempt; the pending flag stays set.
        wakeResumeTask?.cancel()
        cancelledWakeResumeTask = wakeResumeTask
        wakeResumeTask = nil

        // Only ever *set* the pending flag here. Dark-wake cycles deliver extra willSleep notifications while
        // capture is already stopped; recomputing it from isCapturing() would erase the owed resume.
        guard await wrapper.coordinator.isCapturing() else { return }

        // Mark before stopping so the pause reminder never sees "not capturing" without the marker.
        SleepResumeState.shared.markResumePending()
        Log.info("[RecorderHost] System going to sleep - stopping pipeline to finalize current segment", category: .app)
        do {
            try await wrapper.coordinator.stopPipeline(persistState: false)
        } catch {
            Log.error("[RecorderHost] Failed to stop pipeline on sleep: \(error)", category: .app)
        }
    }

    private func handleSystemWake() async {
        MainThreadWatchdog.shared.resumeAutoQuit(
            after: Self.watchdogWakeGracePeriodSeconds,
            reason: "system did wake"
        )
        startWakeResumeIfNeeded(trigger: "didWake")
    }

    private func handleScreensSleep() async {
        MainThreadWatchdog.shared.suspendAutoQuit(
            for: Self.watchdogSleepSuspensionSeconds,
            reason: "screens did sleep"
        )
    }

    private func handleScreensWake() async {
        MainThreadWatchdog.shared.resumeAutoQuit(
            after: Self.watchdogWakeGracePeriodSeconds,
            reason: "screens did wake"
        )
        // didWake is not reliably delivered after dark-wake/maintenance cycles (observed: screensDidWake with
        // no didWake for hours). The screen coming back on is what the user perceives as "opening the computer".
        startWakeResumeIfNeeded(trigger: "screensDidWake")
    }

    /// Resume capture that sleep stopped. Coalesces concurrent triggers (didWake + screensDidWake arrive together).
    private func startWakeResumeIfNeeded(trigger: String) {
        guard SleepResumeState.shared.isResumePending else { return }
        guard wakeResumeTask == nil else { return }

        let predecessor = cancelledWakeResumeTask
        wakeResumeTask = Task { @MainActor [weak self] in
            // A cancelled predecessor may still be in its "stop again" branch; don't race it.
            await predecessor?.value
            await self?.resumeCaptureAfterSleep(trigger: trigger)
            // If we were cancelled, handleSystemSleep already cleared the reference and a newer task may own it.
            if !Task.isCancelled {
                self?.wakeResumeTask = nil
            }
            self?.cancelledWakeResumeTask = nil
        }
    }

    private func resumeCaptureAfterSleep(trigger: String) async {
        // Let an in-flight sleep stop finish first so we never start and stop in the wrong order.
        var waitedForSleepStop = 0
        while isHandlingSystemSleep, waitedForSleepStop < 100 {
            waitedForSleepStop += 1
            try? await Task.sleep(for: .milliseconds(100), clock: .continuous)
        }

        guard let wrapper = coordinatorWrapper else { return }
        schedulePowerSettingsApply()

        for (attempt, delay) in Self.wakeResumeAttemptDelays.enumerated() {
            if delay > .zero {
                try? await Task.sleep(for: delay, clock: .continuous)
            }
            // Cancelled by another sleep; the pending flag stays set for the next wake.
            guard !Task.isCancelled else { return }

            if await wrapper.coordinator.isCapturing() {
                SleepResumeState.shared.finishResume(succeeded: true)
                await wrapper.refreshStatus()
                return
            }
            // The user took over with a timed pause while we were waiting; respect it.
            if RecordingControl.shared?.isPausedState == true {
                Log.info("[RecorderHost] Wake resume skipped (\(trigger)): recording is paused by the user", category: .app)
                SleepResumeState.shared.finishResume(succeeded: true)
                return
            }

            Log.info(
                "[RecorderHost] Resuming pipeline after sleep (trigger=\(trigger), attempt \(attempt + 1)/\(Self.wakeResumeAttemptDelays.count))",
                category: .app
            )
            let attemptStart = Date()
            do {
                try await wrapper.coordinator.startPipeline()
                Log.info(
                    "[RecorderHost] Pipeline resumed after sleep in \(Int(Date().timeIntervalSince(attemptStart) * 1000))ms",
                    category: .app
                )
                if Task.isCancelled {
                    // Went back to sleep while starting: stop again and keep owing the resume.
                    try? await wrapper.coordinator.stopPipeline(persistState: false)
                    return
                }
                SleepResumeState.shared.finishResume(succeeded: true)
                await wrapper.refreshStatus()
                return
            } catch {
                Log.error("[RecorderHost] Failed to resume pipeline after sleep (attempt \(attempt + 1)): \(error)", category: .app)
                // A revoked permission will not fix itself in a few seconds; surface it right away.
                if case AppError.permissionDenied(_) = error { break }
            }
        }

        guard !Task.isCancelled else { return }
        Log.error("[RecorderHost] Giving up resuming pipeline after sleep (trigger=\(trigger))", category: .app)
        SleepResumeState.shared.finishResume(succeeded: false)
        await wrapper.refreshStatus()
    }
}
