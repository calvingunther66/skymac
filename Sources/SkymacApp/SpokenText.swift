import Foundation

/// What the natural voice is given to read: without what sounds wrong, and in pieces that it can manage.
enum SpokenText {
    /// Longer sentences are cut, well below what the model can say at once.
    static let longest = 100

    static func plain(_ text: String) -> String {
        var text = text
        // A link is read as its words, an address as its site, and a path as its last name.
        text = text.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
        text = text.replacing(/https?:\/\/(?:www\.)?([^\/\s?#]+)([^\s]*)/) { match in
            let all = String(match.output.1) + String(match.output.2)
            return String(match.output.1).trimmingCharacters(in: .punctuationCharacters) + ending(all)
        }
        text = text.replacing(/(^|[\s("'“])(~(?:\/[^\s\/]+)+|(?:\/[^\s\/]+){2,})\/?/) { match in
            let path = String(match.output.2)
            let end = ending(path)
            return String(match.output.1) + (path.dropLast(end.count).split(separator: "/").last.map(String.init) ?? "") + end
        }
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !isEmoji($0) }))
        // List marks, then Markdown's.
        text = text.replacing(/(?m)^[ \t]*[-•+][ \t]+/, with: "")
        text = text.replacing(/[*`#]+/, with: "").replacing("_", with: " ")
        text = dollars(text)
        // Not where a letter or more of a number follows, such as "€5M" or "€5-10": the unit would land in the middle.
        text = text.replacing(/([€£])[ \t]?(\d+(?:,\d{3})*(?:\.\d+)?)([ \t](?:thousand|million|billion)(?![A-Za-z]))?(?![A-Za-z0-9]|[.,\-–]\d)/) { match in
            let (number, scale) = (String(match.output.2), match.output.3.map(String.init) ?? "")
            let name = match.output.1 == "€" ? "euro" : "pound"
            return number + scale + " " + name + (number == "1" && scale.isEmpty ? "" : "s")
        }
        text = text.replacing(/(\d)[ \t]?%/) { "\($0.output.1) percent" }
        text = text.replacing(/(\d+(?:\.\d+)?)[ \t]?(KB|MB|GB|TB|km|kg|cm|mm|ms|°C|°F)(?![A-Za-z])/) { match in
            let number = String(match.output.1)
            var unit = units[String(match.output.2)] ?? String(match.output.2)
            if number == "1" { unit = unit.replacing("degrees", with: "degree").replacing(/s$/, with: "") }
            return number + " " + unit
        }
        // After the units, which look for digits.
        text = separated(text)
        text = text.replacing(" & ", with: " and ").replacing("→", with: " to ")
        // Lines stay, since they end sentences.
        return text.replacing(/[ \t]+/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Numbers in words

    // The model reads money and "1,249" as other numbers, so they are written out. What cannot be told for sure stays as it is.

    /// "$1,249.99" as its words, also below zero and with "million" and such.
    private static func dollars(_ text: String) -> String {
        text.replacing(/([-−])?\$([-−])?(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?([ \t](?:thousand|million|billion|trillion)(?![A-Za-z]))?/) { match in
            let whole = String(text[match.range])
            let (minus, digits, fraction, scale) = (match.output.1 ?? match.output.2, match.output.3, match.output.4?.dropFirst(), match.output.5)
            let after = text[match.range.upperBound...]
            guard stands(match.range, in: text), match.output.1 == nil || match.output.2 == nil,
                scale != nil || after.prefixMatch(of: /[ \t](?:[KkMmBbT]|bn|mn)\b/) == nil,
                let number = number(digits)
            else { return whole }
            let sign = minus == nil ? "" : "minus "
            if let scale { return sign + words(number, fraction) + scale + " dollars" }
            // Cents have two digits.
            guard fraction == nil || fraction?.count == 2 else { return whole }
            let cents = fraction.flatMap { Int($0) } ?? 0
            let inCents = words(cents) + (cents == 1 ? " cent" : " cents")
            if number == 0, cents > 0 { return sign + inCents }
            return sign + words(number) + (number == 1 ? " dollar" : " dollars") + (cents == 0 ? "" : " and " + inCents)
        }
    }

    /// Numbers of 1,000 and more that are written with separators.
    private static func separated(_ text: String) -> String {
        text.replacing(/([-−])?(\d{1,3}(?:,\d{3})+)(\.\d+)?/) { match in
            let digits = match.output.2
            guard stands(match.range, in: text), !digits.hasPrefix("0"), let number = number(digits) else { return String(text[match.range]) }
            return (match.output.1 == nil ? "" : "minus ") + words(number, match.output.3?.dropFirst())
        }
    }

    /// Whether it is a number by itself, and not part of a code, a range, a list or a longer number.
    private static func stands(_ range: Range<String.Index>, in text: String) -> Bool {
        let (before, after) = (text[..<range.lowerBound], text[range.upperBound...])
        if let last = before.last {
            if last.isLetter || last.isNumber || "$€£.,_/:#+=\\".contains(last) { return false }
            if "-−–".contains(last), let other = before.dropLast().last, other.isLetter || other.isNumber { return false }
        }
        guard let next = after.first else { return true }
        return !(next.isLetter || next.isNumber || next == "_") && after.prefixMatch(of: /[.,:\/]\d|[-−–][$\d]/) == nil
    }

    /// Nil if it is too long to be sure of.
    private static func number(_ digits: Substring) -> Int? {
        let digits = digits.filter { $0 != "," }
        return digits.count <= 15 ? Int(digits) : nil
    }

    /// Digits after the point are said one by one, so that none is lost.
    private static func words(_ number: Int, _ fraction: Substring? = nil) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        func spell(_ number: Int) -> String { formatter.string(from: NSNumber(value: number)) ?? String(number) }
        guard let fraction else { return spell(number) }
        return spell(number) + " point " + fraction.compactMap(\.wholeNumberValue).map(spell).joined(separator: " ")
    }

    private static let units = [
        "KB": "kilobytes", "MB": "megabytes", "GB": "gigabytes", "TB": "terabytes", "km": "kilometres", "kg": "kilograms",
        "cm": "centimetres", "mm": "millimetres", "ms": "milliseconds", "°C": "degrees Celsius", "°F": "degrees Fahrenheit",
    ]

    /// The punctuation that belongs to the sentence, not to the address before it.
    private static func ending(_ text: String) -> String {
        String(text.reversed().prefix { ".,;:!?)\"'”".contains($0) }.reversed())
    }

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiPresentation || scalar.value >= 0x2300 && scalar.properties.isEmoji || [0xFE0F, 0x200D].contains(scalar.value)
    }

    /// Sentence by sentence, and a long one at its commas or between words.
    static func pieces(_ text: String) -> [String] {
        var sentences: [String] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { sentence, _, _, _ in
                sentences.append(sentence ?? "")
            }
        }
        return sentences.flatMap(cut).filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private static func cut(_ sentence: String) -> [String] {
        var rest = Substring(sentence.trimmingCharacters(in: .whitespaces))
        var pieces: [String] = []
        while rest.count > longest {
            let head = rest.prefix(longest)
            let comma = head.indices.last { ",;:".contains(head[$0]) && rest[rest.index(after: $0)] == " " }.map { head.index(after: $0) }
            let end = comma ?? head.lastIndex(of: " ") ?? head.endIndex
            pieces.append(String(rest[..<end]))
            rest = rest[end...].drop { $0 == " " }
        }
        return pieces + [String(rest)]
    }

    /// About how long it takes to say, before it is made.
    static func seconds(_ text: String) -> Double { Double(text.count) / 14 }
}
