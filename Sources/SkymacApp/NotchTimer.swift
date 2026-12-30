import Foundation

/// The notch's one timer. It goes by the wall clock, so that sleep counts.
enum NotchTimer: Equatable {
    case none
    /// Until then.
    case running(Date)
    /// With so many seconds left.
    case paused(TimeInterval)
    /// It ended then, and they have not clicked it away.
    case over(Date)

    static let presets = [5, 15, 25, 45], range = 1...180
    /// How long "Time is up" stays once it was seen.
    static let stays = 600.0
    static var longest: TimeInterval { Double(range.upperBound) * 60 }

    /// From the one setting: a date is the end, a number what is left of a paused one.
    init(stored: Any?, now: Date) {
        self =
            switch stored {
            case let end as Date: end > now ? .running(end) : .over(end)
            case let left as Double where left > 0: .paused(min(left, Self.longest))
            default: .none
            }
    }

    var stored: Any? {
        switch self {
        case .none: nil
        case .running(let end), .over(let end): end
        case .paused(let left): left
        }
    }

    /// Nil unless it runs or is paused.
    func left(at now: Date) -> TimeInterval? {
        switch self {
        case .running(let end): max(end.timeIntervalSince(now), 0)
        case .paused(let left): left
        case .none, .over: nil
        }
    }

    /// Whole minutes, so that the last one is "1 min".
    static func minutes(_ left: TimeInterval) -> Int { max(Int((left / 60).rounded(.up)), 1) }

    static func clock(_ left: TimeInterval) -> String {
        let seconds = max(Int(left.rounded(.up)), 0)
        return "\(seconds / 60):\(seconds % 60 < 10 ? "0" : "")\(seconds % 60)"
    }

    static func spoken(_ left: TimeInterval) -> String { "\(minutes(left)) minute\(minutes(left) == 1 ? "" : "s") left" }
}
