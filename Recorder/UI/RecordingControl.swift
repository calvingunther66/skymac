import AppKit
import Combine
import RecorderCore
import RecorderShared

/// Starts, pauses and stops recording, for the menu, the shortcuts, the dashboard and the settings.
@MainActor
public final class RecordingControl: ObservableObject {
    public static var shared: RecordingControl?

    @Published public private(set) var isRecording = false
    /// They have started a recording before.
    private(set) var hasRecorded = false
    /// Something that the menu shows has changed.
    var onChange: () -> Void = {}

    private let coordinator: AppCoordinator
    private let preferences: OnboardingManager
    private var refreshTimer: DispatchSourceTimer?
    private var diagnosticsTimer: DispatchSourceTimer?
    /// Paused for a while, and not turned off.
    private var isPausedByUser = false
    private var scheduledResumeTask: Task<Void, Never>?
    private var scheduledResumeDate: Date?

    private(set) var timelineShortcut: ShortcutConfig = .defaultTimeline
    private(set) var dashboardShortcut: ShortcutConfig = .defaultDashboard
    private(set) var recordingShortcut: ShortcutConfig = .defaultRecording
    private(set) var systemMonitorShortcut: ShortcutConfig = .defaultSystemMonitor
    private(set) var commentShortcut: ShortcutConfig = .defaultCommentCapture

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.preferences = coordinator.onboardingManager
        Self.shared = self
    }

    func setup() async {
        StandaloneCommentComposerWindowController.shared.configure(coordinator: coordinator)
        await reloadShortcutsNow()
        hasRecorded = await preferences.hasRecorded
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 2.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.syncWithCoordinator() } }
        timer.resume()
        refreshTimer = timer
        let diagnostics = DispatchSource.makeTimerSource(queue: .main)
        diagnostics.schedule(deadline: .now() + 300, repeating: 300)
        diagnostics.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.logDiagnostics() } }
        diagnostics.resume()
        diagnosticsTimer = diagnostics
    }

    // MARK: - State

    public var isPausedState: Bool { !isRecording && isPausedByUser }

    public var timedPauseRemainingSeconds: Int? {
        guard isPausedState, let scheduledResumeDate else { return nil }
        return max(0, Int(ceil(scheduledResumeDate.timeIntervalSinceNow)))
    }

    /// Recording is on, but nothing can be saved at the moment.
    var isInterrupted: Bool { coordinator.statusHolder.status.isInterrupted }

    public func syncWithCoordinator() {
        let status = coordinator.statusHolder.status
        if status.isRunning { clearScheduledResume() }
        updateRecordingStatus(status.isRunning)
    }

    public func updateRecordingStatus(_ recording: Bool) {
        if recording { (isPausedByUser, hasRecorded) = (false, true) }
        if isRecording != recording { isRecording = recording }
        onChange()
    }

    // MARK: - Start, pause and stop

    public func startRecordingNow(source: String = "status_menu_start") async {
        clearScheduledResume()
        isPausedByUser = false
        do {
            try await coordinator.startPipeline()
            await preferences.markRecorded()
            DashboardViewModel.recordRecordingStartedFromMenu(coordinator: coordinator, source: source)
        } catch {
            Log.error("[RecordingControl] Failed to start recording: \(error)", category: .ui)
        }
        syncWithCoordinator()
    }

    /// Without a duration, recording stays off, also after the next launch.
    public func pauseRecording(for duration: TimeInterval?, source: String = "pause_menu") async {
        clearScheduledResume()
        let timed = duration.flatMap { $0 > 0 ? $0 : nil }
        let wasRecording = coordinator.statusHolder.status.isRunning
        do {
            if wasRecording {
                isPausedByUser = timed != nil
                try await coordinator.stopPipeline(persistState: timed == nil)
                if let timed {
                    DashboardViewModel.recordRecordingPauseSelected(
                        coordinator: coordinator, source: source, durationSeconds: Int(timed))
                    scheduleTimedResume(after: timed)
                } else {
                    DashboardViewModel.recordRecordingTurnedOff(coordinator: coordinator, source: source)
                }
            }
        } catch {
            Log.error("[RecordingControl] Failed to pause recording: \(error)", category: .ui)
        }
        syncWithCoordinator()
    }

    private func toggleRecording() {
        Task {
            if coordinator.statusHolder.status.isRunning {
                await pauseRecording(for: nil, source: "menu_hotkey")
            } else {
                await startRecordingNow(source: "menu_hotkey")
            }
        }
    }

    private func clearScheduledResume() {
        scheduledResumeTask?.cancel()
        scheduledResumeTask = nil
        scheduledResumeDate = nil
    }

    private func scheduleTimedResume(after duration: TimeInterval) {
        let target = Date().addingTimeInterval(duration)
        scheduledResumeDate = target
        scheduledResumeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(duration), clock: .continuous) } catch { return }
            guard let self, scheduledResumeDate == target else { return }
            // Not cancelled from here: this is the task.
            scheduledResumeTask = nil
            scheduledResumeDate = nil
            do {
                try await coordinator.startPipeline()
                DashboardViewModel.recordRecordingAutoResumed(
                    coordinator: coordinator, source: "timed_pause", pausedDurationSeconds: Int(duration))
            } catch {
                Log.error("[RecordingControl] Failed to resume after a pause: \(error)", category: .ui)
            }
            syncWithCoordinator()
        }
    }

    // MARK: - Shortcuts

    /// Called from the settings.
    public func reloadShortcuts() { Task { await reloadShortcutsNow() } }

    public func reloadShortcutsNow() async {
        timelineShortcut = await preferences.timelineShortcut
        dashboardShortcut = await preferences.dashboardShortcut
        recordingShortcut = await preferences.recordingShortcut
        systemMonitorShortcut = await preferences.systemMonitorShortcut
        commentShortcut = await preferences.commentShortcut
        registerShortcuts()
        onChange()
    }

    private func registerShortcuts() {
        HotkeyManager.shared.unregisterAll()
        func register(_ shortcut: ShortcutConfig, carbon: Bool = false, _ action: @escaping @MainActor () -> Void) {
            guard !shortcut.key.isEmpty else { return }
            HotkeyManager.shared.registerHotkey(
                key: shortcut.key, modifiers: shortcut.modifiers.nsModifiers, allowsCarbonFallback: carbon
            ) { Task { @MainActor in action() } }
        }
        register(timelineShortcut, carbon: true) { TimelineWindowController.shared.toggle() }
        register(dashboardShortcut, carbon: true) { NotificationCenter.default.post(name: .toggleDashboard, object: nil) }
        register(recordingShortcut) { [weak self] in self?.toggleRecording() }
        register(systemMonitorShortcut) { [weak self] in self?.toggleSystemMonitor() }
        register(commentShortcut) { [weak self] in self?.openCommentComposer() }
        if UIDiagnostics.isEnabled {
            for modifiers: NSEvent.ModifierFlags in [[.control, .option, .command], [.shift, .option, .command]] {
                HotkeyManager.shared.registerHotkey(key: "M", modifiers: modifiers) { UIDiagnostics.shared.mark() }
            }
        }
    }

    private func toggleSystemMonitor() {
        guard TimelineWindowController.shared.isVisible else { return LaunchMenuRouting.toggleSystemMonitor() }
        TimelineWindowController.shared.hideToShowDashboard()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { LaunchMenuRouting.toggleSystemMonitor() }
    }

    private func openCommentComposer() {
        Task {
            DashboardViewModel.recordKeyboardShortcut(
                coordinator: coordinator, shortcut: Self.metricName(for: commentShortcut))
            guard await TimelineWindowController.shared.hideAndWait(restorePreviousFocus: false) else {
                Log.warning("[QuickComment] The timeline did not finish hiding", category: .ui)
                return
            }
            StandaloneCommentComposerWindowController.shared.openCommentComposerAtCurrentMoment(
                source: "global_hotkey_comment")
        }
    }

    private static func metricName(for shortcut: ShortcutConfig) -> String {
        var parts: [String] = []
        if shortcut.modifiers.contains(.control) { parts.append("ctrl") }
        if shortcut.modifiers.contains(.option) { parts.append("opt") }
        if shortcut.modifiers.contains(.shift) { parts.append("shift") }
        if shortcut.modifiers.contains(.command) { parts.append("cmd") }
        parts.append(shortcut.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        return parts.joined(separator: "+")
    }

    // MARK: - Diagnostics

    private func logDiagnostics() {
        let diagnostics = coordinator.statusHolder.diagnostics
        let status = coordinator.statusHolder.status
        Log.info(
            "[UI Health] uptime=\(status.startTime.map { Int(-$0.timeIntervalSinceNow / 60) } ?? 0)min frames=\(status.framesProcessed) errors=\(status.errors) maxPendingActorReqs=\(diagnostics.maxPending) slowResponses=\(diagnostics.slowResponses)",
            category: .ui)
        coordinator.statusHolder.resetDiagnostics()
    }
}

extension Notification.Name {
    static let openTimeline = Notification.Name("openTimeline")
    static let openSearch = Notification.Name("openSearch")
    static let openDashboard = Notification.Name("openDashboard")
    static let toggleDashboard = Notification.Name("toggleDashboard")
    static let openSettings = Notification.Name("openSettings")
    static let openSettingsAppearance = Notification.Name("openSettingsAppearance")
    static let openSettingsPower = Notification.Name("openSettingsPower")
    static let openSettingsTags = Notification.Name("openSettingsTags")
    static let openSettingsAI = Notification.Name("OpenSettingsAI")
    static let openSettingsPauseReminderInterval = Notification.Name("openSettingsPauseReminderInterval")
    static let openSettingsPowerOCRCard = Notification.Name("openSettingsPowerOCRCard")
    static let openSettingsPowerOCRPriority = Notification.Name("openSettingsPowerOCRPriority")
    static let openSettingsTimelineScrollOrientation = Notification.Name("openSettingsTimelineScrollOrientation")
    static let openSystemMonitor = Notification.Name("openSystemMonitor")
    static let toggleSystemMonitor = Notification.Name("toggleSystemMonitor")
    static let dataSourceDidChange = Notification.Name("dataSourceDidChange")
}
