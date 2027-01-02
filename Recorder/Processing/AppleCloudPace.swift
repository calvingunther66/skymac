import Foundation

/// After three failures in a row Apple is left alone for an hour; after three such hours, until the next day.
/// A request without an answer in time is one that the next ones are likely to share, so it alone costs an hour, each time.
struct AppleCloudPace: Codable, Equatable {
    static let defaultsKey = "semanticAppleCloudPace"
    var failures = 0
    var hoursWaited = 0
    var waitUntilMs: Int64 = 0

    mutating func succeeded() { self = AppleCloudPace() }

    mutating func timedOut(nowMs: Int64) {
        failures = 0
        waitUntilMs = nowMs + 3_600_000
    }

    mutating func failed(nowMs: Int64) {
        failures += 1
        guard failures >= 3 else { return }
        failures = 0
        if hoursWaited < 3 {
            hoursWaited += 1
            waitUntilMs = nowMs + 3_600_000
        } else {
            hoursWaited = 0
            let next = SemanticQuotaTime.nextUTCMidnight(after: Date(timeIntervalSince1970: Double(nowMs) / 1000))
            waitUntilMs = Int64(next.timeIntervalSince1970 * 1000)
        }
    }
}

/// In another language than English the words for Apple's daily limit are not known: two errors of the command in a
/// row right after an answered request count as it.
struct AppleLimitGuess {
    /// Errors since the last answered request; nil when none was answered or something else went wrong since.
    private var errors: Int?

    mutating func answered() { errors = 0 }

    mutating func failed(exitError: Bool, english: Bool) -> Bool {
        guard exitError, let before = errors else {
            errors = nil
            return false
        }
        errors = before + 1
        return !english && before == 1
    }
}
