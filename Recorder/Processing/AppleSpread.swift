import Foundation
import RecorderDatabase

/// Apple answers few requests a day, so they are spread over the day: first the screens of which nothing near in
/// time is described. Pure.
enum AppleSpread {
    static let far: Int64 = 600_000
    static let near: Int64 = 180_000

    static func key(bundleID: String?, windowName: String?, browserURL: String?) -> String {
        [bundleID, windowName, browserURL].map { $0 ?? "" }.joined(separator: "|")
    }

    /// `waiting` in the order of the queue. First those with no described screen of the same app, title and address
    /// within ten minutes, then within three, then the rest; a screen picked counts as described.
    static func order(
        _ waiting: [SemanticIndexQueries.PendingFrame], described: [SemanticIndexQueries.DescribedContext]
    ) -> [SemanticIndexQueries.PendingFrame] {
        var times: [String: [Int64]] = [:]
        for screen in described {
            times[key(bundleID: screen.bundleID, windowName: screen.windowName, browserURL: screen.browserUrl), default: []]
                .append(screen.createdAtMs)
        }
        var result: [SemanticIndexQueries.PendingFrame] = []
        var rest = waiting
        for distance in [far, near] {
            var left: [SemanticIndexQueries.PendingFrame] = []
            for frame in rest {
                let context = key(bundleID: frame.bundleID, windowName: frame.windowName, browserURL: frame.browserUrl)
                if times[context]?.contains(where: { abs($0 - frame.createdAtMs) <= distance }) == true {
                    left.append(frame)
                } else {
                    result.append(frame)
                    times[context, default: []].append(frame.createdAtMs)
                }
            }
            rest = left
        }
        return result + rest
    }
}
