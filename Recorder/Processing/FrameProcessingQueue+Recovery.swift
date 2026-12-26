import Foundation
import RecorderDatabase
import RecorderRead
import RecorderShared

/// Keeps the reading going: old screens wait their turn, dropped ones are taken up again, and a stall is ended.
extension FrameProcessingQueue {
    /// Screens older than this are backlog: they wait for power or an idle Mac.
    static let backlogAfter: TimeInterval = 600

    /// Who holds a frame. A worker whose claim was taken away must not write anything.
    struct Claim {
        enum Stage: String {
            case loading = "loading the picture", reading = "recognising text", saving = "saving"
        }
        let token: UInt64
        var stage = Stage.loading
        var since = Date()
    }

    struct ClaimRevoked: Error {}

    public func setBackgroundRule(_ conditions: @escaping @Sendable () -> WorkConditions) { self.conditions = conditions }

    /// The helper that the processing was told to read in.
    public func setReader(_ reader: ReadingHelper) { self.reader = reader }

    var oldWorkHold: BackgroundWork.Hold? { conditions.flatMap { BackgroundWork.hold($0()) } }
    var newSince: Date? { conditions == nil ? nil : Date() - Self.backlogAfter }
    /// Vision failing in this process. With the helper it is the helper that gets replaced.
    var isReadingDegraded: Bool { reader == nil && VisionOCR.isPermanentlyDegraded }

    func claim(_ frameID: Int64) -> UInt64 {
        lastToken += 1
        claims[frameID] = Claim(token: lastToken)
        return lastToken
    }

    func owns(_ frameID: Int64, _ token: UInt64) -> Bool { claims[frameID]?.token == token }

    /// False if the claim is gone. A frame being saved is never taken away.
    func advance(_ frameID: Int64, _ token: UInt64, to stage: Claim.Stage) -> Bool {
        guard owns(frameID, token) else { return false }
        claims[frameID]?.stage = stage
        claims[frameID]?.since = Date()
        return true
    }

    func release(_ frameID: Int64, _ token: UInt64) {
        if owns(frameID, token) { claims[frameID] = nil }
    }

    func noteFinished(_ frameID: Int64) async {
        watch.finished(at: Date())
        framesFailedSinceRead = []
        hangs[frameID] = nil
        await endStall(at: Date())
    }

    private func endStall(at now: Date) async {
        guard let began = stallBegan else { return }
        stallBegan = nil
        await recordStall("end", ["minutes": "\(max(0, Int(now.timeIntervalSince(began) / 60)))"])
    }

    /// The watch and the claims do not age while the Mac sleeps.
    func noteSleep(_ seconds: TimeInterval) {
        watch.slept(seconds)
        for frameID in claims.keys { claims[frameID]?.since += seconds }
    }

    /// Queues pending frames that lost their queue row, only as far as there is room: what does not fit would be
    /// dropped again at once.
    func takeUpDroppedFrames() async {
        do {
            let most = config.maxQueueSize > 0 ? config.maxQueueSize : 1000
            // Some room is left for new screens.
            let room = most - (try await databaseManager.getProcessingQueueRowCount()) - min(50, most / 10)
            guard room > 0 else { return }
            let frameIDs = try await databaseManager.getPendingFrameIDsNotInQueue(limit: min(room, 500))
            guard !frameIDs.isEmpty else { return }
            try await enqueueBatch(frameIDs: frameIDs, priority: -1)
            Log.info("[Queue] Took up \(frameIDs.count) frame(s) that had lost their place", category: .processing)
        } catch {
            Log.warning("[Queue] Could not take up dropped frames: \(error)", category: .processing)
        }
    }

    func watchTick(now: Date = Date()) async {
        guard isRunning else { return }
        await takeUpDroppedFrames()
        // Off or paused by a setting is not a stall.
        guard ocrEnabled, !isPausedForPowerState else {
            watch.finished(at: now)
            await endStall(at: now)
            return
        }
        let since = oldWorkHold == nil ? nil : newSince
        let waiting = (try? await databaseManager.countUnreadFrames(since: since)) ?? 0
        let waitingSince = watch.since
        guard watch.check(now: now, waiting: waiting) else {
            // Nothing that may be read waits any more.
            if waiting == 0 { await endStall(at: now) }
            return
        }

        // A read that is still within its own time limit (the first one may take minutes) is left alone.
        let busy = reader?.isBusy ?? VisionOCR.accurateWarmUp.isWarming
        var reasons = ["workers=\(workers.count)"]
        if isPausedForMemoryPressure { reasons.append("paused for memory") }
        if isReadingDegraded { reasons.append("circuit breaker open") }
        if let hold = oldWorkHold { reasons.append("old screens held: \(hold.rawValue)") }
        if let reader { reasons.append("helper \(reader.state)") }
        reasons += claims.map {
            "frame \($0.key) \($0.value.stage.rawValue) for \(Int(now.timeIntervalSince($0.value.since)))s"
        }.sorted()
        Log.warning(
            "[Queue-Watch] \(waiting) frame(s) wait and none was finished; \(busy ? "still reading" : "starting again") (\(reasons.joined(separator: ", ")))",
            category: .processing)
        if stallBegan == nil {
            stallBegan = waitingSince ?? now - watch.limit
            let reason = isReadingDegraded ? "vision" : isPausedForMemoryPressure ? "memory" : (reader?.pausedUntil != nil ? "helper" : "worker")
            await recordStall("start", ["reason": reason, "waiting": "\(waiting)"])
        }
        if !busy { await restartStalledReading() }
    }

    /// Takes hung frames from their workers, ends the helper and starts new workers.
    func restartStalledReading() async {
        // Only one frame at a time is recognised: the others marked so wait behind it and did not hang.
        let recognised = claims.filter { $0.value.stage == .reading }.min { $0.value.since < $1.value.since }?.key
        for (frameID, claim) in claims where claim.stage != .saving {
            claims[frameID] = nil
            guard claim.stage == .loading || frameID == recognised, Date().timeIntervalSince(claim.since) > 60 else { continue }
            hangs[frameID, default: 0] += 1
            // One frame that hangs every time must not stop the rest for good.
            if hangs[frameID, default: 0] >= 3 {
                Log.error("[Queue-Watch] Frame \(frameID) marked as failed: it never finishes", category: .processing)
                try? await databaseManager.updateFrameProcessingStatus(frameID: frameID, status: FrameProcessingStatus.failed.rawValue)
            }
        }
        await processing.abandonExtraction()
        do {
            try await restartOCRPipeline()
        } catch {
            Log.error("[Queue-Watch] Restart failed: \(error)", category: .processing)
        }
    }

    private func recordStall(_ event: String, _ more: [String: String]) async {
        let fields = more.merging(["event": event]) { a, _ in a }.sorted { $0.key < $1.key }
        let json = "{" + fields.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",") + "}"
        try? await databaseManager.recordMetricEvent(metricType: .ocrStall, metadata: json)
    }

    /// In plain words, why frames are waiting. Nil when there is nothing to say.
    func readingNote(unread: Int, held: Int) -> String? {
        guard ocrEnabled, unread > 0 else { return nil }
        if isPausedForPowerState {
            return pauseOnLowPowerMode && isLowPowerModeEnabled ? "Paused in Low Power Mode." : "Paused: waiting for power."
        }
        if let began = stallBegan {
            return "No text has been read since \(began.formatted(date: .omitted, time: .shortened)). Starting again."
        }
        if let until = reader?.pausedUntil {
            return "Reading failed. Starting again at \(until.formatted(date: .omitted, time: .standard))."
        }
        guard held > 0, let hold = oldWorkHold else { return nil }
        let wait: String =
            switch hold {
            case .lowPowerMode: "until Low Power Mode is off"
            case .hot: "until the Mac cools down"
            case .memory: "until there is more free memory"
            case .lowBattery, .inUse: "for power or an idle Mac"
            }
        return "\(held) older screen\(held == 1 ? " waits" : "s wait") \(wait). New screens are read at once."
    }
}
