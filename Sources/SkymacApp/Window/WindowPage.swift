import Recorder

/// The pages of skymac's window. The raw values are their ids and do not change.
enum WindowPage: String, CaseIterable, Identifiable, Sendable {
    case now, activity, skills, history, health
    case voice, notch, claude, models, safety, permissions, recording, privacy, storage, power, tags, ai, general, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .now: "Now"
        case .activity: "Activity"
        case .skills: "Skills"
        case .history: "Screen History"
        case .health: "Health"
        case .voice: "Voice and Shortcuts"
        case .notch: "Notch"
        case .claude: "Claude"
        case .models: "Models"
        case .safety: "Safety"
        case .permissions: "Permissions"
        case .recording: "Recording"
        case .privacy: "Privacy"
        case .storage: "Storage"
        case .power: "Power"
        case .tags: "Tags"
        case .ai: "AI"
        case .general: "General"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .now: "cursorarrow"
        case .activity: "list.bullet"
        case .skills: "graduationcap"
        case .history: "clock.arrow.circlepath"
        case .health: "waveform.path.ecg"
        case .voice: "mic"
        case .notch: "rectangle.topthird.inset.filled"
        case .claude: "terminal"
        case .models: "cpu"
        case .safety: "hand.raised"
        case .permissions: "checkmark.shield"
        case .recording: "record.circle"
        case .privacy: "lock"
        case .storage: "externaldrive"
        case .power: "bolt"
        case .tags: "tag"
        case .ai: "sparkles"
        case .general: "gearshape"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    static let main: [WindowPage] = [.now, .activity, .skills, .history, .health]
    static let settings: [WindowPage] = [.voice, .notch, .claude, .models, .safety, .permissions, .recording, .privacy, .storage, .power, .tags, .ai, .general, .advanced]

    var isSettings: Bool { Self.settings.contains(self) }

    /// Words a person may search for, besides the title. A page with the recorder's settings has those of its rows.
    private var keywords: String {
        switch self {
        case .now, .skills, .history, .health: ""
        case .activity: "keep activity for show details without unlocking touch id unlock clear activity"
        case .voice:
            "natural voice speak read aloud hear download remove pocket tts keyboard shortcut hot key microphone send when i pause show what skymac is doing island startup start automatically launch at login open at login"
        case .notch: "show the notch opens on size show battery when closed show what is playing music spotify song top of the screen menu bar hover click small lip power charge keep clipboard history copy paste keep each copy for clear now hide copied text until you point at it apps to ignore file shelf clear the shelf files drag drop airdrop keep pick up empty remove day sound when the timer ends countdown alarm show my next events calendar meeting join show the next event when closed calendars"
        case .claude:
            "claude code model installed let claude look in the history what it may use tools let claude look in the history let it ask for more extra access consent let claude code and the command line use skymac other programs outside terminal mcp copy"
        case .models: "apple's model apple intelligence offline without internet this mac your own model add python connect compare choose plan agree remove key claude"
        case .safety:
            "what asks first what is never done closed unless you allow it consent password manager system settings the card ask approve approval password gate experimental let skymac work in apps out of sight hidden display calculator textedit dictionary preview also try apps that skymac has not checked tasks at once parallel several"
        case .permissions: "microphone accessibility screen recording input monitoring allow grant permission"
        case .recording, .privacy, .storage, .power, .tags, .ai, .general, .advanced:
            SettingsCatalog.rows.filter { $0.tab == recorderTab }.map { ($0.label + " " + $0.words).lowercased() }.joined(separator: " ")
        }
    }

    /// The pages with settings that have every word of `query`: Activity, which holds two, and the settings pages.
    /// All of the settings pages for an empty one.
    static func settings(matching query: String) -> [WindowPage] {
        let words = query.lowercased().split(separator: " ")
        return (words.isEmpty ? settings : [.activity] + settings).filter { page in
            let text = page.title.lowercased() + " " + page.keywords
            return words.allSatisfy { text.contains($0) }
        }
    }
}

/// The rows of the settings pages that the search can lead to. A row's id is its scroll target.
enum SettingsSearch {
    struct Hit: Identifiable, Equatable {
        let page: WindowPage
        let id: String
        let label: String
    }

    /// The rows of the control side's pages, with other words for them.
    static let control: [(hit: Hit, words: String)] = [
        (Hit(page: .voice, id: "voice.shortcut", label: "Keyboard shortcut"), "hot key microphone talk"),
        (Hit(page: .voice, id: "voice.voice", label: "Voice"), "natural speak read aloud hear download remove pocket tts"),
        (Hit(page: .voice, id: "voice.sendsOnPause", label: "Send when I pause"), ""),
        (Hit(page: .voice, id: "voice.island", label: "Show what skymac is doing"), "island"),
        (Hit(page: .voice, id: "voice.openAtLogin", label: "Open at login"), "launch at login startup start automatically"),
        (Hit(page: .notch, id: "notch.shows", label: "Show the notch"), "top of the screen menu bar"),
        (Hit(page: .notch, id: "notch.opens", label: "Opens on"), "hover click pointer"),
        (Hit(page: .notch, id: "notch.size", label: "Size"), "full small lip menus"),
        (Hit(page: .notch, id: "notch.battery", label: "Show battery when closed"), "power charge percent"),
        (Hit(page: .notch, id: "notch.playing", label: "Show what is playing"), "music spotify song track artist now playing play pause skip media"),
        (Hit(page: .notch, id: "notch.clipboard", label: "Keep clipboard history"), "copy paste copies pasteboard"),
        (Hit(page: .notch, id: "notch.keeps", label: "Keep each copy for"), "clipboard history age minutes hours"),
        (Hit(page: .notch, id: "notch.clear", label: "Clear now"), "clipboard history empty"),
        (Hit(page: .notch, id: "notch.hides", label: "Hide copied text until you point at it"), "clipboard history private secret password hover show"),
        (Hit(page: .notch, id: "notch.ignored", label: "Apps to ignore"), "clipboard history exclude excluded skip password"),
        (Hit(page: .notch, id: "notch.sound", label: "Sound when the timer ends"), "day countdown alarm"),
        (Hit(page: .notch, id: "notch.events", label: "Show my next events"), "day calendar calendars meeting join"),
        (Hit(page: .notch, id: "notch.eventsClosed", label: "Show the next event when closed"), "day calendar time"),
        (Hit(page: .notch, id: "notch.calendars", label: "Calendars"), "day events which shown"),
        (Hit(page: .notch, id: "notch.shelf", label: "File shelf"), "files drag drop airdrop keep pick up"),
        (Hit(page: .notch, id: "notch.clearShelf", label: "Clear the shelf"), "files empty remove"),
        (Hit(page: .claude, id: "claude.program", label: "Claude Code"), "installed model"),
        (Hit(page: .claude, id: "claude.history", label: "Let Claude look in the history"), "what it may use tools"),
        (Hit(page: .claude, id: "claude.asks", label: "Let it ask for more"), "extra access consent allow permission card shortcuts system settings terminal password manager"),
        (Hit(page: .claude, id: "claude.outside", label: "Let Claude Code and the command line use skymac"), "other programs outside terminal mcp"),
        (Hit(page: .models, id: "models.apple", label: "Apple's model"), "apple intelligence offline without internet this mac"),
        (Hit(page: .models, id: "models.own", label: "Your own model"), "add python connect compare use"),
        (Hit(page: .safety, id: "safety.asks", label: "What asks first"), "approve"),
        (Hit(page: .safety, id: "safety.never", label: "What is never done"), "password"),
        (Hit(page: .safety, id: "safety.closed", label: "Closed unless you allow it"), "extra access consent password manager system settings shortcuts"),
        (Hit(page: .safety, id: "safety.card", label: "The card"), "approve approval gate"),
        (Hit(page: .safety, id: "safety.outOfSight", label: "Let skymac work in apps out of sight"), "experimental hidden display calculator textedit dictionary preview"),
        (Hit(page: .safety, id: "safety.unchecked", label: "Also try apps that skymac has not checked"), "experimental out of sight unchecked unknown"),
        (Hit(page: .safety, id: "safety.tasks", label: "Tasks at once"), "parallel several same time hidden display experimental out of sight"),
    ]

    /// The rows with every word of `query`, in the order of the pages. None for an empty one.
    static func hits(matching query: String) -> [Hit] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return [] }
        let ours = control.filter { row in
            let text = (row.hit.label + " " + row.words + " " + row.hit.page.title).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        let theirs = SettingsCatalog.rows(matching: query).map { Hit(page: WindowPage($0.tab), id: $0.id, label: $0.label) }
        return ours.map(\.hit) + WindowPage.settings.flatMap { page in theirs.filter { $0.page == page } }
    }
}
