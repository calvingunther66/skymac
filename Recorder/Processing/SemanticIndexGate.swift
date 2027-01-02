import Foundation

/// Decides whether a pending screen can reuse a description that the cloud model already wrote for an earlier screen
/// of the same app, instead of asking for a new one. Pure value logic: no I/O, no clock.
///
/// The model is trained and measured by `ml/index-gate` in the skymac repository. `features(of:against:)` must compute
/// exactly what `index_gate/features.py` computes; `SemanticIndexGateTests` checks both against the same fixture.
///
/// Works after `SemanticFrameGrouper`: the grouper merges near-identical captures within minutes, the gate looks at up
/// to a day of described screens and also accepts screens that changed in ways that do not change the description.
struct SemanticIndexGate: Sendable {

    enum Mode: String, Sendable {
        case off
        /// Decide and record the decision, but ask the cloud model as before.
        case shadow
        case on
    }

    /// Apps the model was never measured on: its training data leaves out terminals for privacy, and "unknown" is not
    /// one app, so its screens say nothing about each other.
    static let unmeasuredBundleIDs: Set<String> = [
        "unknown", "",
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "io.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "co.zeit.hyper"
    ]

    // MARK: - Screens

    struct Screen: Sendable {
        let frameID: Int64
        let createdAtMs: Int64
        let segmentID: Int64
        let windowName: String
        let browserURL: String
        /// Hashed words on screen; the lowest bit says "contains a digit".
        let tokens: Set<UInt64>
        /// Words of the description that are also on screen (empty when there is no description).
        let quotes: Set<UInt64>
        let descriptionTokenCount: Int
        let backReferenceCount: Int

        init(
            frameID: Int64, createdAtMs: Int64, segmentID: Int64, windowName: String?, browserURL: String?,
            ocrTexts: [String?], description: String? = nil
        ) {
            self.frameID = frameID
            self.createdAtMs = createdAtMs
            self.segmentID = segmentID
            self.windowName = windowName ?? ""
            self.browserURL = browserURL ?? ""
            var tokens = Set<UInt64>()
            for text in ocrTexts { SemanticIndexGate.addTokens(of: text ?? "", to: &tokens) }
            self.tokens = tokens
            var words = Set<UInt64>()
            SemanticIndexGate.addTokens(of: description ?? "", to: &words)
            quotes = words.intersection(tokens)
            descriptionTokenCount = words.count
            backReferenceCount = words.intersection(SemanticIndexGate.backReferences).count
        }
    }

    /// Words that point at a neighbouring screen ("remains unchanged"), which make a description a poor one to reuse.
    private static let backReferences: Set<UInt64> = {
        var words = Set<UInt64>()
        addTokens(of: """
            unchanged remains remain continues continue continuing still same previous identical again now returns returned
            """, to: &words)
        return words
    }()

    /// Lowercased runs of letters, marks and numbers of at least three code points, hashed (FNV-1a).
    static func addTokens(of text: String, to result: inout Set<UInt64>) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var length = 0
        var hasDigit = false
        func finish() {
            if length >= 3 { result.insert(hash & ~1 | (hasDigit ? 1 : 0)) }
            hash = 0xcbf2_9ce4_8422_2325
            length = 0
            hasDigit = false
        }
        for scalar in text.lowercased().unicodeScalars {
            let value = scalar.value
            let isDigit = value >= 48 && value <= 57
            let isWord = value < 128 ? (isDigit || (value >= 97 && value <= 122)) : isWordScalar(scalar)
            guard isWord else {
                if length > 0 { finish() }
                continue
            }
            hash = (hash ^ UInt64(value)) &* 0x100_0000_01b3
            length += 1
            hasDigit = hasDigit || isDigit
        }
        finish()
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    // MARK: - Features

    /// Order matters: the model file must list exactly these names.
    static let screenFeatures = [
        "jaccard", "new_covered", "old_covered", "rare_jaccard", "rare_new_covered", "new_rare_mass", "new_words",
        "new_numbers", "tokens_new", "tokens_old", "described_visible", "described_visible_rare", "described_quotes",
        "description_tokens", "refers_back", "same_title", "same_url", "same_segment", "log_seconds", "pool_size"
    ]
    /// Always missing for now. A model that uses one of them is refused until this file can compute it.
    static let eventFeatures = [
        "clicks", "typed_keys", "scrolls", "shortcuts", "app_switches", "seconds_since_action", "action_in_window"
    ]

    /// One row per pool member. Missing values are NaN.
    static func features(of new: Screen, against pool: [Screen]) -> [[Double]] {
        // How many of these screens show a word: menus and sidebars are on all of them and should count for little.
        var counts: [UInt64: Int] = [:]
        counts.reserveCapacity(new.tokens.count * 4)
        for token in new.tokens { counts[token, default: 0] += 1 }
        for screen in pool { for token in screen.tokens { counts[token, default: 0] += 1 } }
        let weightByCount = (0...(pool.count + 1)).map { 0.1 + log(Double(pool.count + 10) / Double($0 + 9)) }
        func weight(_ token: UInt64) -> Double { weightByCount[counts[token] ?? 0] }
        func ratio(_ a: Double, _ b: Double) -> Double { b > 0 ? a / b : 0 }

        let newWeight = new.tokens.reduce(0) { $0 + weight($1) }
        let newNumbers = new.tokens.reduce(0) { $0 + Int($1 & 1) }
        let newCount = Double(new.tokens.count)

        return pool.map { old in
            var both = 0, bothNumbers = 0
            var bothWeight = 0.0, oldWeight = 0.0
            for token in old.tokens {
                let w = weight(token)
                oldWeight += w
                if new.tokens.contains(token) {
                    both += 1
                    bothNumbers += Int(token & 1)
                    bothWeight += w
                }
            }
            var visible = 0
            var visibleWeight = 0.0, quotesWeight = 0.0
            for token in old.quotes {
                let w = weight(token)
                quotesWeight += w
                if new.tokens.contains(token) {
                    visible += 1
                    visibleWeight += w
                }
            }
            let shared = Double(both), oldCount = Double(old.tokens.count)
            let hasQuotes = !old.quotes.isEmpty
            let hasURLs = !old.browserURL.isEmpty && !new.browserURL.isEmpty
            let row: [Double] = [
                ratio(shared, newCount + oldCount - shared),
                ratio(shared, newCount),
                ratio(shared, oldCount),
                ratio(bothWeight, newWeight + oldWeight - bothWeight),
                ratio(bothWeight, newWeight),
                log1p(max(newWeight - bothWeight, 0)),
                log1p(Double((new.tokens.count - newNumbers) - (both - bothNumbers))),
                log1p(Double(newNumbers - bothNumbers)),
                log1p(newCount),
                log1p(oldCount),
                hasQuotes ? Double(visible) / Double(old.quotes.count) : .nan,
                hasQuotes ? visibleWeight / quotesWeight : .nan,
                log1p(Double(old.quotes.count)),
                log1p(Double(old.descriptionTokenCount)),
                log1p(Double(old.backReferenceCount)),
                old.windowName == new.windowName ? 1 : 0,
                hasURLs ? (old.browserURL == new.browserURL ? 1 : 0) : .nan,
                old.segmentID == new.segmentID ? 1 : 0,
                log1p(Double(abs(new.createdAtMs - old.createdAtMs)) / 1000),
                Double(pool.count)
            ]
            return row + eventFeatures.map { _ in Double.nan }
        }
    }

    // MARK: - Model

    enum ModelError: Error { case unsupported(String) }

    /// Logistic regression, one weight per feature (`index_gate/model.py` writes the file). A missing feature counts as
    /// average, so it has no influence.
    struct Model: Decodable, Sendable {
        let format: Int
        let features: [String]
        let weight: [Double]
        let mean: [Double]
        let scale: [Double]
        let bias: Double
        let threshold: Double
        let pool: Int
        let span_ms: Int64
        let min_tokens: Int

        static let maximumFileBytes = 1_000_000

        init(contentsOf url: URL) throws {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
            guard size <= Self.maximumFileBytes else { throw ModelError.unsupported("size") }
            self = try JSONDecoder().decode(Model.self, from: Data(contentsOf: url))
            try validate()
        }

        func validate() throws {
            func require(_ condition: Bool, _ what: String) throws {
                if !condition { throw ModelError.unsupported(what) }
            }
            let screenCount = SemanticIndexGate.screenFeatures.count
            try require(format == 1, "format")
            try require(features == SemanticIndexGate.screenFeatures + SemanticIndexGate.eventFeatures, "features")
            try require([weight, mean, scale].allSatisfy { $0.count == features.count && $0.allSatisfy(\.isFinite) }, "numbers")
            try require(scale.allSatisfy { $0 > 0 } && bias.isFinite, "numbers")
            try require(weight.contains { $0 != 0 }, "weights")
            try require(weight[screenCount...].allSatisfy { $0 == 0 }, "input events")
            try require(threshold > 0 && threshold <= 1, "threshold")
            try require((1...200).contains(pool) && (1...604_800_000).contains(span_ms) && min_tokens >= 1, "limits")
        }

        /// Calibrated probability that the cloud model would say essentially the same as the candidate's description.
        func score(_ x: [Double]) -> Double {
            var sum = bias
            for i in weight.indices where !x[i].isNaN {
                sum += weight[i] * (x[i] - mean[i]) / scale[i]
            }
            return 1 / (1 + exp(-sum))
        }
    }

    // MARK: - Decision

    struct Decision: Sendable, Equatable {
        /// Frame whose description fits best; nil when there was nothing to compare with.
        let candidateFrameID: Int64?
        let score: Double
        let reuse: Bool

        static let ask = Decision(candidateFrameID: nil, score: 0, reuse: false)
    }

    let model: Model

    func decide(_ new: Screen, pool: [Screen]) -> Decision {
        let usable = pool
            .filter { $0.frameID != new.frameID && abs($0.createdAtMs - new.createdAtMs) <= model.span_ms }
            .sorted { ($0.createdAtMs, $0.frameID) < ($1.createdAtMs, $1.frameID) }
        guard !usable.isEmpty, new.tokens.count >= model.min_tokens else { return .ask }
        var best = 0
        var bestScore = -Double.infinity
        for (index, row) in Self.features(of: new, against: usable).enumerated() {
            let score = model.score(row)
            if score > bestScore { (best, bestScore) = (index, score) }
        }
        guard bestScore.isFinite else { return .ask }
        return Decision(candidateFrameID: usable[best].frameID, score: bestScore, reuse: bestScore >= model.threshold)
    }

    // MARK: - Settings

    /// Defaults key: "off", "shadow" or "on". Not set means on where Apple describes and shadow elsewhere, and nothing ever runs without a valid model file.
    static let modeDefaultsKey = "semanticIndexGateMode"

    static func mode(stored: String?, hasModel: Bool, onByDefault: Bool = false) -> Mode {
        guard hasModel else { return .off }
        guard let stored else { return onByDefault ? .on : .shadow }
        return Mode(rawValue: stored) ?? .off
    }

    /// Written by `uv run index-gate run`.
    static var modelURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.calvingunther66.skymac/index-gate/model.json")
    }

    /// Numbers only: `[frame, candidate or 0, score, reuse]` per decision.
    static func metadata(mode: Mode, threshold: Double, decisions: [(frameID: Int64, decision: Decision)], microseconds: Int) -> String {
        let rows = decisions.map { entry in
            "[\(entry.frameID),\(entry.decision.candidateFrameID ?? 0),"
                + "\(String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), entry.decision.score)),\(entry.decision.reuse ? 1 : 0)]"
        }
        let limit = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), threshold)
        return "{\"mode\":\"\(mode.rawValue)\",\"threshold\":\(limit),\"us\":\(microseconds),\"decisions\":[\(rows.joined(separator: ","))]}"
    }
}
