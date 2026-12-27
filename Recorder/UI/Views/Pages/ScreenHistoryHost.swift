import RecorderCore
import SwiftUI

/// Screen History with a history behind it. Everything it starts ends when the page goes.
struct ScreenHistoryHost: View {
    private let coordinator: AppCoordinator
    @StateObject private var viewModel: DashboardViewModel
    @AppStorage("dashboardAppUsageViewMode", store: settingsStore) private var viewMode = "list"
    @State private var recording = ScreenHistoryState.Recording.off
    @State private var stopped: UnexpectedRecordingStopState?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        _viewModel = StateObject(wrappedValue: DashboardViewModel(coordinator: coordinator))
    }

    var body: some View {
        ScreenHistoryPage(
            state: state, actions: actions,
            showsMap: Binding(get: { viewMode == "squares" }, set: { viewMode = $0 ? "squares" : "list" }),
            icon: { AnyView(AppIconView(bundleID: $0, size: 18)) },
            siteIcon: { AnyView(FaviconView(domain: $0, size: 14)) }
        )
        .task { await viewModel.load() }
        // The window may have been left open for a day behind other apps.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow)?.title == "skymac" else { return }
            Task { await viewModel.refresh() }
        }
        .task {
            var seconds = 0
            while !Task.isCancelled {
                let recorder = RecorderHost.shared
                recording =
                    if recorder.isInterrupted { .interrupted }
                    else if recorder.isRecording { .recording }
                    else { recorder.pauseRemaining.map { ScreenHistoryState.Recording.paused(secondsLeft: $0) } ?? .off }
                if seconds % 5 == 0 { stopped = await coordinator.getUnexpectedRecordingStopState() }
                seconds += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var state: ScreenHistoryState {
        ScreenHistoryState(
            recording: recording,
            stopped: recording == .recording ? nil : stopped.map {
                "Recording stopped unexpectedly on \($0.stoppedAt.formatted(date: .abbreviated, time: .shortened)). \($0.reason.description)"
            },
            from: viewModel.appUsageRangeStart, to: viewModel.appUsageRangeEnd,
            rangeLabel: ScreenHistoryRange.appUsageRangeControlLabel(
                selectedRangeLabel: viewModel.appUsageRangeLabel, isDefaultLastSevenDays: viewModel.isDefaultAppUsageRangeSelected),
            isDefaultRange: viewModel.isDefaultAppUsageRangeSelected, canGoForward: viewModel.canShiftAppUsageRangeForward,
            usage: viewModel.range.usage, screenTime: viewModel.range.screenTime, storageByDay: viewModel.range.storage,
            days: viewModel.days, totalStorage: viewModel.totalStorage, captured: viewModel.captured)
    }

    private var actions: ScreenHistoryActions {
        let viewModel = viewModel, coordinator = coordinator
        return ScreenHistoryActions(
            openTimeline: { RecorderHost.shared.showTimeline() },
            dismissStopped: {
                stopped = nil
                Task { await coordinator.clearUnexpectedRecordingStopState() }
            },
            lastDays: { days in Task { await viewModel.showLastDays(days, source: "screen_history_preset") } },
            custom: { from, to in Task { await viewModel.setAppUsageDateRange(start: from, end: to, source: "screen_history_custom") } },
            shift: { steps in Task { await viewModel.shiftAppUsageDateRange(by: steps, source: "screen_history_shift") } },
            reload: { Task { await viewModel.load() } },
            openAt: { TimelineWindowController.shared.showAndNavigate(to: $0) },
            openWindow: { app, window in
                let range = viewModel.appUsageQueryRange
                TimelineWindowController.shared.showWithFilter(
                    bundleID: app.appBundleID, windowName: window.windowName, browserUrl: window.browserUrl,
                    startDate: range.start, endDate: range.end, clickStartTime: CFAbsoluteTimeGetCurrent())
            },
            windows: { app, limit in await viewModel.getWindowUsageForApp(bundleID: app.appBundleID, limit: limit) },
            tabs: { app, domain in await viewModel.getBrowserTabsForDomain(bundleID: app.appBundleID, domain: domain) },
            sessions: { app, offset, limit in await viewModel.getSessionsForApp(bundleID: app.appBundleID, offset: offset, limit: limit) })
    }
}
