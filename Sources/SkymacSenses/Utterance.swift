// From DeskDive (src/listen.rs), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import Foundation

/// Joins recognizer results into utterances, ended by a pause.
struct Utterance {
    typealias Instant = ContinuousClock.Instant

    /// Quiet that ends an utterance. Shorter cuts people off mid-thought.
    static let pause = Duration.milliseconds(1200)
    /// How much longer to wait for the recognizer to settle its last words. It does so
    /// by itself, about a second after they end.
    static let settleLimit = Duration.seconds(2)
    /// Nonstop speech is passed on in pieces of about this many bytes.
    static let long = 600

    private var settled = ""
    private var partial = ""
    private var changed: Instant?

    mutating func partial(_ text: String, at now: Instant) {
        guard text.trimmed != partial.trimmed else { return }
        changed = now
        partial = text
    }

    mutating func settle(_ text: String, at now: Instant) {
        partial = ""
        guard !text.trimmed.isEmpty else { return }
        changed = now
        settled = settled.isEmpty ? text.trimmed : settled + " " + text.trimmed
    }

    /// Everything heard so far.
    var soFar: String { (settled + " " + partial.trimmed).trimmed }

    /// The utterance, if it is over. Starts the next one. Without `isSettled` the
    /// recognizer still holds the last words, and would repeat them.
    mutating func take(at now: Instant) -> (text: String, isSettled: Bool)? {
        guard !soFar.isEmpty, let changed else { return nil }
        let isSettled = partial.trimmed.isEmpty
        let isOver =
            isSettled
            ? now >= changed + Self.pause || settled.utf8.count >= Self.long
            : now >= changed + Self.pause + Self.settleLimit
        guard isOver else { return nil }
        defer { self = Utterance() }
        return (soFar, isSettled)
    }
}

/// From 0 to 1. Quiet rooms sit near -55 dB and close speech near -10 dB.
func loudness(_ pcm: [Int16]) -> Double {
    guard !pcm.isEmpty else { return 0 }
    let full = Double(Int16.max)
    let power = pcm.reduce(0) { $0 + pow(Double($1) / full, 2) } / Double(pcm.count)
    let decibels = 10 * log10(max(power, 1e-12))
    return min(max((decibels + 55) / 45, 0), 1)
}

/// Said alone, it ends the listening.
func isStopCommand(_ text: String) -> Bool {
    text.lowercased().split { !$0.isLetter && !$0.isNumber } == ["stop", "listening"]
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
