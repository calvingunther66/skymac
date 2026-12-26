import AppKit
import RecorderCore
import RecorderProcessing
import RecorderShared
import SwiftUI

// What skymac's window, which the app hosts, needs of the recorder: its screens as pages, a few facts,
// and where the old ways of opening its windows lead now.

/// One of the recorder's screens. It runs only while it is on the screen.
public struct RecorderPage: View {
    public enum Content: Equatable {
        /// The dashboard: time per app, screen time, days and storage.
        case history
        /// The system monitor.
        case health
        /// `target`: a row to scroll to, from `RecorderRoute`.
        case settings(SettingsTab, target: String?)
    }

    private let content: Content
    private let wrapper: AppCoordinatorWrapper

    fileprivate init(_ content: Content, _ wrapper: AppCoordinatorWrapper) { (self.content, self.wrapper) = (content, wrapper) }

    public var body: some View {
        switch content {
        case .history: HistoryDashboard(coordinator: wrapper.coordinator)
        case .health: SystemMonitorView(coordinator: wrapper.coordinator, isEmbedded: true)
        case .settings(let tab, let target):
            SettingsView(initialTab: tab, initialScrollTargetID: target, isEmbedded: true).environmentObject(wrapper)
        }
    }
}

private struct HistoryDashboard: View {
    let coordinator: AppCoordinator
    @StateObject private var viewModel: DashboardViewModel
    @StateObject private var reminder: LaunchOnLoginReminderManager
    @State private var hasLoaded = false

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        _viewModel = StateObject(wrappedValue: DashboardViewModel(coordinator: coordinator))
        _reminder = StateObject(wrappedValue: LaunchOnLoginReminderManager(coordinator: coordinator))
    }

    var body: some View {
        DashboardView(viewModel: viewModel, coordinator: coordinator, launchOnLoginReminderManager: reminder, hasLoadedInitialData: $hasLoaded)
    }
}

/// What the app's side keeps of the person, which Delete All Data removes too. The app sets it.
@MainActor
public enum AppData {
    public static var delete: (() async -> Void)?
}

public extension Notification.Name {
    /// Reset All removed the stored settings, those of the app's side too.
    static let skymacSettingsWereReset = Notification.Name("skymacSettingsWereReset")
}

/// The old notifications, as places in skymac's window.
public enum RecorderRoute: Equatable, Sendable {
    case dashboard, firstSettings, toggleSettings
    case settings(SettingsTab, target: String?)
    case monitor, toggleMonitor
    /// The recorder put the window away, to show the timeline.
    case hidden

    /// `handler` also learns whether the window is to be shown. The others are posted after it was.
    @MainActor
    public static func observe(_ handler: @escaping @MainActor (RecorderRoute, _ shows: Bool) -> Void) -> [any NSObjectProtocol] {
        let routes: [(Notification.Name, RecorderRoute, Bool)] = [
            (.openDashboard, .dashboard, false), (.dashboardShowSettings, .firstSettings, false), (.toggleSettings, .toggleSettings, false),
            (.openSettings, .firstSettings, true), (.openSettingsAppearance, .settings(.general, target: nil), true),
            (.openSettingsPower, .settings(.power, target: nil), true), (.openSettingsTags, .settings(.tags, target: nil), true),
            (.openSettingsAI, .settings(.ai, target: nil), true),
            (.openSettingsPauseReminderInterval, .settings(.capture, target: SettingsView.pauseReminderIntervalTargetID), true),
            (.openSettingsPowerOCRCard, .settings(.power, target: SettingsView.powerOCRCardTargetID), true),
            (.openSettingsPowerOCRPriority, .settings(.power, target: SettingsView.powerOCRPriorityTargetID), true),
            (.openSettingsTimelineScrollOrientation, .settings(.general, target: SettingsView.timelineScrollOrientationTargetID), true),
            (.openSystemMonitor, .monitor, true), (.toggleSystemMonitor, .toggleMonitor, false), (.dashboardDidClose, .hidden, false),
        ]
        var observers = routes.map { name, route, shows in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(route, shows) }
            }
        }
        // A tab chosen inside the settings, so that the sidebar follows.
        observers.append(
            NotificationCenter.default.addObserver(forName: .settingsSelectedTabDidChange, object: nil, queue: .main) { note in
                guard let tab = (note.userInfo?["tab"] as? String).flatMap(SettingsTab.init(rawValue:)) else { return }
                MainActor.assumeIsolated { handler(.settings(tab, target: nil), false) }
            })
        return observers
    }
}

extension RecorderHost {
    /// Nil while the history is not open.
    public func page(_ content: RecorderPage.Content) -> RecorderPage? {
        guard state == .ready, let coordinatorWrapper else { return nil }
        return RecorderPage(content, coordinatorWrapper)
    }

    /// The app's window takes the dashboard window's place, so that the timeline and the shortcuts treat it as that one.
    public func host(window: @escaping () -> NSWindow?, show: @escaping () -> Void) {
        DashboardWindowController.shared.elsewhere = (window, show)
    }

    /// Brings the hosted window forward, and puts the timeline away first.
    public func showWindow() {
        if state == .ready, TimelineWindowController.shared.isVisible { TimelineWindowController.shared.hideToShowDashboard() }
        DashboardWindowController.shared.show()
    }

    /// The hosted window was closed by the person.
    public func windowWillClose(_ notification: Notification) { DashboardWindowController.shared.windowWillClose(notification) }

    public var recordingSince: Date? {
        guard isRecording else { return nil }
        return coordinatorWrapper?.coordinator.statusHolder.status.startTime
    }

    /// Bytes on the disk. It can take a moment, so ask once for each time it is shown.
    public func historySize() async -> Int64? {
        guard state == .ready else { return nil }
        return try? await coordinatorWrapper?.coordinator.getTotalStorageUsed()
    }

    /// Under 5 GB free where the history is, the size at which the storage monitor first warns.
    public var isStorageNearlyFull: Bool {
        guard state == .ready else { return false }
        let values = try? URL(filePath: AppPaths.expandedStorageRoot).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { $0 > 0 && $0 < 5_000_000_000 } ?? false
    }

    /// Recording ended without the person ending it, and they have not put that notice away.
    public func hasStoppedByItself() async -> Bool {
        guard state == .ready, !isRecording, let coordinator = coordinatorWrapper?.coordinator else { return false }
        return await coordinator.getUnexpectedRecordingStopState() != nil
    }

    /// While it does, no picture is taken unless the capture can tell where that window is.
    public static func showsPrivateWindow(_ isShowing: Bool) { PrivateWindow.isShowing = isShowing }

    /// Vision gave up, or a backlog has not moved for 4 minutes of being watched, as on the dashboard.
    public func hasTextReadingStopped() async -> Bool {
        guard state == .ready, let coordinator = coordinatorWrapper?.coordinator, let stats = await coordinator.getQueueStatistics() else { return false }
        if stats.isOCRDegraded { return true }
        guard stats.ocrQueueDepth > 0, !coordinator.getCurrentPowerState().isPaused else {
            Self.textProgress = nil
            return false
        }
        if Self.textProgress?.processed != stats.totalProcessed { Self.textProgress = (stats.totalProcessed, Date()) }
        return Self.textProgress.map { Date().timeIntervalSince($0.since) >= 4 * 60 } ?? false
    }

    private static var textProgress: (processed: Int, since: Date)?
}
