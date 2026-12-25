import Foundation

/// The short text that the frame classifier reads. It has to be exactly what the model was trained on,
/// so this follows ml/frame-model/frame_model/render.py line by line. Change both or neither.
enum ScreenText {
    struct Line: Sendable {
        let text: String
        let height: Double
    }

    private static let prefix = "task: classification | query: "
    private static let headlines = 3
    private static let appNames = ["230313mzl4w4u92": "Cursor", "claudefordesktop": "Claude", "MobileSMS": "Messages"]

    /// Mail and chats hold other people's words. The app's name says enough about what is being done there.
    private static let privateApps: Set<String> = [
        "mail", "Messages", "MobileSMS", "Messenger", "WhatsApp", "Signal", "Telegram", "FaceTime", "Discord", "slackmacgap", "Outlook",
    ]
    private static let privateSites = [
        "mail.google.com", "outlook.", "mail.", "messages.google.com", "web.whatsapp.com", "messenger.com", "web.telegram.org",
        "discord.com", "app.slack.com",
    ]
    private static let leftOut = "[private conversation]"

    private static let masks: [(NSRegularExpression, String)] = [
        (#"(?s)-----BEGIN[^-]*-----.*"#, "[key]"),
        (#"\b(?:sk|pk|rk|ghp|gho|ghs|ghu|github_pat|xox[abprs]|hf|glpat|AKIA|ASIA|AIza|ya29|eyJ)[-_A-Za-z0-9.]{12,}"#, "[key]"),
        (#"(?i)\b(pass(?:word|code|phrase)?|secret|token|api[ _-]?key|pin|otp|code)\b(\s*(?:is|:|=)\s*)\S+"#, "$1$2[key]"),
        (#"[\w.%+-]+\s?@\s?[A-Za-z0-9-]+\.[A-Za-z.]{2,}"#, "[email]"),
        (#"\b\d{3}-\d{2}-\d{4}\b"#, "[number]"),
        (#"(?<![\w.])(?:\d[ -]?){13,19}(?![\w.])"#, "[card]"),
        (#"(?<![\w.])\+?\d{0,3}[ .-]?\(?\d{3}\)?[ .-]\d{3}[ .-]\d{4}(?!\w)"#, "[phone]"),
        (#"\b(?=[A-Za-z0-9+/_-]*\d)(?=[A-Za-z0-9+/_-]*[A-Za-z])[A-Za-z0-9+/_-]{28,}={0,2}"#, "[key]"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func student(bundleID: String?, title: String?, url: String?, lines: [Line]) -> String {
        prefix + screen(bundleID: bundleID, title: title, url: url, lines: lines, limit: 900)
    }

    static func screen(bundleID: String?, title: String?, url: String?, lines: [Line], limit: Int) -> String {
        let app = appName(bundleID), site = address(url)
        if privateApps.contains(app) || privateSites.contains(where: { site.hasPrefix($0) || site.contains("." + $0) }) {
            let host = site.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return [app, host].filter { !$0.isEmpty }.joined(separator: " | ") + "\n" + leftOut
        }
        let head = [app, start(of: mask(clean(title)), 120), mask(site)].filter { !$0.isEmpty }.joined(separator: " | ")
        let chosen = choose(lines.map { Line(text: mask($0.text), height: $0.height) }, limit: limit)
        // Once more at the end: cutting and joining lines can form a pattern that no single line had.
        return mask(head + "\n" + chosen.joined(separator: " / "))
    }

    /// Hides keys, addresses and numbers that identify someone.
    static func mask(_ text: String) -> String {
        masks.reduce(text) { text, mask in
            mask.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: mask.1)
        }
    }

    private static func clean(_ text: String?) -> String {
        (text ?? "").unicodeScalars.split { $0.properties.isWhitespace || (0x1C...0x1F).contains($0.value) }
            .map(String.init).joined(separator: " ")
    }

    /// Python counts and cuts in code points.
    private static func start(of text: String, _ count: Int) -> String { String(text.unicodeScalars.prefix(count)) }

    private static func appName(_ bundleID: String?) -> String {
        let bundle = bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        let last = bundle.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init) ?? bundle
        return appNames[last] ?? last
    }

    /// Site and the start of the path. Queries are left out: they hold ids, and sometimes secrets.
    private static func address(_ url: String?) -> String {
        guard let url, let slashes = url.range(of: "://") else { return "" }
        let scheme = url[..<slashes.lowerBound]
        guard scheme.first?.isLetter == true, scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
        else { return "" }
        let rest = url[slashes.upperBound...]
        let hostEnd = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
        var host = rest[..<hostEnd]
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if host.first == "[", let end = host.firstIndex(of: "]") {
            host = host[host.index(after: host.startIndex)..<end]
        } else if let colon = host.firstIndex(of: ":") {
            host = host[..<colon]
        }
        let path = rest[hostEnd...].prefix { !"?#".contains($0) }
        return clean(host.lowercased() + start(of: String(path), 40))
    }

    /// The largest lines first, since they are usually headings, then the longest ones in reading order.
    private static func choose(_ lines: [Line], limit: Int) -> [String] {
        var seen = Set<String>()
        var usable: [(text: String, length: Int, height: Double)] = []
        for line in lines {
            let text = clean(line.text)
            guard letters(in: text) >= 3, seen.insert(text).inserted else { continue }
            let cut = start(of: text, 160)
            usable.append((cut, cut.unicodeScalars.count, line.height))
        }
        let big = usable.indices.sorted { (-usable[$0].height, $0) < (-usable[$1].height, $1) }.prefix(headlines)
        var left = limit - big.reduce(0) { $0 + usable[$1].length + 3 }
        var rest: [Int] = []
        for index in usable.indices.filter({ !big.contains($0) })
            .sorted(by: { (-min(usable[$0].length, 80), $0) < (-min(usable[$1].length, 80), $1) }) {
            let cost = usable[index].length + 3
            if cost > left { break }
            left -= cost
            rest.append(index)
        }
        return (big.sorted() + rest.sorted()).map { usable[$0].text }
    }

    /// What Python's \\w matches.
    private static func letters(in text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                .decimalNumber, .letterNumber, .otherNumber: count + 1
            default: scalar == "_" ? count + 1 : count
            }
        }
    }
}
