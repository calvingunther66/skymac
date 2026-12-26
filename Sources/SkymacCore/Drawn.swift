import CoreGraphics
import Foundation

/// A word that was recognised in a picture. It is data from the screen, and a letter of it can be wrong.
public struct DrawnWord: Equatable, Sendable {
    public let text: String
    public let frame: CGRect

    public init(_ text: String, _ frame: CGRect) { (self.text, self.frame) = (text, frame) }
}

/// What is done with such words. All of it is pure, so it can be tested without a screen.
public enum Drawn {
    /// On one line, without quotation marks or anything that does not show. So it cannot end its quotation and go on as skymac's own words.
    /// Empty if there is no letter and no digit.
    public static func line(_ text: String, limit: Int = 300) -> String {
        var flat = ""
        for scalar in text.unicodeScalars {
            let about = scalar.properties
            if about.isWhitespace || [.control, .lineSeparator, .paragraphSeparator].contains(about.generalCategory) { flat.append(" ") } else if quotes.contains(scalar) { flat.append("'") } else if !about.isDefaultIgnorableCodePoint,
                ![.format, .privateUse, .surrogate, .unassigned].contains(about.generalCategory)
            { flat.unicodeScalars.append(scalar) }
        }
        flat = flat.split(separator: " ").joined(separator: " ")
        guard flat.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return flat.count > limit ? flat.prefix(limit) + "…" : flat
    }

    private static let quotes = Set("\"“”„‟«»‹›＂〝〞〟「」『』❝❞".unicodeScalars)

    /// Each word belongs to the smallest place that its middle is in, so a button in a card keeps its own words. By the index of the place.
    public static func share(_ words: [DrawnWord], among places: [CGRect]) -> [Int: String] {
        var shares: [Int: [String]] = [:]
        for word in words {
            let middle = CGPoint(x: word.frame.midX, y: word.frame.midY)
            let around = places.indices.filter { places[$0].contains(middle) }
            guard let smallest = around.min(by: { places[$0].width * places[$0].height < places[$1].width * places[$1].height }) else { continue }
            shares[smallest, default: []].append(word.text)
        }
        return shares.mapValues { line($0.joined(separator: " ")) }.filter { !$0.value.isEmpty }
    }

    /// The words at a place: the one within a few points of it, and what goes on from there on its line, as in “Pay $10”. Empty if there is none.
    public static func at(_ place: CGPoint, in words: [DrawnWord]) -> String {
        let near = words.filter { $0.frame.insetBy(dx: -4, dy: -4).contains(place) }
        guard let first = near.min(by: { abs($0.frame.midY - place.y) < abs($1.frame.midY - place.y) })?.frame else { return "" }
        let line = words.filter { (first.minY...first.maxY).contains($0.frame.midY) }
        // A space is narrower than half the height of the letters. What is further away is something else.
        func isNext(_ word: DrawnWord, _ run: CGRect) -> Bool { word.frame.minX <= run.maxX + first.height / 2 && word.frame.maxX >= run.minX - first.height / 2 }
        var (run, before) = (first, CGRect.null)
        while run != before { (before, run) = (run, line.filter { isNext($0, run) }.reduce(run) { $0.union($1.frame) }) }
        return line.filter { isNext($0, run) }.map(\.text).joined(separator: " ")
    }

    /// Whether two readings can be of the same thing. Each word may differ by a letter, as recognition does from one time to the next.
    /// More than that is a change: “Subscribe” is not “Unsubscribe”. So is any other number: $10 is not $90, and $1.00 is not $100.
    public static func isSame(_ one: String, _ two: String) -> Bool {
        let (a, b) = (words(one), words(two))
        // A mark that is now taken for a letter or two, and now for nothing.
        if a.isEmpty || b.isEmpty { return (a + b).joined().count < 3 }
        if a.count == b.count, zip(a, b).allSatisfy(isClose) { return true }
        // A space can be lost or found. With that, no letter may be different: “Option A” is not “Option B”.
        return a.count != b.count && a.joined().map(alike) == b.joined().map(alike)
    }

    /// Letters and digits, and the marks that belong to a number.
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).split(separator: " ").map { word in
            String(word.indices.compactMap { index in
                let letter = word[index]
                if letter.isLetter || letter.isNumber { return letter }
                let next = word[index...].first { $0.isLetter || $0.isNumber }
                return next?.isNumber == true ? marks[letter] : nil
            })
        }.filter { !$0.isEmpty }
    }

    private static let marks: [Character: Character] = [".": ".", ",": ",", "-": "-", "–": "-", "\u{2212}": "-"]

    /// At most one letter apart, and not at all in a short word. What looks alike counts as the same.
    private static func isClose(_ one: String, _ two: String) -> Bool {
        let (a, b) = (Array(one), Array(two))
        guard abs(a.count - b.count) <= 1 else { return false }
        func cost(_ letter: Character) -> Int { letter.isLetter ? 1 : 9 }
        var row = [0]
        for letter in b { row.append(row.last! + cost(letter)) }
        for x in a {
            var next = [row[0] + cost(x)]
            for (index, y) in b.enumerated() {
                let swap = alike(x) == alike(y) ? 0 : max(cost(x), cost(y))
                next.append(min(row[index] + swap, row[index + 1] + cost(x), next[index] + cost(y)))
            }
            row = next
        }
        return row.last! <= (min(a.count, b.count) < 4 ? 0 : 1)
    }

    private static func alike(_ letter: Character) -> Character { ["o": "0", "l": "1", "i": "1", "|": "1", "s": "5", "b": "8", "z": "2"][letter] ?? letter }
}
