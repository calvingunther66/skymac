// The idea and some of the phrases follow Skyfall (Grammar.swift, Phrasing.swift, URLs.swift and
// AppIndex.swift, MIT), rewritten for skymac. See THIRD_PARTY_NOTICES.md.
import Foundation

/// A request that needs no model.
public enum QuickRequest: Equatable, Sendable {
    public enum Scroll: Sendable { case up, down, top, bottom }
    public enum Browsing: Sendable { case back, forward, newTab, reload }
    /// What they called the control, if they did.
    public enum Kind: Sendable { case button, link }

    /// `isSwitch`: only if it is running already.
    case open(AppName, isSwitch: Bool)
    case address(String)
    case scroll(Scroll)
    case press(String, Kind?)
    case browse(Browsing)
    case time, date, stop
}

/// An installed app, by all that it is called.
public struct AppName: Equatable, Sendable {
    /// Such as Music.app. A bare "Music" can also mean the folder.
    public let file: String
    public let name: String
    let keys: Set<String>

    public init(file: String, names: [String] = []) {
        let own = file.hasSuffix(".app") ? String(file.dropLast(4)) : file
        (self.file, name) = (file, names.first { !$0.isEmpty } ?? own)
        keys = Set((names + [own]).map(Self.key).filter { !$0.isEmpty })
    }

    /// Letters and digits only: speech puts the spaces where it likes, as in "text edit" and "what's app".
    static func key(_ name: String) -> String {
        String(name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }
}

/// Reads a request without a model. It takes one only if it understands all of it, and otherwise says nil: a wrong guess
/// is worse than a slow answer. It judges no risk, that is for the gate. Pure, and English only for now.
public enum QuickRules {
    public static func read(_ text: String, apps: [AppName]) -> QuickRequest? {
        guard let words = words(text) else { return nil }
        let line = words.joined(separator: " ")
        if let known = phrases[line.lowercased()] { return known }
        return open(line, apps) ?? press(line)
    }

    /// Only the plain word. "Cancel" can be an answer to a question.
    public static func isStop(_ text: String) -> Bool { words(text)?.map { $0.lowercased() } == ["stop"] }

    /// Nil for anything but the time and the date.
    public static func answer(_ request: QuickRequest, now: Date = .now, locale: Locale = .current, zone: TimeZone = .current) -> String? {
        // The words around it are English.
        let locale = locale.language.languageCode == .english ? locale : Locale(identifier: "en_US")
        var style = Date.FormatStyle(locale: locale, timeZone: zone)
        switch request {
        case .time: style = style.hour().minute()
        case .date: style = style.weekday(.wide).month(.wide).day()
        default: return nil
        }
        return "It is \(now.formatted(style))."
    }

    // MARK: Words

    /// Without the polite words and the marks of speech recognition. Nil if there is more than one sentence, or a list.
    private static func words(_ text: String) -> [String]? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/[\u{2018}\u{2019}]/, with: "'")
        guard !text.isEmpty, text.count <= 200, !text.contains(where: \.isNewline) else { return nil }
        var words: [(text: String, isBreak: Bool)] = []
        for part in text.split(whereSeparator: \.isWhitespace) {
            let word = part.trimmingCharacters(in: marks)
            // A dash or an "&" of its own joins two things.
            guard !word.isEmpty else {
                if part.allSatisfy({ ".!?".contains($0) }), !words.isEmpty {
                    words[words.count - 1].isBreak = true
                    continue
                }
                return nil
            }
            words.append((word, part.last.map { ".!?,;:…".contains($0) } ?? false))
        }
        func drop(_ phrases: [[String]], atEnd: Bool) {
            while let phrase = phrases.first(where: { phrase in
                guard words.count > phrase.count else { return false }
                return (atEnd ? words.suffix(phrase.count) : words.prefix(phrase.count)).map { $0.text.lowercased() } == phrase
            }) { if atEnd { words.removeLast(phrase.count) } else { words.removeFirst(phrase.count) } }
        }
        drop(openings, atEnd: false)
        drop(endings, atEnd: true)
        guard !words.isEmpty, !words.dropLast().contains(where: \.isBreak) else { return nil }
        return words.map(\.text)
    }

    private static let marks = CharacterSet(charactersIn: ".,!?;:…\"“”«»")
    private static let openings = ["hey", "hi", "hello", "okay", "ok", "please", "um", "uh", "skymac", "can you", "could you", "would you", "will you"].map(split)
    private static let endings = ["please", "thanks", "thank you", "for me"].map(split)
    private static func split(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }

    /// They join, point back, repeat, or make it depend on something.
    private static let more: Set = [
        "and", "then", "it", "that", "this", "these", "those", "them", "or", "but", "if", "when", "unless", "until", "after", "before", "while", "not", "don't", "also",
        "again", "twice", "once", "times", "instead", "maybe", "everything",
    ]
    private static func isWhole(_ name: String) -> Bool { !split(name.lowercased()).contains(where: more.contains) }

    // MARK: Whole phrases

    private static let phrases: [String: QuickRequest] = {
        let all: [(QuickRequest, [String])] = [
            // "Stop it" could be about the music.
            (.stop, ["stop", "cancel", "never mind", "nevermind"]),
            (.time, ["what time is it", "what's the time", "whats the time", "what is the time", "tell me the time", "tell me what time it is"]),
            (.date, [
                "what's the date", "whats the date", "what is the date", "what's the date today", "what is the date today", "what's today's date", "what is today's date",
                "what day is it", "what day is it today", "what day is today", "tell me the date",
            ]),
            (.scroll(.down), ["scroll down", "scroll down the page"]),
            (.scroll(.up), ["scroll up", "scroll up the page"]),
            (.scroll(.top), ["scroll to the top", "scroll to top", "scroll to the top of the page", "scroll all the way up"]),
            (.scroll(.bottom), ["scroll to the bottom", "scroll to bottom", "scroll to the bottom of the page", "scroll all the way down"]),
            (.browse(.back), ["go back", "back", "go back a page", "go back one page"]),
            // "Forward" alone can be about a mail.
            (.browse(.forward), ["go forward", "go forward a page", "go forward one page"]),
            (.browse(.newTab), ["new tab", "open a new tab", "open new tab"]),
            (.browse(.reload), ["reload", "refresh", "reload the page", "reload this page", "refresh the page", "refresh this page"]),
        ]
        return Dictionary(all.flatMap { request, lines in lines.map { ($0, request) } }) { first, _ in first }
    }()

    /// What follows the first of these openings, as it was said.
    private static func rest(_ line: String, after openings: [String]) -> String? {
        guard let opening = openings.first(where: { line.lowercased().hasPrefix($0 + " ") }) else { return nil }
        return String(line.dropFirst(opening.count + 1))
    }

    // MARK: Opening

    private static func open(_ line: String, _ apps: [AppName]) -> QuickRequest? {
        // An app comes first: draw.io is one, too.
        if let rest = rest(line, after: ["open up", "open", "launch"]), let app = app(rest, apps) { return .open(app, isSwitch: false) }
        if let rest = rest(line, after: ["open up", "open", "go to", "visit"]), let address = address(rest) { return .address(address) }
        if let rest = rest(line, after: ["switch over to", "switch to"]) { return app(rest, apps).map { .open($0, isSwitch: true) } }
        return nil
    }

    /// Short names that everyone uses, and that mean nothing else after "open".
    private static let shortNames = [
        "chrome": "Google Chrome", "vscode": "Visual Studio Code", "edge": "Microsoft Edge", "word": "Microsoft Word", "excel": "Microsoft Excel",
        "powerpoint": "Microsoft PowerPoint", "outlook": "Microsoft Outlook", "teams": "Microsoft Teams", "onenote": "Microsoft OneNote", "brave": "Brave Browser",
        "quicktime": "QuickTime Player", "imessage": "Messages", "photoshop": "Adobe Photoshop", "acrobat": "Adobe Acrobat",
    ]

    private static func app(_ said: String, _ apps: [AppName]) -> AppName? {
        guard isWhole(said) else { return nil }
        var names = [said]
        var words = split(said)
        // "The notes" can be a text. "The Notes app" is not.
        if words.count > 1, ["app", "application"].contains(words.last!.lowercased()) {
            if words[0].lowercased() == "the" { words.removeFirst() }
            names = [words.joined(separator: " "), words.dropLast().joined(separator: " ")]
        }
        for key in names.map(AppName.key) where key.count > 1 {
            for key in [key, shortNames[key].map(AppName.key)].compactMap(\.self) {
                let found = apps.filter { $0.keys.contains(key) }
                if !found.isEmpty { return found.count == 1 ? found[0] : nil }
            }
        }
        return nil
    }

    /// Endings that are no usual ending of a file too, as .md, .sh, .app and .zip are.
    private static let endingsOfSites: Set = [
        "com", "org", "net", "edu", "gov", "int", "io", "ai", "dev", "co", "me", "tv", "gg", "fm", "info", "news", "blog", "shop", "cloud", "tech", "online", "site", "xyz",
        "eu", "us", "uk", "ca", "au", "nz", "ie", "de", "at", "ch", "fr", "es", "it", "nl", "be", "lu", "dk", "se", "no", "fi", "is", "pt", "cz", "jp", "kr", "in", "br", "mx",
    ]

    /// An address that was said as one: "example.com", "example dot com slash news" or a whole link.
    private static func address(_ said: String) -> String? {
        let text = said.replacing(/\ dot\ /.ignoresCase(), with: ".").replacing(/\ slash\ /.ignoresCase(), with: "/")
        guard !text.contains(" "), text.allSatisfy(\.isASCII) else { return nil }
        let isLink = text.firstMatch(of: /^https?:\/\//.ignoresCase()) != nil
        guard let parts = URLComponents(string: isLink ? text : "https://" + text), parts.user == nil, parts.password == nil, let host = parts.host?.lowercased() else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, labels.allSatisfy({ $0.wholeMatch(of: /[a-z0-9]([a-z0-9\-]*[a-z0-9])?/) != nil }),
            isLink || endingsOfSites.contains(String(labels.last!)) && parts.port == nil && parts.query == nil && parts.fragment == nil
        else { return nil }
        // Speech writes the site with a capital letter.
        var whole = parts
        (whole.scheme, whole.host) = (parts.scheme?.lowercased(), host)
        return whole.string
    }

    // MARK: Pressing

    /// Keys are no controls, and neither are single letters and numbers.
    private static let keys: Set = [
        "return", "enter", "escape", "esc", "space", "spacebar", "tab", "delete", "backspace", "up", "down", "left", "right", "arrow", "home", "end", "page", "command", "cmd",
        "control", "ctrl", "option", "alt", "shift", "fn", "caps", "key", "keys", "button", "link",
    ]

    private static func press(_ line: String) -> QuickRequest? {
        let push = rest(line, after: ["push"])
        guard let said = push ?? rest(line, after: ["press on", "press", "click on", "click", "tap on", "tap"]), isWhole(said) else { return nil }
        var words = split(said)
        let kinds: [String: QuickRequest.Kind] = ["button": .button, "link": .link]
        let kind = words.count > 1 ? kinds[words.last!.lowercased()] : nil
        // "Push code" is about git, also where a tab is called Code.
        if push != nil, kind == nil { return nil }
        if kind != nil { words.removeLast() }
        if words.first?.lowercased() == "the" {
            // "Press the first mail" names nothing.
            guard kind != nil, words.count > 1 else { return nil }
            words.removeFirst()
        }
        let name = words.joined(separator: " ")
        guard name.count > 1, name.count <= 60, name.contains(where: \.isLetter) else { return nil }
        if kind == nil, words.contains(where: { keys.contains($0.lowercased()) || $0.wholeMatch(of: /[Ff][0-9]{1,2}/) != nil }) { return nil }
        return .press(name, kind)
    }
}
