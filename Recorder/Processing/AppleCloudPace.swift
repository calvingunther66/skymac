import Foundation

/// After three failures in a row Apple is left alone for an hour; after three such hours, until the next day.
struct AppleCloudPace: Codable, Equatable {
    static let defaultsKey = "semanticAppleCloudPace"
    var failures = 0
    var hoursWaited = 0
    var waitUntilMs: Int64 = 0

    mutating func succeeded() { self = AppleCloudPace() }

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
