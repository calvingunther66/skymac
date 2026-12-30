import Foundation
import RecorderShared
import RecorderDatabase
import RecorderSearch

/// The sweep sends nothing: waiting screens near a described one of the same app get its description where the gate
/// says it fits. It starts at the newest answered request, walks no stretch of time twice for older ones and comes back
/// only for new ones, so it ends. A restart begins again; what got a description is no longer waiting.
extension SemanticIndexer {
    struct Sweep {
        /// Stretches of one app's time still to be walked, newest first, and how far each has got.
        struct Area {
            let bundleID: String
            var fromMs, toMs: Int64
            var before: (createdAtMs: Int64, frameID: Int64) = (.max, .max)
        }
        var areas: [Area] = []
        /// The answered requests already taken up: these rows and all between.
        var newest: Int64?
        var oldest: Int64?
        /// Per app, the stretches already taken up: apart from each other, in order.
        var walked: [String: [ClosedRange<Int64>]] = [:]

        /// Marks `range` as taken up and returns what of it was not yet.
        mutating func take(_ range: ClosedRange<Int64>, of bundleID: String) -> [ClosedRange<Int64>] {
            var fresh: [ClosedRange<Int64>] = [], apart: [ClosedRange<Int64>] = []
            var from = range.lowerBound, low = range.lowerBound, high = range.upperBound
            for old in walked[bundleID] ?? [] {
                guard old.overlaps(range) else {
                    apart.append(old)
                    continue
                }
                if old.lowerBound > from { fresh.append(from...(old.lowerBound - 1)) }
                from = max(from, old.upperBound + 1)
                (low, high) = (min(low, old.lowerBound), max(high, old.upperBound))
            }
            if from <= range.upperBound { fresh.append(from...range.upperBound) }
            walked[bundleID] = (apart + [low...high]).sorted { $0.lowerBound < $1.lowerBound }
            return fresh
        }
    }

    static let sweepSlice = 16
    static let sweepPause = Duration.seconds(2)

    /// The wait between requests, with a slice of the sweep every couple of seconds.
    func rest(_ delay: Duration) async {
        var left = delay
        while left > .zero, !Task.isCancelled {
            let step = min(left, Self.sweepPause)
            try? await Task.sleep(for: step, clock: .continuous)
            left -= step
            if !Task.isCancelled { await sweepOnce() }
        }
    }

    /// One small slice. False: there is nothing to do, or it may not be done now.
    @discardableResult
    func sweepOnce() async -> Bool {
        guard isEnabled, hasReceivedPolicySync, BackgroundWork.hold(conditions()) == nil,
              reloadGate() == .on, let gate else { return false }
        do {
            if sweep.areas.isEmpty { return try await takeUpRequests(spanMs: gate.model.span_ms) }
            try await walk(gate: gate)
            return true
        } catch {
            Log.warning("[SemanticIndexer] Sweep skipped: \(error.localizedDescription)", category: .processing)
            return false
        }
    }

    /// The next answered requests, new ones before old ones, as areas to walk.
    private func takeUpRequests(spanMs: Int64) async throws -> Bool {
        var rows: [(row: Int64, frameIDs: [Int64])] = []
        if let newest = sweep.newest { rows = try await database.answeredSemanticRequests(after: newest, before: nil, limit: 20) }
        // A new description may change what fits nearby, so its stretch is walked again. An older one adds only what is left.
        let areNew = !rows.isEmpty
        if rows.isEmpty { rows = try await database.answeredSemanticRequests(after: nil, before: sweep.oldest, limit: 20) }
        guard !rows.isEmpty else { return false }
        let times = try await database.describedSemanticTimes(frameIDs: rows.flatMap(\.frameIDs))
        let never = SemanticIndexGate.unmeasuredBundleIDs.union(frameGrouper.config.excludedBundleIDs)
        var areas: [Sweep.Area] = []
        // By app and time, so that stretches that overlap become one.
        for (bundleID, at) in times.sorted(by: { ($0.bundleID, $0.createdAtMs) < ($1.bundleID, $1.createdAtMs) }) where !never.contains(bundleID) {
            if let last = areas.last, last.bundleID == bundleID, at - spanMs <= last.toMs {
                areas[areas.count - 1].toMs = at + spanMs
            } else {
                areas.append(Sweep.Area(bundleID: bundleID, fromMs: at - spanMs, toMs: at + spanMs))
            }
        }
        areas = areas.flatMap { area in
            let left = sweep.take(area.fromMs...area.toMs, of: area.bundleID)
            return areNew ? [area] : left.map { Sweep.Area(bundleID: area.bundleID, fromMs: $0.lowerBound, toMs: $0.upperBound) }
        }
        sweep.areas = areas.sorted { $0.toMs > $1.toMs }
        sweep.newest = max(sweep.newest ?? 0, rows.map(\.row).max() ?? 0)
        sweep.oldest = min(sweep.oldest ?? .max, rows.map(\.row).min() ?? .max)
        return true
    }

    private func walk(gate: SemanticIndexGate) async throws {
        guard let area = sweep.areas.first else { return }
        let frames = try await database.selectWaitingSemanticFrames(
            bundleID: area.bundleID, fromMs: area.fromMs, toMs: area.toMs, before: area.before, limit: Self.sweepSlice)
        if frames.count < Self.sweepSlice {
            sweep.areas.removeFirst()
        } else if let last = frames.last {
            sweep.areas[0].before = (last.createdAtMs, last.frameID)
        }
        // What may not be sent gets no copy either.
        let allowed = frames.filter {
            appFilterPolicy.allows(bundleID: $0.bundleID) && CloudIndexingPolicy.denial(bundleID: $0.bundleID, browserURL: $0.browserUrl) == nil
        }
        guard !allowed.isEmpty else { return }
        let byID = Dictionary(allowed.map { ($0.frameID, $0) }, uniquingKeysWith: { first, _ in first })

        var fits: [(group: SemanticFrameGrouper.Group, decision: SemanticIndexGate.Decision, words: String, isApples: Bool)] = []
        var microseconds = 0
        for group in await groupNearIdenticalFrames(allowed) {
            guard let frame = byID[group.representative.frameID],
                  let decision = await gateDecision(for: frame, gate: gate, microseconds: &microseconds),
                  decision.reuse, let source = decision.candidateFrameID,
                  let words = try await database.getSemanticDescription(frameID: source), !words.isEmpty else { continue }
            fits.append((group, decision, words, try await database.isAppleDescribedSemanticFrame(frameID: source)))
        }
        guard !fits.isEmpty else { return }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Named before they are written, in one row for the slice.
        let apples = fits.filter(\.isApples).flatMap { ([$0.group.representative] + $0.group.siblings).map(\.frameID) }
        if !apples.isEmpty { try await nameAppleCopies(apples, nowMs: nowMs) }
        var result = GateResult()
        result.mode = .on
        result.threshold = gate.model.threshold
        result.microseconds = microseconds
        for fit in fits {
            let written = await writeReused(fit.words, to: fit.group, byID: byID, nowMs: nowMs)
            guard written > 0 else { continue }
            result.reusedCount += written
            result.decisions.append((fit.group.representative.frameID, fit.decision))
        }
        await recordGate(result)
        await recordReused(result.reusedCount)
        await vectorEngine.flushPendingPersist()
    }
}
