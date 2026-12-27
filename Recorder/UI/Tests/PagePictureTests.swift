import AppKit
import RecorderShared
import SwiftUI
import XCTest
@testable import Recorder

/// SKYMAC_WINDOW_PICTURES names a folder for pictures of Screen History and Health with made-up data, in light and
/// dark. No window is shown and no history, setting or process of the person's is read.
@MainActor
final class PagePictureTests: XCTestCase {
    func testDrawsScreenHistoryAndHealth() throws {
        guard let path = ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] else { throw XCTSkip("No folder for pictures") }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let pages: [(String, AnyView)] = [
            ("history-full", AnyView(ScreenHistoryPage(state: Self.history, actions: Self.historyActions))),
            ("history-open", AnyView(ScreenHistoryPage(state: Self.history, actions: Self.historyActions, open: "com.apple.Safari"))),
            ("history-map", AnyView(ScreenHistoryPage(state: Self.history, showsMap: .constant(true)))),
            ("history-empty", AnyView(ScreenHistoryPage(state: Self.emptyHistory))),
            ("history-loading", AnyView(ScreenHistoryPage(state: ScreenHistoryState(recording: .recording, rangeLabel: "Last 7 Days")))),
            ("history-failed", AnyView(ScreenHistoryPage(state: Self.failedHistory))),
            ("history-trouble", AnyView(ScreenHistoryPage(state: Self.troubledHistory))),
            ("health-full", Self.health(Self.well)),
            ("health-reading", Self.health(Self.catchingUp)),
            ("health-empty", Self.health(Self.nothingYet)),
            ("health-loading", Self.health(HealthState())),
            ("health-failed", Self.health(Self.failedHealth)),
            ("health-trouble", Self.health(Self.troubledHealth)),
        ]
        for (name, page) in pages {
            for width in [545.0, 825] {
                for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let picture = try XCTUnwrap(Self.picture(of: page, width: width, NSAppearance(named: appearance)!))
                    try picture.write(to: folder.appending(path: "\(name)-\(Int(width))-\(look).png"))
                }
            }
        }
    }

    // MARK: - Made up

    private static func days(_ values: [Int64]) -> [DailyDataPoint] {
        let today = Calendar.current.startOfDay(for: .now)
        return values.enumerated().map {
            DailyDataPoint(date: today.addingTimeInterval(Double($0.offset + 1 - values.count) * 86_400), value: $0.element)
        }
    }

    private static var history: ScreenHistoryState {
        let apps = [("com.apple.Safari", "Safari", 14_400.0), ("com.apple.mail", "Mail", 7_200), ("com.apple.Notes", "Notes", 900)].map {
            AppUsageData(appBundleID: $0.0, appName: $0.1, duration: $0.2, uniqueItemCount: 3, percentage: $0.2 / 22_500)
        }
        return ScreenHistoryState(
            recording: .recording, from: .now.addingTimeInterval(-6 * 86_400), rangeLabel: "Last 7 Days", usage: .ready(apps),
            screenTime: .ready(days([3, 5, 0, 6, 4, 2, 5].map { $0 * 3_600_000 })),
            storageByDay: .ready(days([120, 340, 0, 410, 280, 90, 300].map { $0 * 1_000_000 })),
            days: .ready(DaysRecorded(count: 41, since: .now.addingTimeInterval(-52 * 86_400))), totalStorage: .ready(14_200_000_000),
            captured: .ready(612_000))
    }

    private static var emptyHistory: ScreenHistoryState {
        ScreenHistoryState(
            rangeLabel: "Last 7 Days", usage: .ready([]), screenTime: .ready(days(Array(repeating: 0, count: 7))),
            storageByDay: .ready(days(Array(repeating: 0, count: 7))), days: .ready(DaysRecorded(count: 0)), totalStorage: .ready(0), captured: .ready(0))
    }

    private static var failedHistory: ScreenHistoryState {
        ScreenHistoryState(rangeLabel: "Last 7 Days", usage: .failed, screenTime: .failed, storageByDay: .failed, days: .failed, totalStorage: .failed, captured: .failed)
    }

    private static var troubledHistory: ScreenHistoryState {
        var state = history
        state.recording = .off
        state.stopped = "Recording stopped unexpectedly on 26 Dec 2026 at 14:02. Screen capture stopped unexpectedly."
        return state
    }

    private static var historyActions: ScreenHistoryActions {
        var actions = ScreenHistoryActions()
        actions.windows = { _, _ in
            WindowUsagePage(rows: [WindowUsageData(windowName: "example.com", duration: 3_600, percentage: 0.6, tabCount: 4)], totalCount: 12)
        }
        actions.sessions = { app, offset, _ in
            [AppSessionDetail(
                id: Int64(offset), appBundleID: app.appBundleID, appName: app.appName, startDate: .now.addingTimeInterval(-7_200),
                endDate: .now.addingTimeInterval(-6_000), windowName: "A made-up page")]
        }
        return actions
    }

    private static func health(_ state: HealthState) -> AnyView { AnyView(HealthPage(state: state) { Text("Other processes") }) }

    private static var well: HealthState {
        var state = HealthState()
        let bars = (0..<72).map { $0 % 9 * 4 }
        (state.text, state.unread, state.olderWaiting) = (.waiting("120 older screens wait for power or an idle Mac. New screens are read at once."), 120, 120)
        (state.textHours, state.savedHours, state.redactedHours) = (.ready(bars), .ready(bars), .ready(bars.map { $0 / 6 }))
        state.videoLeft = "About 1 min left."
        (state.labels, state.buffered, state.redactions) = (.waiting("Waiting for power or an idle Mac."), .ready(3), .ready(0))
        state.labelled = .ready(4_812)
        state.descriptions = .ready(statistics(.idle, isEnabled: true))
        state.memory = .ready(.init(now: 310_000_000, average: 280_000_000, peak: 640_000_000))
        state.processor = .ready(.init(now: 2.1, average: 1.4, peak: 18))
        state.measured = 11_400
        state.memoryNow = (0..<60).map { 300_000_000 + $0 % 7 * 4_000_000 }
        state.processorNow = (0..<60).map { 100 + $0 % 11 * 30 }
        return state
    }

    private static var catchingUp: HealthState {
        var state = well
        (state.text, state.unread, state.olderWaiting, state.textLeft) = (.reading, 3_000, 0, "About 2 h 10 min left.")
        return state
    }

    private static var nothingYet: HealthState {
        var state = HealthState()
        let none = Array(repeating: 0, count: 72)
        (state.text, state.labels, state.buffered, state.redactions) = (.upToDate, .noModel, .ready(0), .ready(0))
        (state.textHours, state.savedHours, state.redactedHours) = (.ready(none), .ready(none), .ready(none))
        state.descriptions = .ready(statistics(.disabled, isEnabled: false))
        state.labelled = .ready(0)
        return state
    }

    private static var failedHealth: HealthState {
        var state = HealthState()
        (state.text, state.buffered, state.redactions) = (.unreadable, .failed, .failed)
        (state.textHours, state.savedHours, state.redactedHours) = (.failed, .failed, .failed)
        (state.labels, state.labelled) = (.running, .failed)
        (state.descriptions, state.memory, state.processor) = (.failed, .failed, .failed)
        return state
    }

    private static var troubledHealth: HealthState {
        var state = well
        (state.text, state.restart) = (.stopped("No text has been read since 10:42."), .needsRelaunch)
        (state.interrupted, state.wantsPriority) = (true, true)
        state.descriptions = .ready(statistics(.needsPermission, isEnabled: true))
        return state
    }

    private static func statistics(_ status: SemanticIndexStatus, isEnabled: Bool) -> SemanticIndexStatistics {
        SemanticIndexStatistics(
            indexed: 812, eligibleTotal: 1_040, backfillRequestsToday: 31, dailyBackfillBudget: 600, isEnabled: isEnabled, status: status)
    }

    /// Tall, so that the whole page is in it. 545 and 825 are the page's widths in the small and the usual window.
    private static func picture(of page: AnyView, width: Double, _ appearance: NSAppearance) -> Data? {
        let size = NSSize(width: width, height: 1600)
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.3)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
