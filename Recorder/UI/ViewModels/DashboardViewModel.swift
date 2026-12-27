import Combine
import RecorderCore
import RecorderShared
import SwiftUI

struct DashboardAppUsageRangeCacheKey: Hashable {
    let start: Date
    let end: Date

    init(start: Date, end: Date, calendar: Calendar = .current) {
        self.start = calendar.startOfDay(for: start)
        self.end = calendar.startOfDay(for: end)
    }
}

/// What one range of days reads. Each part fails on its own, and a failed one is never 0.
struct DashboardAppUsageRangeSnapshot {
    let usage: Loadable<[AppUsageData]>
    let screenTime: Loadable<[DailyDataPoint]>
    let storage: Loadable<[DailyDataPoint]>

    var isComplete: Bool { usage.value != nil && screenTime.value != nil && storage.value != nil }
}

struct DashboardAppUsageRangeCache {
    let capacity: Int
    private(set) var snapshotsByKey: [DashboardAppUsageRangeCacheKey: DashboardAppUsageRangeSnapshot] = [:]
    private var orderedKeys: [DashboardAppUsageRangeCacheKey] = []

    init(capacity: Int = 100) {
        self.capacity = max(1, capacity)
    }

    var count: Int {
        snapshotsByKey.count
    }

    mutating func snapshot(for key: DashboardAppUsageRangeCacheKey) -> DashboardAppUsageRangeSnapshot? {
        snapshotsByKey[key]
    }

    mutating func insert(_ snapshot: DashboardAppUsageRangeSnapshot, for key: DashboardAppUsageRangeCacheKey) {
        snapshotsByKey[key] = snapshot
        orderedKeys.removeAll { $0 == key }
        orderedKeys.append(key)

        while orderedKeys.count > capacity {
            let evictedKey = orderedKeys.removeFirst()
            snapshotsByKey.removeValue(forKey: evictedKey)
        }
    }

    mutating func removeAll() {
        snapshotsByKey.removeAll()
        orderedKeys.removeAll()
    }
}

/// What Screen History reads from the history. Nothing here runs by itself.
@MainActor
public class DashboardViewModel: ObservableObject {
    @Published private(set) var appUsageRangeStart: Date
    @Published private(set) var appUsageRangeEnd: Date
    @Published private(set) var appUsageRangeLabel: String
    @Published private(set) var isDefaultAppUsageRangeSelected = true

    @Published private(set) var range = DashboardAppUsageRangeSnapshot(usage: .loading, screenTime: .loading, storage: .loading)
    // The whole history, read once each time the page is opened.
    @Published private(set) var days: Loadable<DaysRecorded> = .loading
    @Published private(set) var totalStorage: Loadable<Int64> = .loading
    /// Seconds recorded, in all.
    @Published private(set) var captured: Loadable<TimeInterval> = .loading

    private let coordinator: AppCoordinator
    private var dataSourceObserver: AnyCancellable?
    private static let defaultAppUsageRangeDays = 7
    public nonisolated static let maxAppUsageRangeDays = 31
    private var appUsageRangeCache = DashboardAppUsageRangeCache()
    private var statisticsLoadGeneration: UInt64 = 0
    private var hasReadWholeHistory = false

    public init(coordinator: AppCoordinator) {
        let defaultRange = Self.defaultAppUsageDateRange()
        self.coordinator = coordinator
        self.appUsageRangeStart = defaultRange.start
        self.appUsageRangeEnd = defaultRange.end
        self.appUsageRangeLabel = Self.formatAppUsageRangeLabel(start: defaultRange.start, end: defaultRange.end)
        dataSourceObserver = NotificationCenter.default.publisher(for: .dataSourceDidChange).sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appUsageRangeCache.removeAll()
                self?.hasReadWholeHistory = false
                await self?.load()
            }
        }
    }

    // MARK: - Range

    private static func defaultAppUsageDateRange(
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        let offset = -(defaultAppUsageRangeDays - 1)
        let start = calendar.date(byAdding: .day, value: offset, to: today) ?? today
        return (start: start, end: today)
    }
    private static func normalizedUnboundedAppUsageDateRange(
        start: Date,
        end: Date,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        var startDay = calendar.startOfDay(for: start)
        var endDay = calendar.startOfDay(for: end)

        if endDay < startDay {
            swap(&startDay, &endDay)
        }

        if startDay > today {
            startDay = today
        }
        if endDay > today {
            endDay = today
        }
        if endDay < startDay {
            startDay = endDay
        }

        return (start: startDay, end: endDay)
    }

    static func normalizedAppUsageDateRange(
        start: Date,
        end: Date,
        maxDays: Int = DashboardViewModel.maxAppUsageRangeDays,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> (start: Date, end: Date) {
        let unbounded = normalizedUnboundedAppUsageDateRange(
            start: start,
            end: end,
            calendar: calendar,
            now: now
        )
        let startDay = unbounded.start
        var endDay = unbounded.end

        let boundedMaxDays = max(1, maxDays)
        let maxOffset = boundedMaxDays - 1
        if let maxEnd = calendar.date(byAdding: .day, value: maxOffset, to: startDay),
           endDay > maxEnd {
            endDay = maxEnd
        }

        return (start: startDay, end: endDay)
    }

    static func shouldCacheAppUsageRange(
        start: Date,
        end: Date,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> Bool {
        let today = calendar.startOfDay(for: now)
        let endDay = calendar.startOfDay(for: end)
        return endDay < today
    }

    var canShiftAppUsageRangeForward: Bool {
        let calendar = Calendar.current
        guard let shiftedEnd = calendar.date(byAdding: .day, value: appUsageRangeDaySpan, to: appUsageRangeEnd) else { return false }
        return calendar.startOfDay(for: shiftedEnd) <= calendar.startOfDay(for: Date())
    }

    var appUsageRangeDaySpan: Int {
        let calendar = Calendar.current
        let span = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: appUsageRangeStart), to: calendar.startOfDay(for: appUsageRangeEnd)).day ?? 0
        return max(1, span + 1)
    }

    var appUsageQueryRange: (start: Date, end: Date) {
        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: appUsageRangeStart)
        let endDay = calendar.startOfDay(for: appUsageRangeEnd)
        let endOfDay = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: endDay) ?? endDay
        return (start: startDay, end: max(startDay, min(endOfDay, Date())))
    }

    private static func formatAppUsageRangeLabel(
        start: Date,
        end: Date,
        calendar: Calendar = .current
    ) -> String {
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        let sameDay = calendar.isDate(startDay, inSameDayAs: endDay)
        let sameYear = calendar.isDate(startDay, equalTo: endDay, toGranularity: .year)
        let currentYear = calendar.component(.year, from: Date())
        let includeYear = !sameYear || calendar.component(.year, from: startDay) != currentYear

        let formatter = DateFormatter()
        formatter.dateFormat = includeYear ? "MMM d, yyyy" : "MMM d"

        if sameDay {
            return formatter.string(from: startDay)
        }

        return "\(formatter.string(from: startDay)) - \(formatter.string(from: endDay))"
    }

    /// The last `count` days, today the last. Seven is the usual range.
    func showLastDays(_ count: Int, source: String) async {
        let today = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: 1 - count, to: today) ?? today
        await apply(start: start, end: today, isDefault: count == Self.defaultAppUsageRangeDays, source: source)
    }

    func setAppUsageDateRange(start: Date, end: Date, source: String) async {
        await apply(start: start, end: end, isDefault: false, source: source)
    }

    func shiftAppUsageDateRange(by steps: Int, source: String) async {
        let calendar = Calendar.current
        let days = appUsageRangeDaySpan * steps
        guard steps < 0 || canShiftAppUsageRangeForward,
            let start = calendar.date(byAdding: .day, value: days, to: appUsageRangeStart),
            let end = calendar.date(byAdding: .day, value: days, to: appUsageRangeEnd)
        else { return }
        await apply(start: start, end: end, isDefault: false, source: source)
    }

    private func apply(start: Date, end: Date, isDefault: Bool, source: String) async {
        let normalized = Self.normalizedAppUsageDateRange(start: start, end: end)
        let isSame = Calendar.current.isDate(normalized.start, inSameDayAs: appUsageRangeStart)
            && Calendar.current.isDate(normalized.end, inSameDayAs: appUsageRangeEnd)
        isDefaultAppUsageRangeSelected = isDefault
        guard !isSame else { return }
        appUsageRangeStart = normalized.start
        appUsageRangeEnd = normalized.end
        appUsageRangeLabel = Self.formatAppUsageRangeLabel(start: normalized.start, end: normalized.end)
        DashboardViewModel.recordDateRange(coordinator: coordinator, source: source, start: normalized.start, end: normalized.end)
        await loadRange()
    }

    // MARK: - Loading

    /// The range again, when the person comes back to it and it has today in it. What is shown stays meanwhile.
    func refresh() async {
        guard isDefaultAppUsageRangeSelected || Calendar.current.isDateInToday(appUsageRangeEnd), range.isComplete else { return }
        await loadRange(quietly: true)
    }

    func load() async {
        // A failed read is tried again.
        let hasFailed = [totalStorage.hasFailed, days.hasFailed, captured.hasFailed].contains(true)
        if !hasReadWholeHistory || hasFailed {
            hasReadWholeHistory = true
            async let whole: Void = loadWholeHistory()
            await loadRange()
            await whole
        } else {
            await loadRange()
        }
    }

    private func loadWholeHistory() async {
        do { totalStorage = .ready(try await coordinator.getTotalStorageUsed()) } catch {
            Log.error("[DashboardViewModel] Failed to read the size of the history: \(error)", category: .ui)
            totalStorage = .failed
        }
        do { captured = .ready(try await coordinator.getTotalCapturedDuration()) } catch {
            Log.error("[DashboardViewModel] Failed to read the hours recorded: \(error)", category: .ui)
            captured = .failed
        }
        do {
            // Newest first.
            let dates = try await coordinator.getDistinctDates()
            days = .ready(DaysRecorded(count: dates.count, since: dates.last))
        } catch {
            Log.error("[DashboardViewModel] Failed to read the days recorded: \(error)", category: .ui)
            days = .failed
        }
    }

    private func loadRange(quietly: Bool = false) async {
        statisticsLoadGeneration &+= 1
        let generation = statisticsLoadGeneration
        if isDefaultAppUsageRangeSelected {
            // The day may have changed since the page was opened.
            let fresh = Self.defaultAppUsageDateRange()
            (appUsageRangeStart, appUsageRangeEnd) = (fresh.start, fresh.end)
            appUsageRangeLabel = Self.formatAppUsageRangeLabel(start: fresh.start, end: fresh.end)
        }
        let key = DashboardAppUsageRangeCacheKey(start: appUsageRangeStart, end: appUsageRangeEnd)
        let isPast = Self.shouldCacheAppUsageRange(start: appUsageRangeStart, end: appUsageRangeEnd)
        if isPast, let kept = appUsageRangeCache.snapshot(for: key) {
            range = kept
            return
        }
        if !quietly { range = DashboardAppUsageRangeSnapshot(usage: .loading, screenTime: .loading, storage: .loading) }

        let query = appUsageQueryRange
        var allDays: [Date] = []
        var day = Calendar.current.startOfDay(for: query.start)
        while day <= Calendar.current.startOfDay(for: query.end) {
            allDays.append(day)
            day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        }

        let days = allDays
        async let usage = readUsage(query)
        async let screenTime = readScreenTime(query, days: days)
        async let storage = readStorage(days)
        let snapshot = await DashboardAppUsageRangeSnapshot(usage: usage, screenTime: screenTime, storage: storage)
        guard generation == statisticsLoadGeneration else { return }
        range = snapshot
        if isPast, snapshot.isComplete { appUsageRangeCache.insert(snapshot, for: key) }
    }

    private func readUsage(_ query: (start: Date, end: Date)) async -> Loadable<[AppUsageData]> {
        do {
            let stats = try await coordinator.getAppUsageStats(from: query.start, to: query.end)
            let total = stats.reduce(0) { $0 + $1.duration }
            let names = await resolveAppNames(bundleIDs: stats.map(\.bundleID))
            return .ready(stats.map { stat in
                AppUsageData(
                    appBundleID: stat.bundleID, appName: names[stat.bundleID] ?? Self.fallbackAppName(for: stat.bundleID),
                    duration: stat.duration, uniqueItemCount: stat.uniqueItemCount, percentage: total > 0 ? stat.duration / total : 0)
            }
            .sorted { $0.duration > $1.duration })
        } catch {
            Log.error("[DashboardViewModel] Failed to read time per app: \(error)", category: .ui)
            return .failed
        }
    }

    /// Milliseconds for each day.
    private func readScreenTime(_ query: (start: Date, end: Date), days: [Date]) async -> Loadable<[DailyDataPoint]> {
        do {
            let found = try await coordinator.getDailyScreenTime(from: query.start, to: query.end)
            let byDay = Dictionary(found.map { (Calendar.current.startOfDay(for: $0.date), $0.value) }, uniquingKeysWith: +)
            return .ready(days.map { DailyDataPoint(date: $0, value: byDay[$0] ?? 0) })
        } catch {
            Log.error("[DashboardViewModel] Failed to read screen time: \(error)", category: .ui)
            return .failed
        }
    }

    /// Bytes of video and, estimated, of database added each day.
    private func readStorage(_ days: [Date]) async -> Loadable<[DailyDataPoint]> {
        guard let first = days.first, let last = days.last else { return .ready([]) }
        do {
            let database = try await coordinator.getDailyDBStorageEstimatedBytes(from: first, to: last)
            let byDay = Dictionary(database.map { (Calendar.current.startOfDay(for: $0.date), $0.value) }, uniquingKeysWith: +)
            var points: [DailyDataPoint] = []
            for day in days {
                let video = try await coordinator.getStorageUsedForDateRange(from: day, to: day)
                points.append(DailyDataPoint(date: day, value: video + (byDay[day] ?? 0)))
            }
            return .ready(points)
        } catch {
            Log.error("[DashboardViewModel] Failed to read storage by day: \(error)", category: .ui)
            return .failed
        }
    }

    // MARK: - One app

    /// Nil when they could not be read.
    func getSessionsForApp(bundleID: String, offset: Int, limit: Int) async -> [AppSessionDetail]? {
        let query = appUsageQueryRange
        do {
            let segments = try await coordinator.getSegments(
                bundleID: bundleID, from: query.start, to: query.end, limit: limit, offset: offset)
            let names = await resolveAppNames(bundleIDs: segments.map(\.bundleID))
            return segments.map { segment in
                AppSessionDetail(
                    id: segment.id.value, appBundleID: segment.bundleID,
                    appName: names[segment.bundleID] ?? Self.fallbackAppName(for: segment.bundleID),
                    startDate: segment.startDate, endDate: segment.endDate, windowName: segment.windowName)
            }
        } catch {
            Log.error("[DashboardViewModel] Failed to fetch sessions for app: \(error)", category: .ui)
            return nil
        }
    }

    /// Windows, or for a browser websites. Nil when they could not be read.
    func getWindowUsageForApp(bundleID: String, limit: Int) async -> WindowUsagePage? {
        let query = appUsageQueryRange
        do {
            let stats = try await coordinator.getWindowUsageForApp(bundleID: bundleID, from: query.start, to: query.end, limit: limit)
            let total = stats.first?.totalDuration ?? 0
            let rows = stats.map { stat in
                WindowUsageData(
                    windowName: stat.windowName, isWebsite: stat.isWebsite, duration: stat.duration,
                    percentage: total > 0 ? stat.duration / total : 0, tabCount: stat.tabCount)
            }
            return WindowUsagePage(rows: rows, totalCount: stats.first?.totalCount ?? 0)
        } catch {
            Log.error("[DashboardViewModel] Failed to fetch window usage for app: \(error)", category: .ui)
            return nil
        }
    }

    /// The tabs of one website. Nil when they could not be read.
    func getBrowserTabsForDomain(bundleID: String, domain: String) async -> [WindowUsageData]? {
        let query = appUsageQueryRange
        do {
            let stats = try await coordinator.getBrowserTabUsageForDomain(bundleID: bundleID, domain: domain, from: query.start, to: query.end)
            let total = stats.reduce(0) { $0 + $1.duration }
            return stats.map { stat in
                WindowUsageData(
                    windowName: stat.windowName, browserUrl: stat.browserUrl, isWebsite: true, duration: stat.duration,
                    percentage: total > 0 ? stat.duration / total : 0)
            }
        } catch {
            Log.error("[DashboardViewModel] Failed to fetch browser tabs for domain: \(error)", category: .ui)
            return nil
        }
    }

    private func resolveAppNames(bundleIDs: [String]) async -> [String: String] {
        let uniqueBundleIDs = Array(Set(bundleIDs.filter { !$0.isEmpty }))
        guard !uniqueBundleIDs.isEmpty else { return [:] }

        return await Task.detached(priority: .utility) {
            var resolved: [String: String] = [:]
            resolved.reserveCapacity(uniqueBundleIDs.count)
            for bundleID in uniqueBundleIDs {
                resolved[bundleID] = AppNameResolver.shared.displayName(for: bundleID)
            }
            return resolved
        }.value
    }

    nonisolated private static func fallbackAppName(for bundleID: String) -> String {
        let candidate = bundleID.components(separatedBy: ".").last ?? bundleID
        return candidate.isEmpty ? bundleID : candidate
    }
}

// MARK: - Supporting Types

/// Browser bundle IDs used for browser-specific breakdown behavior (references shared list)
private var browserBundleIDs: Set<String> { AppInfo.browserBundleIDs }

public struct AppUsageData: Identifiable {
    public let id = UUID()
    public let appBundleID: String
    public let appName: String
    public let duration: TimeInterval
    public let uniqueItemCount: Int
    public let percentage: Double

    /// Returns true if this app is a browser
    public var isBrowser: Bool {
        browserBundleIDs.contains(appBundleID)
    }

    /// Display label for the unique item count (e.g. "42 websites" or "15 windows")
    public var uniqueItemLabel: String {
        let itemType = isBrowser ? "website" : "window"
        let plural = uniqueItemCount == 1 ? "" : "s"
        return "\(uniqueItemCount) \(itemType)\(plural)"
    }
}

/// Represents a single session (continuous usage period) for an app
public struct AppSessionDetail: Identifiable {
    public let id: Int64
    public let appBundleID: String
    public let appName: String
    public let startDate: Date
    public let endDate: Date
    public let windowName: String?

    public var duration: TimeInterval {
        endDate.timeIntervalSince(startDate)
    }
}

/// Represents aggregated window usage within an app
public struct WindowUsagePage {
    public let rows: [WindowUsageData]
    public let totalCount: Int

    public init(rows: [WindowUsageData], totalCount: Int) {
        self.rows = rows
        self.totalCount = totalCount
    }
}

public struct WindowUsageData: Identifiable {
    public let id = UUID()
    public let windowName: String?
    public let browserUrl: String?  // Full URL for browser tabs (optional)
    public let isWebsite: Bool      // True for website entries (with browserUrl), false for windowName fallbacks
    public let duration: TimeInterval
    public let percentage: Double
    public let tabCount: Int?

    public init(windowName: String?, browserUrl: String? = nil, isWebsite: Bool = true, duration: TimeInterval, percentage: Double, tabCount: Int? = nil) {
        self.windowName = windowName
        self.browserUrl = browserUrl
        self.isWebsite = isWebsite
        self.duration = duration
        self.percentage = percentage
        self.tabCount = tabCount
    }

    /// Display name for the window (handles nil/empty cases)
    public var displayName: String {
        if let name = windowName, !name.isEmpty {
            return name
        }
        return "Untitled Window"
    }
}

/// Represents a single data point for daily graphs
public struct DailyDataPoint: Identifiable {
    public var id: Date { date }
    public let date: Date
    public let value: Int64

    public init(date: Date, value: Int64) {
        (self.date, self.value) = (date, value)
    }
}
