import RecorderCore
import RecorderProcessing
import RecorderShared
import SwiftUI

// What Health reads once a second while it is shown.

// MARK: - Data Point

struct ProcessingDataPoint: Identifiable {
    let id = UUID()
    let minute: Date
    let count: Int

    var timeLabel: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm"
        return formatter.string(from: minute)
    }
}

/// Shared rolling history state for a pipeline card.
/// Supports both delayed historical bucket snapshots and live cumulative-total deltas.
private struct ActivityPipelineHistory {
    let windowMinutes: Int
    var history: [ProcessingDataPoint]

    private var minuteCounts: [Int: Int] = [:]
    private var previousTotal = 0

    init(windowMinutes: Int, now: Date = Date()) {
        self.windowMinutes = windowMinutes

        let nowKey = Self.minuteKey(for: now)
        self.history = (0..<windowMinutes).reversed().map { minutesAgo in
            let key = nowKey - minutesAgo
            return ProcessingDataPoint(minute: Self.date(fromMinuteKey: key), count: 0)
        }
    }

    var completedInWindow: Int {
        history.reduce(0) { $0 + $1.count }
    }

    mutating func mergeHistoricalCounts(_ counts: [Int: Int], now: Date = Date()) {
        let nowKey = Self.minuteKey(for: now)
        for (minuteOffset, count) in counts where minuteOffset >= 0 && minuteOffset < windowMinutes {
            let minuteKey = nowKey - minuteOffset
            if minuteOffset == 0 {
                // Historical fetches can arrive after live observations have already recorded
                // current-minute progress. Keep the higher count so the bar never moves backward.
                minuteCounts[minuteKey] = max(minuteCounts[minuteKey] ?? 0, count)
            } else {
                minuteCounts[minuteKey] = count
            }
        }
        rebuildHistory(nowKey: nowKey)
    }

    mutating func recordObservedTotal(_ total: Int, now: Date = Date()) {
        let newlyCompleted = total - previousTotal
        if previousTotal > 0 && newlyCompleted > 0 {
            let currentKey = Self.minuteKey(for: now)
            minuteCounts[currentKey, default: 0] += newlyCompleted
        }
        previousTotal = total
        rebuildHistory(nowKey: Self.minuteKey(for: now))
    }

    private mutating func rebuildHistory(nowKey: Int) {
        history = (0..<windowMinutes).reversed().map { minutesAgo in
            let key = nowKey - minutesAgo
            return ProcessingDataPoint(
                minute: Self.date(fromMinuteKey: key),
                count: minuteCounts[key] ?? 0
            )
        }

        let cutoffKey = nowKey - (windowMinutes + 1)
        minuteCounts = minuteCounts.filter { $0.key > cutoffKey }
    }

    private static func minuteKey(for date: Date) -> Int {
        Int(date.timeIntervalSince1970 / 60)
    }

    private static func date(fromMinuteKey key: Int) -> Date {
        Date(timeIntervalSince1970: Double(key) * 60)
    }
}

// MARK: - ViewModel

protocol SystemMonitorDataProviding: AnyObject {
    func getQueueStatistics() async -> QueueStatistics?
    func getFramesProcessedPerMinute(lastMinutes: Int) async throws -> [Int: Int]
    func getFramesEncodedPerMinute(lastMinutes: Int) async throws -> [Int: Int]
    func getFramesRewrittenPerMinute(lastMinutes: Int) async throws -> [Int: Int]
    func getEncodingStatistics() async -> (
        queueDepth: Int,
        pendingCount: Int
    )?
    func getCurrentPowerState() -> (source: PowerStateMonitor.PowerSource, isPaused: Bool)
    func getSemanticIndexStatistics() async -> SemanticIndexStatistics?
    var isSystemMonitorRecordingActive: Bool { get }
}

extension AppCoordinator: SystemMonitorDataProviding {
    nonisolated var isSystemMonitorRecordingActive: Bool {
        statusHolder.status.isRunning
    }

}

@MainActor
class SystemMonitorViewModel: ObservableObject {
    #if DEBUG
    private enum DebugDefaultsKey {
        static let ocrPendingCount = "debugSystemMonitorPendingCount"
        static let ocrProcessingCount = "debugSystemMonitorProcessingCount"
        static let ocrQueueDepth = "debugSystemMonitorQueueDepth"
    }
    #endif

    // Queue stats
    @Published var ocrQueueDepth: Int = 0
    @Published var readingNote: String?
    @Published private(set) var heldCount = 0
    /// Nil until the first answer, false when there was none.
    @Published private(set) var hasStats: Bool?
    @Published private(set) var isOCRDegraded = false
    @Published private(set) var hasEncodingStats: Bool?
    @Published private(set) var hasAskedForDescriptions = false
    @Published var ocrPendingCount: Int = 0
    @Published var ocrProcessingCount: Int = 0
    @Published var encodedQueueDepth: Int = 0
    @Published var encodedPendingCount: Int = 0
    @Published var rewriteQueueDepth: Int = 0
    @Published var rewritePendingCount: Int = 0
    @Published var rewriteProcessingCount: Int = 0
    @Published var ocrTotalProcessed: Int = 0
    @Published var totalRewritten: Int = 0
    @Published var ocrEnabled: Bool = true
    @Published var isPausedForBattery: Bool = false
    @Published var powerSource: PowerStateMonitor.PowerSource = .unknown
    @Published var ocrProcessingLevel: Int = 3
    @Published var pauseOnBatterySetting: Bool = false
    @Published var pauseOnLowPowerModeSetting: Bool = false
    @Published var isRecordingActive: Bool = false
    @Published var semanticIndexStats: SemanticIndexStatistics? = nil

    // Chart data
    @Published private var ocrHistoryState = ActivityPipelineHistory(windowMinutes: 30)
    @Published private var encodingHistoryState = ActivityPipelineHistory(windowMinutes: 15)
    @Published private var rewriteHistoryState = ActivityPipelineHistory(windowMinutes: 15)
    private let dataProvider: any SystemMonitorDataProviding
    private var monitoringTask: Task<Void, Never>?
    private var historicalLoadTask: Task<Void, Never>?

    private var ocrQueueDepthSamples: [(timestamp: Date, depth: Int)] = []
    private let backlogNudgeThreshold = 100
    private let queueDepthSampleWindowSeconds: TimeInterval = 45
    private let minimumQueueTrendWindowSeconds: TimeInterval = 12
    private let queueDepthGrowthEpsilonPerMinute: Double = 0.5

    convenience init(coordinator: AppCoordinator) {
        self.init(dataProvider: coordinator)
    }

    init(dataProvider: any SystemMonitorDataProviding) {
        self.dataProvider = dataProvider
    }

    var ocrHistoryWindowMinutes: Int { ocrHistoryState.windowMinutes }
    var encodingHistoryWindowMinutes: Int { encodingHistoryState.windowMinutes }
    var rewriteHistoryWindowMinutes: Int { rewriteHistoryState.windowMinutes }

    var ocrProcessingHistory: [ProcessingDataPoint] { ocrHistoryState.history }
    var encodingHistory: [ProcessingDataPoint] { encodingHistoryState.history }
    var rewriteHistory: [ProcessingDataPoint] { rewriteHistoryState.history }

    /// Total frames processed in the current OCR history window (sum of history)
    var ocrProcessedLast30Min: Int {
        ocrHistoryState.completedInWindow
    }

    var rewrittenLast30Min: Int {
        rewriteHistoryState.completedInWindow
    }

    var encodedLast30Min: Int {
        encodingHistoryState.completedInWindow
    }

    var rewriteStatusColor: Color {
        rewriteProcessingCount > 0 ? .recorderGood : .recorderMuted
    }

    var rewriteStatusBadgeText: String {
        rewriteProcessingCount > 0 ? "Rewriting" : "Idle"
    }

    private func recentCompletionRateFramesPerMinute(for history: [ProcessingDataPoint]) -> Double? {
        let recentProcessed = history.suffix(5).reduce(0) { $0 + $1.count }
        let minutesOfData = min(5, history.count)
        guard recentProcessed > 0, minutesOfData > 0 else { return nil }
        return Double(recentProcessed) / Double(minutesOfData)
    }

    private var recentQueueDepthChangePerMinute: Double? {
        Self.queueDepthChangePerMinute(
            samples: ocrQueueDepthSamples,
            minimumObservationWindow: minimumQueueTrendWindowSeconds
        )
    }

    private var effectiveOCRDrainRateFramesPerMinute: Double? {
        guard let processingRate = recentCompletionRateFramesPerMinute(for: ocrProcessingHistory) else { return nil }
        guard isRecordingActive else {
            return processingRate
        }

        // When recording is active, infer net drain from actual queue behavior instead of
        // configured capture interval. Dedup/app filters can make theoretical capture rate wrong.
        if let queueDepthChange = recentQueueDepthChangePerMinute {
            return -queueDepthChange
        }

        // Not enough queue-depth samples yet; fall back to processing rate temporarily.
        return processingRate
    }

    var isBacklogGrowingAtCurrentRates: Bool {
        guard ocrQueueDepth > 0,
              isRecordingActive,
              let queueDepthChange = recentQueueDepthChangePerMinute else {
            return false
        }
        return queueDepthChange > queueDepthGrowthEpsilonPerMinute
    }

    private func leftText(_ count: Int, at perMinute: Double?) -> String? {
        guard count > 0, let perMinute, perMinute > 0 else { return nil }
        return "About \(ScreenHistoryWords.duration(max(60, Double(count) / perMinute * 60))) left."
    }

    /// Of the screens that may be read now: the older ones that are held back are not counted.
    var textLeft: String? {
        guard ocrEnabled, !isPausedForBattery, ocrQueueDepth > heldCount else { return nil }
        if isBacklogGrowingAtCurrentRates { return "The backlog is growing." }
        return leftText(ocrQueueDepth - heldCount, at: effectiveOCRDrainRateFramesPerMinute)
    }

    var videoLeft: String? { leftText(encodedQueueDepth, at: recentCompletionRateFramesPerMinute(for: encodingHistory)) }

    var redactionLeft: String? { leftText(rewriteQueueDepth, at: recentCompletionRateFramesPerMinute(for: rewriteHistory)) }

    var shouldShowPerformanceNudge: Bool {
        ocrEnabled &&
        !isPausedForBattery &&
        ocrQueueDepth >= backlogNudgeThreshold &&
        ocrProcessingLevel == 3 &&
        !pauseOnBatterySetting &&
        !pauseOnLowPowerModeSetting
    }

    var shouldShowOCRBacklogAttribution: Bool {
        ocrEnabled &&
        !isPausedForBattery &&
        ocrProcessingCount > 0
    }

    func startMonitoring() {
        monitoringTask?.cancel()
        historicalLoadTask?.cancel()

        monitoringTask = Task {
            while !Task.isCancelled {
                await updateStats()
                try? await Task.sleep(for: .seconds(1), clock: .continuous)
            }
        }

        historicalLoadTask = Task {
            await loadHistoricalData()
        }
    }

    func stopMonitoring() {
        monitoringTask?.cancel()
        historicalLoadTask?.cancel()
        monitoringTask = nil
        historicalLoadTask = nil
    }

    private func loadHistoricalData() async {
        if let historicalCounts = try? await dataProvider.getFramesProcessedPerMinute(
            lastMinutes: ocrHistoryWindowMinutes
        ), !Task.isCancelled {
            ocrHistoryState.mergeHistoricalCounts(historicalCounts)
        }

        if let rewriteCounts = try? await dataProvider.getFramesRewrittenPerMinute(
            lastMinutes: rewriteHistoryWindowMinutes
        ), !Task.isCancelled {
            rewriteHistoryState.mergeHistoricalCounts(rewriteCounts)
        }
    }

    private func updateStats() async {
        let defaults = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard

        // Get queue statistics
        let stats = await dataProvider.getQueueStatistics()
        hasStats = stats != nil
        if let stats {
            isOCRDegraded = stats.isOCRDegraded
            ocrQueueDepth = stats.ocrQueueDepth
            readingNote = stats.readingNote
            heldCount = stats.heldCount
            ocrPendingCount = stats.ocrPendingCount
            ocrProcessingCount = stats.ocrProcessingCount
            rewriteQueueDepth = stats.rewriteQueueDepth
            rewritePendingCount = stats.rewritePendingCount
            rewriteProcessingCount = stats.rewriteProcessingCount

            ocrTotalProcessed = stats.totalProcessed
            totalRewritten = stats.totalRewritten

            ocrHistoryState.recordObservedTotal(stats.totalProcessed)
            rewriteHistoryState.recordObservedTotal(stats.totalRewritten)
        }

        let encodingStats = await dataProvider.getEncodingStatistics()
        hasEncodingStats = encodingStats != nil
        if let encodingStats {
            encodedQueueDepth = encodingStats.queueDepth
            encodedPendingCount = encodingStats.pendingCount
        }

        if let encodedCounts = try? await dataProvider.getFramesEncodedPerMinute(
            lastMinutes: encodingHistoryWindowMinutes
        ), !Task.isCancelled {
            encodingHistoryState.mergeHistoricalCounts(encodedCounts)
        }

        #if DEBUG
        applyDebugQueueOverrides(defaults: defaults)
        #endif
        recordQueueDepthSample(ocrQueueDepth)

        // Get power state
        let powerState = dataProvider.getCurrentPowerState()
        powerSource = powerState.source
        isPausedForBattery = powerState.isPaused

        // Get OCR power settings snapshot from defaults to keep the nudge logic aligned
        // with the power configuration shown in Settings.
        let powerSettings = OCRPowerSettingsSnapshot.fromDefaults(defaults)
        ocrEnabled = powerSettings.ocrEnabled
        isRecordingActive = dataProvider.isSystemMonitorRecordingActive
        ocrProcessingLevel = min(max(powerSettings.processingLevel, 1), 5)
        pauseOnBatterySetting = powerSettings.pauseOnBattery
        pauseOnLowPowerModeSetting = powerSettings.pauseOnLowPowerMode

        semanticIndexStats = await dataProvider.getSemanticIndexStatistics()
        hasAskedForDescriptions = true
    }

    #if DEBUG
    private func applyDebugQueueOverrides(defaults: UserDefaults) {
        let pendingOverride = (defaults.object(forKey: DebugDefaultsKey.ocrPendingCount) as? NSNumber)?.intValue
        let processingOverride = (defaults.object(forKey: DebugDefaultsKey.ocrProcessingCount) as? NSNumber)?.intValue
        let queueDepthOverride = (defaults.object(forKey: DebugDefaultsKey.ocrQueueDepth) as? NSNumber)?.intValue

        if let pendingOverride {
            ocrPendingCount = max(pendingOverride, 0)
        }

        if let processingOverride {
            ocrProcessingCount = max(processingOverride, 0)
        }

        if let queueDepthOverride {
            ocrQueueDepth = max(queueDepthOverride, 0)
        } else if pendingOverride != nil || processingOverride != nil {
            ocrQueueDepth = max(ocrPendingCount + ocrProcessingCount, 0)
        }
    }
    #endif

    private func recordQueueDepthSample(_ depth: Int, at timestamp: Date = Date()) {
        ocrQueueDepthSamples.append((timestamp: timestamp, depth: max(depth, 0)))
        let cutoff = timestamp.addingTimeInterval(-queueDepthSampleWindowSeconds)
        ocrQueueDepthSamples.removeAll { $0.timestamp < cutoff }
    }

    static func queueDepthChangePerMinute(
        samples: [(timestamp: Date, depth: Int)],
        minimumObservationWindow: TimeInterval = 12
    ) -> Double? {
        guard let oldestSample = samples.first,
              let newestSample = samples.last else {
            return nil
        }

        let elapsedSeconds = newestSample.timestamp.timeIntervalSince(oldestSample.timestamp)
        guard elapsedSeconds >= minimumObservationWindow else {
            return nil
        }

        let depthDelta = Double(newestSample.depth - oldestSample.depth)
        return depthDelta / (elapsedSeconds / 60.0)
    }
}
