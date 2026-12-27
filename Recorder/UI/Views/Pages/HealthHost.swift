import RecorderCore
import RecorderShared
import SwiftUI

/// Health with a history behind it. It measures and asks only while the page is shown.
struct HealthHost: View {
    private let coordinator: AppCoordinator
    @StateObject private var viewModel: SystemMonitorViewModel
    @ObservedObject private var monitor = ProcessCPUMonitor.shared
    @State private var hours = (text: Loadable<[Int]>.loading, saved: Loadable<[Int]>.loading, redacted: Loadable<[Int]>.loading)
    @State private var progress: (total: Int, since: Date)?
    @State private var stalledSince: Date?
    @State private var restart = HealthState.Restart.no
    @State private var labels = HealthState.Labels.checking
    @State private var labelled = Loadable<Int>.loading
    @State private var samples: [(memory: Int, processor: Int)] = []

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        _viewModel = StateObject(wrappedValue: SystemMonitorViewModel(coordinator: coordinator))
    }

    var body: some View {
        HealthPage(state: state, actions: actions) {
            ProcessCPUSummaryCard(showsOCRBacklogAttribution: viewModel.shouldShowOCRBacklogAttribution)
            ProcessMemorySummaryCard(
                onRecorderRowToggle: { expanded in
                    DashboardViewModel.recordSystemMonitorMemoryLogToggle(
                        coordinator: coordinator, source: "monitor_memory_log_skymac_row", expanded: expanded)
                },
                showsOCRBacklogAttribution: viewModel.shouldShowOCRBacklogAttribution)
        }
        .onAppear {
            viewModel.startMonitoring()
            monitor.setConsumerVisible(.systemMonitor, isVisible: true)
            DashboardViewModel.recordSystemMonitorOpened(coordinator: coordinator, source: "health_page")
        }
        .onDisappear {
            viewModel.stopMonitoring()
            monitor.setConsumerVisible(.systemMonitor, isVisible: false)
        }
        .task {
            while !Task.isCancelled {
                await readHours()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task {
            while !Task.isCancelled {
                watch()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: monitor.snapshot.latestSampleTimestamp) {
            guard let memory, let processor else { return }
            samples = Array((samples + [(Int(memory.now), Int(processor.now * 100))]).suffix(120))
        }
    }

    private func readHours() async {
        func bars(_ read: () async throws -> [Int: Int]) async -> Loadable<[Int]> {
            do { return .ready(HealthState.bars(try await read())) } catch {
                Log.error("[Health] Failed to read the last 12 hours: \(error)", category: .ui)
                return .failed
            }
        }
        let text = await bars { try await coordinator.getFramesProcessedPerMinute(lastMinutes: 720) }
        let saved = await bars { try await coordinator.getFramesEncodedPerMinute(lastMinutes: 720) }
        let redacted = await bars { try await coordinator.getFramesRewrittenPerMinute(lastMinutes: 720) }
        let count: Loadable<Int>
        do { count = .ready(try await coordinator.getLabelCount()) } catch {
            Log.error("[Health] Failed to count the labels: \(error)", category: .ui)
            count = .failed
        }
        guard !Task.isCancelled else { return }
        hours = (text, saved, redacted)
        labelled = count
    }

    /// Notices a queue that does not move, and what holds the labels back.
    private func watch() {
        let now = Date()
        let unread = viewModel.ocrQueueDepth
        if viewModel.hasStats != true || viewModel.isPausedForBattery || unread <= viewModel.heldCount {
            (progress, stalledSince) = (nil, nil)
        } else if progress?.total != viewModel.ocrTotalProcessed {
            (progress, stalledSince) = ((viewModel.ocrTotalProcessed, now), nil)
        } else if let since = progress?.since, now.timeIntervalSince(since) >= 4 * 60 {
            stalledSince = since
        }
        labels = Self.labelsNow()
    }

    private static func labelsNow() -> HealthState.Labels {
        // The same setting and folder that FrameClassifier reads.
        if settingsStore.string(forKey: "frameClassifierMode") == "off" { return .off }
        let model = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.calvingunther66.skymac/frame-classifier/model.json")
        guard FileManager.default.fileExists(atPath: model.path) else { return .noModel }
        return switch BackgroundWork.hold(BackgroundWork.current()) {
        case nil: .running
        case .lowPowerMode?: .waiting("Waiting until Low Power Mode is off.")
        case .hot?: .waiting("Waiting until the Mac cools down.")
        case .memory?: .waiting("Waiting until there is more free memory.")
        case .lowBattery?, .inUse?: .waiting("Waiting for power or an idle Mac.")
        }
    }

    // skymac's own row of each table, its helpers counted in.
    private var memory: HealthState.Use? {
        let snapshot = monitor.snapshot
        guard let key = snapshot.recorderGroupKey, let row = snapshot.topMemoryProcesses.first(where: { $0.id == key }) else { return nil }
        return HealthState.Use(now: Double(row.currentBytes), average: Double(row.averageBytes), peak: Double(row.peakBytes))
    }

    private var processor: HealthState.Use? {
        let snapshot = monitor.snapshot
        guard let key = snapshot.recorderGroupKey, let row = snapshot.topProcesses.first(where: { $0.id == key }) else { return nil }
        // Peaks are counted per core, the others as a share of the whole Mac.
        let peak = (snapshot.peakPercentByGroup[key] ?? 0) / Double(max(snapshot.logicalCoreCount, 1))
        return HealthState.Use(now: row.currentCapacityPercent, average: row.capacityPercent, peak: peak)
    }

    private var state: HealthState {
        let model = viewModel
        var state = HealthState()
        state.text = HealthState.reading(
            hasStats: model.hasStats, isOn: model.ocrEnabled, isDegraded: model.isOCRDegraded, isPaused: model.isPausedForBattery,
            unread: model.ocrQueueDepth, held: model.heldCount, note: model.readingNote, stalledSince: stalledSince)
        state.unread = model.ocrQueueDepth
        state.olderWaiting = model.heldCount
        state.restart = restart
        state.wantsPriority = model.shouldShowPerformanceNudge
        (state.textLeft, state.videoLeft, state.redactionLeft) = (model.textLeft, model.videoLeft, model.redactionLeft)
        state.textHours = hours.text
        state.savedHours = hours.saved
        state.redactedHours = hours.redacted
        state.labels = labels
        state.labelled = labelled
        state.buffered = model.hasEncodingStats.map { $0 ? .ready(model.encodedQueueDepth) : .failed } ?? .loading
        state.redactions = model.hasStats.map { $0 ? .ready(model.rewriteQueueDepth) : .failed } ?? .loading
        state.interrupted = RecorderHost.shared.isInterrupted
        state.descriptions = model.semanticIndexStats.map { .ready($0) } ?? (model.hasAskedForDescriptions ? .failed : .loading)
        state.memory = memory.map { .ready($0) } ?? .loading
        state.processor = processor.map { .ready($0) } ?? .loading
        state.measured = monitor.snapshot.sampleDurationSeconds
        state.memoryNow = samples.map { $0.memory }
        state.processorNow = samples.map { $0.processor }
        return state
    }

    private var actions: HealthActions {
        HealthActions(
            restartReading: { Task { await restartReading() } },
            relaunch: { AppRelaunch.relaunch() },
            powerSettings: {
                DashboardViewModel.recordSystemMonitorOpenPowerOCRCard(coordinator: coordinator, source: "health_text_reading")
                NotificationCenter.default.post(name: .openSettingsPowerOCRCard, object: nil)
            },
            prioritySettings: {
                DashboardViewModel.recordSystemMonitorOpenPowerOCRPriority(coordinator: coordinator, source: "health_backlog")
                NotificationCenter.default.post(name: .openSettingsPowerOCRPriority, object: nil)
            },
            aiSettings: { NotificationCenter.default.post(name: .openSettingsAI, object: nil) },
            resetMeasures: { monitor.resetSampler() })
    }

    /// Without restarting skymac. If it still stands after a while, only a restart will help.
    private func restartReading() async {
        guard restart != .inFlight else { return }
        restart = .inFlight
        let before = viewModel.ocrTotalProcessed
        do { try await coordinator.restartOCRPipeline() } catch {
            Log.error("[Health] Text reading could not be restarted: \(error)", category: .ui)
        }
        // Two of Vision's 20 second time limits.
        try? await Task.sleep(for: .seconds(25))
        (progress, stalledSince) = (nil, nil)
        guard let stats = await coordinator.getQueueStatistics() else { restart = .no; return }
        let moved = stats.totalProcessed != before || stats.ocrQueueDepth == 0
        restart = stats.isOCRDegraded || !moved ? .needsRelaunch : .no
    }
}
