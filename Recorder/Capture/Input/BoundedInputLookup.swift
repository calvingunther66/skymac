import Foundation
import RecorderShared

/// Runs context lookups one at a time, and never lets one of them hold up the rest.
///
/// Accessibility calls block on the other app. Messaging timeouts bound most of them, but not all:
/// a lookup that never returned used to leave the monitor waiting for it, and every later click,
/// shortcut and typing burst queued up behind it without an error or a counter. So each lookup has
/// a deadline. When it passes, the caller gets the fallback, and the stuck queue is left behind and
/// replaced. Its thread cannot be stopped, so only `maxAbandoned` of them may exist at once; after
/// that, lookups are answered with the fallback until one of the stuck ones returns.
final class BoundedInputLookup: @unchecked Sendable {
    private let deadline: TimeInterval
    private let maxAbandoned: Int
    private let timers = DispatchQueue(label: "skymac.recorder.input-context.deadline", qos: .userInitiated)
    private let lock = NSLock()
    private var lane = Lane()
    private var abandoned = 0
    private var _timeouts = 0

    /// A serial queue and what is waiting in it. The counters are guarded by the owner's lock.
    private final class Lane: @unchecked Sendable {
        let queue = DispatchQueue(label: "skymac.recorder.input-context", qos: .userInitiated)
        var pending = 0
        var isAbandoned = false
    }

    /// Guards the one-time answer of a lookup.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<InputContext, Never>?

        init(_ continuation: CheckedContinuation<InputContext, Never>) {
            self.continuation = continuation
        }

        /// False if it was already answered.
        @discardableResult
        func give(_ context: InputContext) -> Bool {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: context)
            return waiting != nil
        }

        var isGiven: Bool {
            lock.lock()
            defer { lock.unlock() }
            return continuation == nil
        }
    }

    init(deadline: TimeInterval = 2.5, maxAbandoned: Int = 3) {
        self.deadline = deadline
        self.maxAbandoned = maxAbandoned
    }

    /// Lookups that ran out of time since launch.
    var timeouts: Int {
        lock.lock()
        defer { lock.unlock() }
        return _timeouts
    }

    /// - Parameter lookup: gets true when others are waiting, so it can do less.
    func run(
        _ lookup: @escaping @Sendable (_ busy: Bool) -> InputContext,
        onTimeout fallback: @escaping @Sendable () -> InputContext
    ) async -> InputContext {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation)

            lock.lock()
            guard abandoned < maxAbandoned else {
                lock.unlock()
                answer.give(fallback())
                return
            }
            let lane = self.lane
            lane.pending += 1
            let busy = lane.pending > 1
            lock.unlock()

            lane.queue.async { [self] in
                // Skipped if the wait for its turn used up its time.
                let context = answer.isGiven ? nil : lookup(busy)
                finish(lane)
                if let context { answer.give(context) }
            }
            timers.asyncAfter(deadline: .now() + deadline) { [self] in
                guard !answer.isGiven else { return }
                abandon(lane)
                answer.give(fallback())
            }
        }
    }

    private func finish(_ lane: Lane) {
        lock.lock()
        defer { lock.unlock() }
        lane.pending -= 1
        // The stuck call came back after all, and its queue has drained.
        if lane.isAbandoned, lane.pending == 0 { abandoned -= 1 }
    }

    private func abandon(_ lane: Lane) {
        lock.lock()
        _timeouts += 1
        // Empty: the lookup came back just now, so nothing is stuck.
        let isFirst = !lane.isAbandoned && lane.pending > 0
        if isFirst {
            lane.isAbandoned = true
            abandoned += 1
            if self.lane === lane { self.lane = Lane() }
        }
        let count = abandoned
        lock.unlock()
        if isFirst {
            Log.warning(
                "[InputEventMonitor] An accessibility lookup did not return within \(deadline) s; continuing without it (\(count) stuck)",
                category: .capture
            )
        }
    }
}
