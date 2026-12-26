import Foundation

/// Notices that frames wait and none gets finished, whatever the cause. Says when to start the reading again,
/// each time after a longer wait, and never stops trying.
struct ProgressWatch {
    var limit: TimeInterval = 300
    var longest: TimeInterval = 3600
    /// When the present wait began. Nil while nothing waits.
    private(set) var since: Date?
    private(set) var restarts = 0

    mutating func finished(at now: Date) { (since, restarts) = (now, 0) }

    mutating func slept(_ seconds: TimeInterval) { since? += seconds }

    /// `waiting` counts only frames that may be read now. True means start the reading again.
    mutating func check(now: Date, waiting: Int) -> Bool {
        guard waiting > 0 else {
            (since, restarts) = (nil, 0)
            return false
        }
        guard let since else {
            self.since = now
            return false
        }
        guard now.timeIntervalSince(since) >= min(limit * pow(2, Double(restarts)), longest) else { return false }
        self.since = now
        restarts += 1
        return true
    }
}
