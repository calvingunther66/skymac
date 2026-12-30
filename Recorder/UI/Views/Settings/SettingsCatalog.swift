// Every row of the settings pages that the history side draws, for the search and for links. A row's id is
// also its scroll target.

public struct SettingEntry: Sendable, Identifiable {
    public let id: String
    public let tab: SettingsTab
    public let label: String
    /// Other words for it, those of the earlier screens among them.
    public let words: String

    init(_ id: String, _ tab: SettingsTab, _ label: String, _ words: String) {
        (self.id, self.tab, self.label, self.words) = (id, tab, label, words)
    }

    /// Whether every word of `query` is in it. Not for an empty one.
    public func has(_ query: String) -> Bool {
        let wanted = query.lowercased().split(separator: " ")
        let text = (label + " " + words + " " + tab.pageTitle + " " + tab.rawValue).lowercased()
        return !wanted.isEmpty && wanted.allSatisfy { text.contains($0) }
    }
}

public enum SettingsCatalog {
    public static func rows(matching query: String) -> [SettingEntry] { rows.filter { $0.has(query) } }

    public static func tab(of id: String) -> SettingsTab? { rows.first { $0.id == id }?.tab }

    public static let rows: [SettingEntry] = [
        .init("capture.windowChange", .capture, "Capture when the window changes", "capture on window change switching apps capture rate"),
        .init("capture.mouseClick", .capture, "Capture after a click", "capture on mouse click input monitoring capture rate"),
        .init("capture.interval", .capture, "Capture on a timer", "capture interval capture rate frame rate screenshot frequency"),
        .init("capture.inputEvents", .capture, "Log clicks, scrolls and shortcuts", "log input events typing counts actions"),
        .init("capture.mousePosition", .capture, "Keep where the pointer was", "capture mouse position pointer overlay timeline cursor"),
        .init("capture.mouseMovement", .capture, "Keep pictures when only the pointer moved", "keep frames on mouse movement deduplication"),
        .init("capture.videoQuality", .capture, "Video quality", "compression storage size"),
        .init("capture.deduplication", .capture, "Skip pictures that look the same", "similar frames deduplication threshold duplicate frames compression"),
        .init("capture.estimate", .capture, "Estimated storage", "storage size per month gb"),
        .init("settings.pauseReminderInterval", .capture, "Remind me again after", "recording stopped reminder pause reminder remind me later notification interval"),
        .init("capture.inPageURLs", .capture, "Collect links on web pages", "collect in-page urls experimental web addresses automation apple script javascript from apple events wikipedia test"),
        .init("privacy.excludedApps", .privacy, "Apps that are never recorded", "excluded apps apps not recorded block app exclusion app level redaction"),
        .init("privacy.privateWindows", .privacy, "Black out private windows", "automatic private incognito mode redaction window level redaction browsing automation vivaldi sigmaos"),
        .init("privacy.patterns", .privacy, "Black out windows by name or address", "redact on browser url or window name black frames privacy rules title patterns"),
        .init("privacy.scrubSecrets", .privacy, "Remove secrets and card numbers from text", "scrub secrets and card numbers tokens api keys"),
        .init("privacy.phrases", .privacy, "Hide chosen words", "redact on keyword phrase redaction banned phrases sensitive phrase sensitive text searchable text manual phrases ocr redaction scramble master key recovery phrase"),
        .init("privacy.quickDelete", .privacy, "Delete recent recordings", "quick delete recent last 5 minutes last hour last 24 hours erase"),
        .init("storage.retention", .storage, "Keep recordings for", "retention policy auto delete retention days data retention forever export import"),
        .init("storage.historyFolder", .storage, "History folder", "database locations database folder storage location db path choose folder"),
        .init("storage.useRewind", .storage, "Show recordings from Rewind", "use rewind data import rewind"),
        .init("storage.rewindCutoff", .storage, "Show Rewind recordings from before", "rewind cutoff date rewind cutoff time"),
        .init("storage.rewindFolder", .storage, "Rewind folder", "rewind database folder"),
        .init("settings.powerOCRCard", .power, "Pause text reading", "pause ocr processing enable ocr text extraction"),
        .init("power.pluggedIn", .power, "Read text only when plugged in", "process only when plugged in battery"),
        .init("power.lowPower", .power, "Wait in Low Power Mode", "pause in low power mode energy ocr"),
        .init("settings.powerOCRPriority", .power, "Text reading speed", "ocr priority processing speed power efficiency max ocr rate fan noise cpu usage fps"),
        .init("power.autoMax", .power, "Read at full speed when plugged in", "set to max priority when plugged in ocr"),
        .init("power.appFilter", .power, "Apps whose text is read", "app filter skip ocr apps filter apps power saving"),
        .init("tags.manage", .tags, "Tags", "manage tags create tag delete tag tag name color label organize"),
        .init("ai.key", .ai, "OpenRouter key", "api key configuration test connection"),
        .init("ai.model", .ai, "Model for questions about history", "selected model openrouter granular search"),
        .init("ai.contextFrames", .ai, "Screens sent with a question", "pictures sent with a question context window size frames"),
        .init("ai.temperature", .ai, "Temperature", "creativity determinism"),
        .init("ai.indexing", .ai, "Describe pictures in the cloud", "enable ai visual indexing cloud description descriptions semantic"),
        .init("ai.describedBy", .ai, "Described by", "apple cloud pro private cloud compute openrouter provider descriptions"),
        .init("ai.shortcut", .ai, "Shortcut", "apple cloud pro use model shortcuts test refresh"),
        .init("ai.appleAwayOnly", .ai, "Only while I’m away", "apple cloud idle locked wait present shortcuts pop up"),
        .init("ai.appleBudget", .ai, "At most a day", "apple cloud daily limit requests budget family sharing"),
        .init("ai.indexingModel", .ai, "Model for descriptions", "indexing model vision force restart indexing"),
        .init("general.shortcut.timeline", .general, "Open timeline", "keyboard shortcuts global hotkey"),
        .init("general.shortcut.dashboard", .general, "Open skymac’s window", "keyboard shortcuts global hotkey open dashboard"),
        .init("general.shortcut.recording", .general, "Start or stop recording", "keyboard shortcuts global hotkey toggle recording"),
        .init("general.shortcut.monitor", .general, "Open Health", "keyboard shortcuts global hotkey system monitor"),
        .init("general.shortcut.comment", .general, "Quick comment", "keyboard shortcuts global hotkey add comment"),
        .init("general.theme", .general, "Appearance", "theme dark mode light mode auto"),
        .init("general.font", .general, "Timeline font", "font style appearance"),
        .init("general.coloredBorders", .general, "Colored borders on timeline buttons", "timeline colored button borders"),
        .init("settings.timelineScrollOrientation", .general, "Scroll the timeline", "timeline scroll orientation horizontal vertical"),
        .init("general.scrollSensitivity", .general, "Scroll sensitivity", "speed"),
        .init("general.scrubbing", .general, "Scrubbing animation", ""),
        .init("advanced.videoControls", .advanced, "Show video controls", "timeline play pause auto advance"),
        .init("advanced.clearCache", .advanced, "App name cache", "clear cache clear app name cache refresh"),
        .init("advanced.frameCard", .advanced, "Show the frame card", "developer frame ids debug show frame card in ui"),
        .init("advanced.frameIDSearch", .advanced, "Search by frame ID", "developer enable frame id search"),
        .init("advanced.schema", .advanced, "Database schema", "developer show database schema"),
        .init("advanced.resetAll", .advanced, "Reset all settings", "factory reset danger zone"),
        .init("advanced.deleteAll", .advanced, "Delete all data", "danger zone erase"),
    ]
}
