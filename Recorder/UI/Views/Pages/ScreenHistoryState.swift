import Foundation

/// A value that is read from the history. A failed or running read is shown as that, never as 0.
enum Loadable<Value> {
    case loading
    case ready(Value)
    case failed

    var value: Value? { if case .ready(let value) = self { value } else { nil } }
    var hasFailed: Bool { if case .failed = self { true } else { false } }
}

struct DaysRecorded: Equatable {
    var count: Int
    /// The first of them.
    var since: Date?
}

/// What Screen History shows, as plain values, so that it can be drawn without a history.
struct ScreenHistoryState {
    enum Recording: Equatable {
        case recording, interrupted, off
        case paused(secondsLeft: Int)
    }

    var recording = Recording.off
    /// Why recording ended on its own, until the person has seen it.
    var stopped: String?
    var from = Date.now
    var to = Date.now
    var rangeLabel = ""
    var isDefaultRange = true
    var canGoForward = false
    var usage = Loadable<[AppUsageData]>.loading
    /// Milliseconds for each day.
    var screenTime = Loadable<[DailyDataPoint]>.loading
    /// Bytes added each day.
    var storageByDay = Loadable<[DailyDataPoint]>.loading
    var days = Loadable<DaysRecorded>.loading
    var totalStorage = Loadable<Int64>.loading
    /// Seconds recorded, in all.
    var captured = Loadable<TimeInterval>.loading
}

/// What the page asks for. Each does nothing unless set.
struct ScreenHistoryActions {
    var openTimeline: () -> Void = {}
    var dismissStopped: () -> Void = {}
    var lastDays: (Int) -> Void = { _ in }
    var custom: (Date, Date) -> Void = { _, _ in }
    var shift: (Int) -> Void = { _ in }
    var reload: () -> Void = {}
    var openAt: (Date) -> Void = { _ in }
    /// The timeline, showing one window or website of one app.
    var openWindow: (AppUsageData, WindowUsageData) -> Void = { _, _ in }
    var windows: (AppUsageData, Int) async -> WindowUsagePage? = { _, _ in nil }
    var tabs: (AppUsageData, String) async -> [WindowUsageData]? = { _, _ in nil }
    var sessions: (AppUsageData, Int, Int) async -> [AppSessionDetail]? = { _, _, _ in nil }
}

enum ScreenHistoryWords {
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
        return minutes > 0 ? "\(minutes) min" : "\(Int(seconds)) s"
    }

    static func bytes(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

    /// At the rate of the days shown, today's part of a day among them.
    static func growth(_ points: [DailyDataPoint]) -> String? {
        guard points.count >= 7 else { return nil }
        let month = points.reduce(0) { $0 + $1.value } / Int64(points.count) * 30
        return "About \(bytes(month)) a month at the rate of these \(points.count) days."
    }
}
