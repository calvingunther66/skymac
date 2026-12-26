/// The pages of skymac's window. The raw values are their ids and do not change.
enum WindowPage: String, CaseIterable, Identifiable, Sendable {
    case now, activity, skills, history, health
    case voice, claude, safety, permissions, recording, privacy, storage, power, tags, ai, general, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .now: "Now"
        case .activity: "Activity"
        case .skills: "Skills"
        case .history: "Screen History"
        case .health: "Health"
        case .voice: "Voice and Shortcuts"
        case .claude: "Claude"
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
        case .claude: "terminal"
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
    static let settings: [WindowPage] = [.voice, .claude, .safety, .permissions, .recording, .privacy, .storage, .power, .tags, .ai, .general, .advanced]

    var isSettings: Bool { Self.settings.contains(self) }

    /// Words a person may search for, besides the title.
    private var keywords: String {
        switch self {
        case .now, .skills, .history, .health: ""
        case .activity: "keep activity for show details without unlocking touch id unlock clear activity"
        case .voice: "keyboard shortcut hot key microphone send when i pause show what skymac is doing island"
        case .claude: "model installed let claude look in the history what it may use tools"
        case .safety: "ask approve card password gate"
        case .permissions: "microphone accessibility screen recording input monitoring allow"
        case .recording:
            "capture rate interval video quality compression capture on window change capture on mouse click log input events capture mouse position keep frames on mouse movement deduplication recording stopped pause reminder web addresses collect in-page urls frame rate screenshot frequency notification remind me later duplicate frames pointer overlay javascript from apple events"
        case .privacy:
            "exclude apps automatic private incognito mode redaction redact on browser url or window name redact on keyword scrub secrets and card numbers quick delete permissions master key sensitive phrase banned keyword title black frames recent last hour erase"
        case .storage: "retention keep database folder rewind export import data auto delete storage location path"
        case .power: "battery plugged low power pause ocr text reading priority"
        case .tags: "label"
        case .ai: "openrouter key descriptions indexing"
        case .general: "theme appearance dark light mode font show dock icon keyboard shortcuts global hotkey quick add comment toggle recording open timeline dashboard scroll sensitivity orientation scrubbing animation colored button borders startup start automatically launch at login open at login"
        case .advanced:
            "clear cache show video controls developer show frame card enable frame id search show database schema reset master key reset all settings delete all data"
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
