import Recorder
import SkymacControl
import SkymacLook
import SwiftUI

// The pages of the control side's settings. They show its switches and its facts, and have no switch that weakens anything.

struct VoicePage: View {
    @Bindable var settings: VoiceSettings
    var voiceFiles: VoiceFiles?
    var hear: () -> Void = {}
    var target: String?
    var islandChanged: () -> Void = {}
    @AppStorage("sendsOnPause") private var sendsOnPause = true
    /// `IslandPanel.isWanted`, watched here, so that the status menu's switch shows too.
    @AppStorage("showsIsland") private var showsIsland = true
    @AppStorage(NaturalVoice.key) private var voice = NaturalVoice.standard

    var body: some View {
        VoiceRows(
            shortcut: $settings.hotKey, sendsOnPause: $sendsOnPause, showsIsland: $showsIsland, opensAtLogin: $settings.opensAtLogin, target: target,
            voice: $voice, files: voiceFiles?.state ?? .missing, size: voiceFiles?.total ?? VoiceFiles.manifest.reduce(0) { $0 + $1.size },
            hear: hear, download: { voiceFiles?.download() }, cancel: { voiceFiles?.cancel() }, remove: {
                NaturalVoice.shared.letGo()
                voiceFiles?.remove()
            }
        )
        .onAppear {
            settings.readOpensAtLogin()
            voiceFiles?.refresh()
        }
        .onChange(of: showsIsland) { islandChanged() }
        // The recorder's reminder to start at login reads this.
        .onChange(of: settings.opensAtLogin) { UserDefaults.standard.set(settings.opensAtLogin, forKey: "launchAtLogin") }
    }
}

/// Plain values, so that it can be drawn without a registered shortcut.
struct VoiceRows: View {
    @Binding var shortcut: HotKey.Choice
    @Binding var sendsOnPause: Bool
    @Binding var showsIsland: Bool
    @Binding var opensAtLogin: Bool
    var target: String?
    var voice: Binding<String> = .constant(NaturalVoice.standard)
    var files = VoiceFiles.State.missing
    /// Bytes of all the files.
    var size = VoiceFiles.manifest.reduce(0) { $0 + $1.size }
    var hear: () -> Void = {}
    var download: () -> Void = {}
    var cancel: () -> Void = {}
    var remove: () -> Void = {}

    var body: some View {
        SettingsScroll("Voice and Shortcuts", target: target) {
            PageSection(title: "Talking to skymac") {
                SettingRow("Keyboard shortcut", help: "Starts listening from anywhere.", id: "voice.shortcut") {
                    Picker("Keyboard shortcut", selection: $shortcut) {
                        ForEach(HotKey.Choice.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingToggle("Send when I pause", id: "voice.sendsOnPause", isOn: $sendsOnPause)
            }
            PageSection(title: "How it sounds") { voiceRows }
            PageSection(title: "While it works") {
                SettingToggle("Show what skymac is doing", id: "voice.island", isOn: $showsIsland)
            }
            PageSection(title: "Startup") {
                SettingToggle("Open at login", id: "voice.openAtLogin", isOn: $opensAtLogin)
            }
        }
    }
}

extension VoiceRows {
    @ViewBuilder var voiceRows: some View {
        SettingRow("Voice", help: "Reads the answers aloud.", id: "voice.voice") {
            Picker("Voice", selection: voice) {
                ForEach(NaturalVoice.voices, id: \.self) { Text(NaturalVoice.title($0)).tag($0) }
                Divider()
                Text("macOS’s own voice").tag(NaturalVoice.system)
            }
            .labelsHidden().fixedSize()
        }
        SettingRow("Try the voice", help: "Says a sentence in the chosen one.") { Button("Hear It", action: hear) }
        SettingNote("The voices with names are made on this Mac by Kyutai’s Pocket TTS. They need a download, once, from Hugging Face (\(VoiceFiles.source)), \(VoiceFiles.megabytes(size)). Without it, macOS’s own voice speaks.")
        switch files {
        case .missing:
            SettingRow("Natural voices", help: "Not downloaded.") { Button("Download \(VoiceFiles.megabytes(size))", action: download) }
        case .downloading(let done):
            SettingRow("Natural voices", help: "\(VoiceFiles.megabytes(done)) of \(VoiceFiles.megabytes(size))") {
                HStack {
                    ProgressView(value: Double(done), total: Double(max(size, 1))).frame(width: 140)
                        .accessibilityLabel("Downloading the natural voices")
                    Button("Cancel", action: cancel)
                }
            }
        case .ready:
            SettingRow("Natural voices", help: "Downloaded.") { Button("Remove Voice", action: remove) }
        case .failed(let why):
            SettingRow("Natural voices", help: "Not downloaded.") { Button("Try Again", action: download) }
            SettingNote(why)
        }
    }
}

struct NotchPage: View {
    var target: String?
    var changed: () -> Void = {}
    var clipboard: () -> ClipState = { .off }
    var keepClipboard: (Bool) -> Void = { _ in }
    var clearClipboard: () -> Void = {}
    var clearShelf: () -> String? = { nil }
    var nextEvents: () -> NextEvents = { NextEvents() }
    var showNextEvents: (Bool, @escaping @MainActor @Sendable () -> Void) -> Void = { _, _ in }
    var dayChanged: () -> Void = {}
    @AppStorage(DayWatch.soundKey) private var sounds = true
    @AppStorage(DayWatch.eventsKey) private var showsEvents = false
    @AppStorage(DayWatch.closedKey) private var showsClosedEvent = false
    @AppStorage(DayWatch.offKey) private var calendarsOff = ""
    @State private var found = NextEvents()
    @AppStorage(NotchSettings.shelf) private var hasShelf = true
    @State private var shelfNote: String?
    @AppStorage(ClipWatcher.keepsKey) private var keeps = false
    @AppStorage(ClipWatcher.minutesKey) private var minutes = 60
    @AppStorage(ClipWatcher.hidesKey) private var hides = false
    @AppStorage(IgnoredApps.key) private var ignored = ""
    @State private var state = ClipState.off
    /// `NotchSettings`, watched here, so that the status menu's switch shows too.
    @AppStorage(NotchSettings.shows) private var shows = true
    @AppStorage(NotchSettings.opensOnClick) private var opensOnClick = false
    @AppStorage(NotchSettings.isSmall) private var isSmall = false
    @AppStorage(NotchSettings.battery) private var showsBattery = true
    @AppStorage(NotchSettings.playing) private var showsPlaying = true

    var body: some View {
        NotchRows(
            shows: $shows, opensOnClick: $opensOnClick, isSmall: $isSmall, showsBattery: $showsBattery,
            // Through the watcher: switching it on reads once.
            keeps: Binding(get: { keeps }, set: { keepClipboard($0); look() }), minutes: $minutes, state: state, clear: clearClipboard, hides: $hides, ignored: IgnoredApps.ids(ignored),
            addApps: { IgnoredApps.choose { ignored = IgnoredApps.adding($0, to: ignored) } }, removeApp: { ignored = IgnoredApps.removing($0, from: ignored) }, hasShelf: $hasShelf, clearShelf: { shelfNote = clearShelf() },
            shelfNote: shelfNote,
            day: DayRows(
                sounds: $sounds,
                // Through the watcher: their switch is one of the two things that ask macOS.
                showsEvents: Binding(get: { showsEvents }, set: { showNextEvents($0) { look() } }), showsClosedEvent: $showsClosedEvent,
                found: found, isOn: { id in !calendarsOff.split(separator: "\n").contains(Substring(id)) },
                set: { id, on in
                    let others = calendarsOff.split(separator: "\n").map(String.init).filter { $0 != id }
                    calendarsOff = (others + (on ? [] : [id])).joined(separator: "\n")
                }),
            showsPlaying: $showsPlaying, target: target
        )
        .onChange(of: [shows, opensOnClick, isSmall, showsBattery, hasShelf, showsPlaying]) { changed() }
        .onChange(of: [calendarsOff, showsClosedEvent ? "closed" : ""]) { dayChanged() }
        .onAppear { look() }
        // The calendar can be switched on at the notch, answered there, or allowed in System Settings.
        .onChange(of: showsEvents) { look() }
        .onReceive(NotificationCenter.default.publisher(for: DayWatch.answered)) { _ in look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
    }

    private func look() { (state, found) = (clipboard(), nextEvents()) }
}

/// What the Notch page knows of the calendar.
struct NextEvents: Equatable {
    var access = CalendarAccess.unasked
    var calendars: [DayCalendar] = []
    /// macOS's question is up.
    var isAsking = false
}

/// The Day group of the Notch page.
struct DayRows: View {
    var sounds: Binding<Bool> = .constant(true)
    var showsEvents: Binding<Bool> = .constant(false)
    var showsClosedEvent: Binding<Bool> = .constant(false)
    var found = NextEvents()
    var isOn: (String) -> Bool = { _ in true }
    var set: (String, Bool) -> Void = { _, _ in }

    var body: some View {
        PageSection(title: "Day") {
            SettingToggle("Sound when the timer ends", id: "notch.sound", isOn: sounds)
            SettingToggle(
                "Show my next events", help: "Today’s and tomorrow’s next three, on the notch’s Day tab. macOS asks first. skymac only reads them.",
                id: "notch.events", isOn: showsEvents)
            if showsEvents.wrappedValue, found.access == .denied { SettingNote("macOS says no. Allow it in System Settings, Privacy & Security, Calendars.") }
            if showsEvents.wrappedValue, found.access == .unasked, !found.isAsking { SettingNote("macOS has not allowed it yet. Turn this off and on again to be asked.") }
            SettingToggle("Show the next event when closed", help: "Only its time, ten minutes before. Never its title.", id: "notch.eventsClosed", isOn: showsClosedEvent)
                .disabled(!showsEvents.wrappedValue && !showsClosedEvent.wrappedValue)
            SettingRow("Calendars", help: showsEvents.wrappedValue && found.access == .granted ? "Which ones are shown." : "They are listed here once your next events are on.", id: "notch.calendars") { EmptyView() }
            if showsEvents.wrappedValue {
                ForEach(found.calendars) { calendar in
                    SettingToggle(calendar.title, id: "notch.calendar." + calendar.id, isOn: Binding(get: { isOn(calendar.id) }, set: { set(calendar.id, $0) }))
                }
            }
        }
    }
}

/// Plain values, so that it can be drawn without the person's settings.
struct NotchRows: View {
    @Binding var shows: Bool
    @Binding var opensOnClick: Bool
    @Binding var isSmall: Bool
    @Binding var showsBattery: Bool
    var keeps: Binding<Bool> = .constant(false)
    var minutes: Binding<Int> = .constant(60)
    var state = ClipState.off
    var clear: () -> Void = {}
    var hides: Binding<Bool> = .constant(false)
    /// Bundle ids.
    var ignored: [String] = []
    var appName: (String) -> String = IgnoredApps.name
    var addApps: () -> Void = {}
    var removeApp: (String) -> Void = { _ in }
    var hasShelf: Binding<Bool> = .constant(true)
    var clearShelf: () -> Void = {}
    var shelfNote: String?
    var day = DayRows()
    var showsPlaying: Binding<Bool> = .constant(true)
    var target: String?

    var body: some View {
        SettingsScroll("Notch", target: target) {
            PageSection(title: "At the top of the screen") {
                SettingToggle("Show the notch", id: "notch.shows", isOn: $shows)
                SettingRow("Opens on", id: "notch.opens") {
                    Picker("Opens on", selection: $opensOnClick) {
                        Text("Hover").tag(false)
                        Text("Click").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                SettingRow("Size", help: "Small leaves the menu bar free.", id: "notch.size") {
                    Picker("Size", selection: $isSmall) {
                        Text("Full").tag(false)
                        Text("Small lip").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                SettingToggle("Show battery when closed", id: "notch.battery", isOn: $showsBattery)
                SettingToggle(
                    "Show what is playing",
                    help: "Music and Spotify: the title, the artist and three buttons on the notch’s first tab. macOS asks before skymac may control them.",
                    id: "notch.playing", isOn: showsPlaying)
            }
            day
            PageSection(title: "Files") {
                SettingToggle(
                    "File shelf",
                    help: "Drag files to the notch and pick them up again later. skymac points to them and moves nothing. A file that has no place yet, as from Mail or Photos, is saved as skymac’s own copy.",
                    id: "notch.shelf", isOn: hasShelf)
                SettingRow("Clear the shelf", help: "Takes everything off. Your files stay; skymac’s own copies go to the Trash.", id: "notch.clearShelf") {
                    Button("Clear", action: clearShelf).accessibilityLabel("Clear the shelf")
                }
                if let shelfNote { SettingNote(shelfNote) }
            }
            PageSection(title: "Clipboard") {
                SettingToggle(
                    "Keep clipboard history",
                    help: "Text only, in memory only, never sent anywhere by skymac. macOS may ask you to allow it. macOS keeps its own history in Spotlight; this does not change that.",
                    id: "notch.clipboard", isOn: keeps)
                    // It can still be switched off.
                    .disabled(!shows && !keeps.wrappedValue)
                if !shows { SettingNote("Nothing is kept while the notch is off.") }
                if state == .stale { SettingNote("Nothing is kept now. Copy some text, then turn clipboard history off and on again.") }
                if state == .blocked { SettingNote("macOS does not let skymac read the clipboard. Allow it in System Settings, Privacy & Security, Paste from Other Apps.") }
                SettingRow("Keep each copy for", id: "notch.keeps") {
                    Picker("Keep each copy for", selection: minutes) {
                        Text("10 minutes").tag(10)
                        Text("1 hour").tag(60)
                        Text("8 hours").tag(480)
                    }
                    .labelsHidden().fixedSize()
                }
                SettingRow("Clear now", help: "Empties the history.", id: "notch.clear") { Button("Clear", action: clear) }
                SettingToggle("Hide copied text until you point at it", help: "A row shows its age and how long its text is.", id: "notch.hides", isOn: hides)
                SettingRow(
                    "Apps to ignore",
                    help: "Their copies are not kept. skymac goes by the copy’s own mark, else by the app in front, which is a guess. Copies already kept stay: Clear empties what is there.",
                    id: "notch.ignored"
                ) { Button("Add…", action: addApps).accessibilityLabel("Add apps to ignore") }
                ForEach(ignored, id: \.self) { id in
                    let name = appName(id)
                    SettingRow(name, id: "notch.ignored." + id) { Button("Remove") { removeApp(id) }.accessibilityLabel("Remove \(name)") }
                }
            }
        }
    }
}

struct ClaudePage: View {
    static let outsideLabel = "Let Claude Code and the command line use skymac"
    static let asksLabel = "Let it ask for more"

    /// The line that adds skymac to Claude Code. A path with more than plain characters is quoted for the shell.
    static func addLine(_ path: String) -> String {
        let isPlain = path.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }
        return "claude mcp add skymac -- \(isPlain ? path : "'" + path.replacing("'", with: "'\\''") + "'") mcp"
    }

    /// The last time an answer came back, as far as the journal goes.
    var lastAnswer: Date?
    var target: String?
    var program = ClaudeCode.program
    /// Programs outside skymac may use it now, or could before it last started.
    var letsOutside = false
    var outsideWasOn = false
    var setOutside: (Bool) -> Bool = { _ in false }
    /// It is on again after the next start.
    var staysOutside = false
    var keepOutside: () async -> Bool = { false }
    var command = Agent.commandLine.path
    var asksForMore = true
    var setAsksForMore: (Bool) -> Void = { _ in }
    @AppStorage(MemoryTools.historyKey) private var usesHistory = true
    @State private var hasFailed = false
    /// macOS's question is on the screen, or its answer was not a yes.
    @State private var isKeeping = false
    @State private var wasNotKept = false

    var body: some View {
        SettingsScroll("Claude", target: target) {
            PageSection(title: "On this Mac") {
                SettingRow("Claude Code", id: "claude.program") {
                    Text(program == nil ? "Not installed" : "Installed").foregroundStyle(.secondary)
                }
                if let program {
                    SettingNote("At \(program).")
                } else {
                    SettingNote("Install it from claude.com/claude-code.")
                }
                if let lastAnswer { SettingNote("The last answer came \(lastAnswer.formatted(date: .abbreviated, time: .shortened)).") }
                SettingNote("Model: \(ClaudeCode.model)")
            }
            PageSection(title: "What it may use") {
                Text("skymac’s own tools to look, act, speak, listen and remember, web search, and reading the Agent Hub. It has no shell and no tools for files.")
                    .fixedSize(horizontal: false, vertical: true)
                SettingToggle("Let Claude look in the history", id: "claude.history", isOn: $usesHistory)
                asking
            }
            PageSection(title: "Claude Code and the command line") { outside }
        }
    }

    /// On by a real click, off by any.
    @ViewBuilder private var asking: some View {
        SettingRow(
            Self.asksLabel,
            help: "Claude can then show one card for a whole task, such as working in Shortcuts or System Settings without a card for each step. You untick what it may not do. It lasts at most 30 minutes. A card for one step can offer the same for the rest of the task.",
            id: "claude.asks"
        ) {
            if asksForMore {
                Button("Turn Off") { setAsksForMore(false) }
            } else {
                RealClickButton(title: "Turn On", label: "Turn on: \(Self.asksLabel)") { setAsksForMore(true) }
                    .frame(width: 110, height: 30)
            }
        }
        SettingNote("Claude Code from outside can ask only while you also let it use skymac, below.")
    }

    private func keep() {
        guard !isKeeping else { return }
        (isKeeping, wasNotKept) = (true, false)
        Task {
            wasNotKept = !(await keepOutside())
            isKeeping = false
        }
    }

    /// Turning it on takes a real click, as Agree does. Turning it off takes any.
    @ViewBuilder private var outside: some View {
        SettingRow(Self.outsideLabel, help: "Any program that runs as you can then ask skymac to work, and it still asks before risky steps.", id: "claude.outside") {
            if letsOutside {
                Button("Turn Off") { _ = setOutside(false) }
            } else {
                RealClickButton(title: "Turn On", label: "Turn on: \(Self.outsideLabel)") { hasFailed = !setOutside(true) }
                    .frame(width: 110, height: 30)
            }
        }
        if outsideWasOn {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingNote("It was on before skymac last started. Turn it on if you still want it.")
                Spacer(minLength: 12)
                Button("Leave It Off") { _ = setOutside(false) }
            }
        }
        if hasFailed, !letsOutside { SettingNote("It could not be turned on, since skymac could not open its socket.") }
        if letsOutside, staysOutside {
            SettingNote("It stays on after a restart or an update. Turning it off ends that.")
        } else if letsOutside {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingNote("It is off again when skymac next starts, unless you keep it on. macOS asks for your password for that, once.")
                Spacer(minLength: 12)
                if isKeeping {
                    ProgressView().controlSize(.small)
                } else {
                    RealClickButton(title: "Keep It On", label: "Keep it on: \(Self.outsideLabel)", action: keep).frame(width: 110, height: 30)
                }
            }
            .onDisappear { wasNotKept = false }
            if wasNotKept { SettingNote("It was not kept on. It is on until skymac quits.") }
        }
        if letsOutside {
            SettingNote("To add it to Claude Code, run this line in a terminal. skymac changes no settings of Claude Code itself.")
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: Self.addLine(command)).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.addLine(command), forType: .string)
                }
                .accessibilityLabel("Copy the line")
            }
        }
    }
}

struct SafetyPage: View {
    static let outOfSightLabel = "Let skymac work in apps out of sight"
    static let uncheckedLabel = "Also try apps that skymac has not checked"
    static let tasksLabel = "Tasks at once"

    var target: String?
    /// They turned work out of sight off here.
    var turnedOff: () -> Void = {}
    @AppStorage(HiddenDisplay.key) private var worksOutOfSight = false
    @AppStorage(HiddenDisplay.offBecauseKey) private var offBecause = ""
    @AppStorage(HiddenDisplay.uncheckedKey) private var triesUnchecked = false
    @AppStorage(HiddenDisplay.cameIntoSightKey) private var cameIntoSight = ""
    /// 0 is Automatic.
    @AppStorage(Hands.tasksKey) private var tasks = 0
    /// What fits this Mac.
    var automatic = Hands.automaticTasks()

    var body: some View {
        SettingsScroll("Safety", target: target) {
            PageSection(title: "What asks first") {
                lines(
                    "A press that may send, delete, buy or do something else that is hard to take back",
                    "A control without a name, or one that skymac cannot tell apart from a risky one",
                    "Typing into a terminal, or into a field for payment or sign-in details",
                    "Passing something on to the web after reading your screen history")
            }
            .id("safety.asks")
            PageSection(title: "What is never done") {
                lines(
                    "Using macOS’s own prompts or the login window",
                    "Typing into password fields",
                    "Force Quit, locking or logging out",
                    "skymac or Claude controlling themselves")
            }
            .id("safety.never")
            PageSection(title: "Closed unless you allow it") {
                lines(
                    "Password managers and System Settings",
                    "Shortcuts, scripts and Spotlight, for Claude Code from outside")
                SettingNote("Claude can ask for these with a card, on which you can untick what it may not do. It still asks before it spends money or uses sign-in details. See “\(ClaudePage.asksLabel)” under Claude.")
            }
            .id("safety.closed")
            PageSection(title: "The card") {
                Text("Only your own click says yes. A card waits \(Int(ApprovalCard.seconds)) seconds, or \(Int(ApprovalCard.readingSeconds)) seconds when there is something long to read. No answer means no.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id("safety.card")
            PageSection(title: "Experimental") {
                outOfSight
                unchecked
                tasksAtOnce
            }
        }
    }

    /// On only by a real click, as outside use is. Off by any.
    @ViewBuilder private var outOfSight: some View {
        SettingRow(Self.outOfSightLabel, help: "Calculator, TextEdit, Dictionary, Preview, Pages, Calendar and others like them, if the app is not open yet.", id: "safety.outOfSight") {
            if worksOutOfSight {
                Button("Turn Off") {
                    (worksOutOfSight, triesUnchecked) = (false, false)
                    turnedOff()
                }
            } else {
                RealClickButton(title: "Turn On", label: "Turn on: \(Self.outOfSightLabel)") { (offBecause, worksOutOfSight, triesUnchecked) = ("", true, false) }
                    .frame(width: 110, height: 30)
            }
        }
        SettingNote("It takes memory. It uses a part of macOS that Apple does not document, so an update of macOS can break it. Sound and the clipboard are shared with what you do.")
        if !worksOutOfSight, !offBecause.isEmpty { SettingNote("skymac turned it off, since a check failed twice in a row: \(offBecause).") }
    }

    /// The second switch, which needs the first. On only by a real click too.
    @ViewBuilder private var unchecked: some View {
        SettingRow(Self.uncheckedLabel, help: "A window of such an app can show for a moment. skymac then ends the work and does not use that app again.", id: "safety.unchecked") {
            if worksOutOfSight, triesUnchecked {
                Button("Turn Off") {
                    triesUnchecked = false
                    turnedOff()
                }
            } else {
                RealClickButton(title: "Turn On", label: "Turn on: \(Self.uncheckedLabel)", isEnabled: worksOutOfSight) { triesUnchecked = true }
                    .frame(width: 110, height: 30)
            }
        }
        if !cameIntoSight.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingNote("Not used again, since a window came into sight: \(Self.names(cameIntoSight)).")
                Spacer(minLength: 12)
                Button("Clear the List") { cameIntoSight = "" }
            }
        }
    }

    /// Each line is an identifier and a version.
    static func names(_ lines: String) -> String {
        lines.split(separator: "\n").map { line in
            let parts = line.split(separator: " ")
            let id = String(parts.first ?? "")
            let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? id
            return parts.count > 1 ? "\(name) \(parts[1])" : name
        }
        .joined(separator: ", ")
    }

    /// Work out of sight beside the request in the front. It opens nothing, so any click sets it.
    @ViewBuilder private var tasksAtOnce: some View {
        SettingRow(Self.tasksLabel, help: "How many apps skymac may work in out of sight at the same time.", id: "safety.tasks") {
            Picker(Self.tasksLabel, selection: $tasks) {
                Text("Automatic (\(automatic))").tag(0)
                ForEach(1...Hands.mostTasks, id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        if tasks > automatic { SettingNote("More than \(automatic) may be slow or end early on this Mac.") }
        SettingNote("A task starts only while memory allows it, and the newest ends first when memory is critically short.")
    }

    private func lines(_ lines: String...) -> some View {
        ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
    }
}
