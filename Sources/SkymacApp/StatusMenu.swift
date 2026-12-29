import AppKit
import Recorder
import SkymacLook

/// The menu bar item. skymac has no Dock icon. The arrow is an outline at rest, and filled while
/// Claude works or watches.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    enum Choice: Int { case talk, stop, watch, skills, timeline, search, dashboard, record, history, settings, dryRun, permissions, island, key, notch }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let choose: (Choice) -> Void
    private let opened: () -> Void
    private let doing = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let recording = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let restarted = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pause = NSMenuItem(title: "Pause Recording", action: nil, keyEquivalent: "")
    private var entries: [Choice: NSMenuItem] = [:]
    /// Minutes. The last one has no end.
    private static let pauses = [(5, "For 5 Minutes"), (30, "For 30 Minutes"), (60, "For an Hour"), (0, "Until I Start It Again")]

    init(opened: @escaping () -> Void, choose: @escaping (Choice) -> Void) {
        (self.opened, self.choose) = (opened, choose)
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        doing.isEnabled = false
        menu.addItem(doing)
        let groups: [[(Choice, String)]] = [
            [(.talk, "Talk to Claude"), (.stop, "Stop")], [(.watch, "Watch Me"), (.skills, "Skills…")],
            [(.timeline, "Timeline"), (.search, "Search History…"), (.dashboard, "Open skymac"), (.history, "History…")],
            [(.record, "Start Recording")],
            [(.key, "OpenRouter Key Needs Your OK…"), (.settings, "Settings…"), (.island, "Show What skymac Is Doing"), (.notch, "Show the Notch"), (.dryRun, "Dry Run…"), (.permissions, "Permissions…")],
        ]
        for group in groups {
            if group.first?.0 == .record {
                recording.isEnabled = false
                menu.addItem(recording)
                restarted.isEnabled = false
                menu.addItem(restarted)
                pause.submenu = NSMenu()
                pause.submenu?.autoenablesItems = false
                for (minutes, title) in Self.pauses {
                    let entry = NSMenuItem(title: title, action: #selector(pauseRecording), keyEquivalent: "")
                    entry.target = self
                    entry.tag = minutes
                    pause.submenu?.addItem(entry)
                }
                menu.addItem(pause)
            }
            for (choice, title) in group {
                let entry = menu.addItem(withTitle: title, action: #selector(run), keyEquivalent: "")
                entry.target = self
                entry.tag = choice.rawValue
                entries[choice] = entry
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Quit skymac", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        item.menu = menu
        show(request: nil, lesson: nil)
        showIsland()
    }

    /// The check marks: whether skymac says what it does, and whether the notch is there.
    func showIsland() {
        entries[.island]?.state = IslandPanel.isWanted ? .on : .off
        entries[.notch]?.state = NotchSettings.isShown ? .on : .off
    }

    /// What is being worked on and where, and what the person is showing.
    func show(request: String?, place: String = "Claude", lesson: Teacher.Lesson?, tasks: Int = 0) {
        let isBusy = request != nil || lesson != nil || tasks > 0
        let image = SkyGlyph.image(working: isBusy)
        if request == nil, lesson != nil { image.accessibilityDescription = "skymac, watching what you do" }
        item.button?.image = image
        item.button?.contentTintColor = isBusy ? .systemOrange : nil
        doing.isHidden = !isBusy
        let beside = tasks == 1 ? "1 task out of sight" : "\(tasks) tasks out of sight"
        doing.title = request.map { "\(place): \($0.prefix(60))" } ?? (lesson == nil ? beside : "Watching: \(lesson?.name?.prefix(60) ?? "show me")")
        // It ends the tasks too.
        entries[.stop]?.isEnabled = request != nil || tasks > 0
        entries[.watch]?.title = lesson == nil ? "Watch Me" : "Finish Watching"
    }

    func menuWillOpen(_: NSMenu) {
        opened()
        showRecording()
    }

    /// Whether the screen is recorded, in the menu and to VoiceOver. A picture of it stays out of
    /// the menu bar, where warm means that Claude works.
    func showRecording() {
        let recorder = RecorderHost.shared
        let isReady = recorder.state == .ready
        recording.title =
            switch recorder.state {
            case .starting: "Opening the history"
            case .failed: "Not recording: see History"
            case .ready where recorder.isInterrupted: "Can’t save the recording. Trying again"
            case .ready where recorder.isRecording: "Recording the screen"
            case .ready:
                recorder.pauseRemaining.map { "Paused for \(Duration.seconds($0).formatted(.time(pattern: .minuteSecond)))" } ?? "Not recording"
            }
        restarted.isHidden = recorder.restartedAfterFreeze == nil
        restarted.title = recorder.restartedAfterFreeze.map {
            "Froze, and restarted \($0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened))"
        } ?? ""
        pause.isHidden = !isReady || !recorder.isRecording
        entries[.record]?.isHidden = !isReady || recorder.isRecording
        entries[.record]?.title = recorder.pauseRemaining == nil ? "Start Recording" : "Resume Recording"
        entries[.key]?.isHidden = !isReady || !recorder.keyNeedsPerson
        // skymac's own window opens also without the history.
        for choice in [Choice.timeline, .search] { entries[choice]?.isEnabled = isReady }
    }

    @objc private func pauseRecording(_ entry: NSMenuItem) {
        RecorderHost.shared.pauseRecording(for: entry.tag == 0 ? nil : TimeInterval(entry.tag * 60))
    }

    @objc private func run(_ entry: NSMenuItem) { Choice(rawValue: entry.tag).map(choose) }
}
