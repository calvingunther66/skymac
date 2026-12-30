import AppKit
import SwiftUI
import Testing

@testable import SkymacApp

/// What the pretend sender was given. It may be made to wait, as macOS does while it asks.
final class PretendSender: @unchecked Sendable {
    private let lock = NSLock()
    private var given: [(pid_t, MusicCommand, MusicApp)] = []
    private var status = OSStatus(noErr)
    private var onMain = false
    let gate = DispatchSemaphore(value: 0)
    var waits = false

    var sent: [String] { lock.withLock { given.map { "\($0.0) \($0.1) \($0.2)" } } }
    var wasOnMain: Bool { lock.withLock { onMain } }
    func answer(_ status: OSStatus) { lock.withLock { self.status = status } }

    func send(_ pid: pid_t, _ command: MusicCommand, _ app: MusicApp) -> OSStatus {
        lock.withLock {
            given.append((pid, command, app))
            onMain = onMain || Thread.isMainThread
        }
        if waits { gate.wait() }
        return lock.withLock { status }
    }
}

/// No notification of the Mac's is heard and none is posted.
@MainActor
final class PretendFeed: PlayerFeed {
    var heard: (@MainActor (MusicApp, HeardTrack) -> Void)?
    var quit: (@MainActor (String) -> Void)?
    var starts = 0, stops = 0

    func start(heard: @escaping @MainActor (MusicApp, HeardTrack) -> Void, quit: @escaping @MainActor (String) -> Void) {
        (self.heard, self.quit, starts) = (heard, quit, starts + 1)
    }

    func stop() { (heard, quit, stops) = (nil, nil, stops + 1) }
}

@MainActor
private final class Player {
    let feed = PretendFeed()
    let sender = PretendSender()
    var running: [String: pid_t] = ["com.apple.Music": 41, "com.spotify.client": 52]
    var changes = 0
    lazy var watch: MusicWatch = {
        let watch = MusicWatch(feed: feed, running: { [unowned self] in running[$0] }, sender: sender.send)
        watch.onChange = { [unowned self] in changes += 1 }
        watch.isOn = true
        return watch
    }()

    init() { _ = watch }

    func hear(_ app: MusicApp = .music, _ title: String? = "Song", _ artist: String? = "Someone", _ state: String? = "Playing") {
        feed.heard?(app, HeardTrack(title: title, artist: artist, state: state))
    }

    func press(_ command: MusicCommand, _ app: MusicApp = .music) async throws {
        watch.press(command, app)
        while watch.isSending { try await Task.sleep(for: .milliseconds(5)) }
    }
}

private let song = Island.Player(app: .music)

extension Island {
    /// Open on the first tab with something playing, long enough for the buttons to take a press.
    fileprivate static func playing(_ player: Player? = song) -> Island {
        var island = Island.notched()
        island.take(.player(player), at: 0)
        island.take(.clicked, at: 0)
        return island
    }

    fileprivate typealias Player = Island.Player
}

@MainActor
@Suite struct MusicWatchTests {
    @Test func showsWhatIsHeardAndNothingBeforeThat() {
        let player = Player()
        #expect(player.watch.playing == nil && player.changes == 0)
        player.hear()
        #expect(player.watch.playing == Playing(app: .music, title: "Song", artist: "Someone"))
        player.hear(.music, "Song", nil, "Paused")
        #expect(player.watch.playing == Playing(app: .music, title: "Song", isPlaying: false))
        player.hear(.music, "Song", "Someone", "Stopped")
        #expect(player.watch.playing == nil)
        // A state or a title that is not there says nothing.
        for (title, state) in [("Song", nil), ("Song", "Rewinding"), (nil, "Playing"), ("", "Playing"), (" \n\t ", "Playing"), ("\u{202E}\u{200B}\u{200D}", "Playing")] as [(String?, String?)] {
            player.hear(.music, title, "Someone", state)
            #expect(player.watch.playing == nil, "\(String(describing: title)) \(String(describing: state))")
        }
    }

    @Test func onlyWhatChangesTheRowIsPassedOn() {
        let player = Player()
        player.hear(.music, "Song", "Someone", "Stopped")
        #expect(player.changes == 0, "Nothing was held.")
        for _ in 0..<50 { player.hear() }
        #expect(player.changes == 1)
        player.hear(.spotify, "Two")
        // Said again, Music does not become the one heard last. Its pause is not what is shown.
        player.hear()
        #expect(player.watch.playing?.app == .spotify && player.changes == 2)
        player.hear(.music, "Song", "Someone", "Paused")
        #expect(player.changes == 2)
        player.hear(.spotify, "Two", "Someone", "Stopped")
        player.hear(.spotify, "Two", "Someone", "Stopped")
        #expect(player.watch.playing?.app == .music && player.changes == 3)
    }

    @Test func theOneThatPlaysWinsAndThenTheOneHeardLast() {
        let player = Player()
        player.hear(.music, "One")
        player.hear(.spotify, "Two")
        #expect(player.watch.playing?.app == .spotify)
        player.hear(.spotify, "Two", "Someone", "Paused")
        #expect(player.watch.playing?.app == .music)
        player.hear(.music, "One", "Someone", "Paused")
        #expect(player.watch.playing?.app == .music && player.watch.playing?.isPlaying == false)
        player.hear(.music, "One", "Someone", "Stopped")
        #expect(player.watch.playing?.title == "Two")
    }

    @Test func anAppThatDoesNotRunIsNotListenedTo() {
        let player = Player()
        player.running = [:]
        for app in MusicApp.allCases { player.hear(app) }
        #expect(player.watch.playing == nil && player.changes == 0)
        player.running = ["com.spotify.client": 52]
        player.hear(.music)
        #expect(player.watch.playing == nil)
        player.hear(.spotify)
        #expect(player.watch.playing?.app == .spotify)
        // A false stop for an app that is gone changes nothing by itself: its quit does.
        player.feed.quit?("com.apple.Safari")
        #expect(player.watch.playing != nil)
        player.feed.quit?("com.spotify.client")
        #expect(player.watch.playing == nil)
    }

    @Test func hostileWordsAreOneShortPlainLine() {
        #expect(MusicWatch.clean("a\nb\r\n\tc\u{2028}d\u{2029}e\u{0}f\u{7}") == "a b c d e f")
        let turned = "\u{202E}\u{202D}\u{202A}\u{202B}\u{202C}\u{2066}\u{2067}\u{2068}\u{2069}\u{200E}\u{200F}\u{061C}\u{206A}\u{FEFF}\u{200B}\u{E0041}"
        #expect(MusicWatch.clean("x\(turned)y\(turned)") == "xy")
        #expect(MusicWatch.clean("  Sigur   Rós · 坂本龍一 שלום 👩\u{200D}🎤  ") == "Sigur Rós · 坂本龍一 שלום 👩\u{200D}🎤")
        #expect(MusicWatch.clean(String(repeating: "a", count: 1_000_000)).count == 200)
        // One letter with a mountain of accents is cut too.
        #expect(MusicWatch.clean("e" + String(repeating: "\u{301}", count: 1_000_000)).unicodeScalars.count <= MusicWatch.mostScalars)
        #expect(MusicWatch.clean(String(repeating: "\u{202E}", count: 100_000) + "late").isEmpty)
        #expect(MusicWatch.clean("$(open -a Calculator); tell application \"Finder\"") == "$(open -a Calculator); tell application \"Finder\"", "Words stay words.")
        let player = Player()
        player.hear(.music, "a\u{202E}b\nc", String(repeating: "d ", count: 500))
        #expect(player.watch.playing?.title == "ab c" && player.watch.playing?.artist.count == 200)
    }

    @Test func switchedOffNothingIsObservedOrHeld() {
        let player = Player()
        player.hear()
        let heard = player.feed.heard
        player.watch.isOn = false
        #expect(player.watch.playing == nil && player.feed.stops == 1 && player.feed.heard == nil && player.feed.quit == nil)
        // One that was on its way.
        heard?(.music, HeardTrack(title: "Late", state: "Playing"))
        player.watch.press(.next, .music)
        #expect(player.watch.playing == nil && !player.watch.isSending && player.sender.sent.isEmpty)
        player.watch.isOn = false
        player.watch.isOn = true
        #expect(player.feed.starts == 2 && player.feed.stops == 1 && player.watch.playing == nil)
    }

    @Test func aPressGoesToTheProcessOfThatAppAndOffTheMainThread() async throws {
        let player = Player()
        player.hear(.music)
        player.hear(.spotify)
        #expect(player.sender.sent.isEmpty, "Hearing sends nothing.")
        for command in MusicCommand.allCases { try await player.press(command) }
        try await player.press(.playPause, .spotify)
        #expect(player.sender.sent == ["41 previous music", "41 playPause music", "41 next music", "52 playPause spotify"])
        #expect(!player.sender.wasOnMain)
    }

    @Test func nothingIsSentToAnAppThatDoesNotRunOrWasNotHeard() async throws {
        let player = Player()
        try await player.press(.next)
        player.hear(.music)
        try await player.press(.next, .spotify)
        player.running = [:]
        try await player.press(.playPause)
        #expect(player.sender.sent.isEmpty && player.watch.playing == nil, "It is gone, and so is its row.")
    }

    @Test(.timeLimit(.minutes(1))) func oneAtATime() async throws {
        let player = Player()
        player.hear()
        player.sender.waits = true
        player.watch.press(.next, .music)
        player.watch.press(.next, .music)
        player.watch.press(.previous, .music)
        player.sender.gate.signal()
        while player.watch.isSending { try await Task.sleep(for: .milliseconds(5)) }
        #expect(player.sender.sent == ["41 next music"])
    }

    @Test func aNoTakesTheButtonsAwayUntilTheLineWasSeenAndTheNotchShut() async throws {
        let player = Player()
        player.hear()
        player.sender.answer(-600)
        try await player.press(.next)
        #expect(player.watch.playing?.isRefused == false, "Another failure is not a no.")
        player.sender.answer(MusicWatch.notPermitted)
        try await player.press(.next)
        #expect(player.watch.playing?.isRefused == true && player.watch.playing?.title == "Song")
        try await player.press(.playPause)
        #expect(player.sender.sent.count == 2, "No second try by itself.")
        // The notch shuts as they answer macOS: the line has not been seen yet.
        player.watch.forgetRefusal()
        #expect(player.watch.playing?.isRefused == true)
        player.hear(.music, "Next")
        #expect(player.watch.playing?.isRefused == true)
        player.hear(.spotify)
        #expect(player.watch.playing?.isRefused == false, "A no is for one app.")
        player.watch.sawRefusal()
        player.watch.forgetRefusal()
        player.hear(.spotify, "Song", nil, "Stopped")
        #expect(player.watch.playing?.isRefused == false && player.sender.sent.count == 2)
    }

    /// The codes of the two apps' dictionaries, to a process and never to a name or a bundle that macOS could launch.
    @Test func theEventIsFourCharacterCodesToAProcess() {
        for (app, suite) in [(MusicApp.music, "hook"), (.spotify, "spfy")] {
            for (command, id) in [(MusicCommand.previous, "Prev"), (.playPause, "PlPs"), (.next, "Next")] {
                let event = MusicEvent.descriptor(command, app, to: 4242)
                #expect(event.eventClass == MusicEvent.code(suite) && event.eventID == MusicEvent.code(id))
                #expect(event.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))?.descriptorType == DescType(typeKernelProcessID))
                #expect(event.numberOfItems == 0, "It carries nothing.")
            }
        }
        #expect(MusicEvent.code("hook") == 0x686F_6F6B && MusicEvent.limit <= 60)
    }

    /// One way to the two apps, made in one place, and nothing that starts one, writes or logs.
    @Test func theSourceHasNoWayInOrOut() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let text = try Dictionary(uniqueKeysWithValues: files.map { ($0.path.replacing(sources.path + "/", with: ""), try String(contentsOf: $0, encoding: .utf8)) })
        for name in ["MusicWatch.swift", "MusicSystem.swift", "MusicView.swift"] {
            let code = try #require(text["SkymacApp/" + name])
            for word in ["NSLog", "print(", "Logger", "os_log", ".write(", "FileManager", "UserDefaults", "Journal", "NSPasteboard", "NSAppleScript", "openApplication", "launch(", ".open("] {
                #expect(!code.contains(word), "\(name): \(word)")
            }
        }
        func naming(_ word: String) -> Set<String> { Set(text.filter { $0.value.contains(word) }.map { URL(filePath: $0.key).lastPathComponent }) }
        #expect(naming("MusicWatch(") == ["App.swift"] && naming("MusicEvent.send") == ["App.swift"] && naming("SystemPlayerFeed(") == ["App.swift"])
        #expect(naming("music?.press(") == ["IslandPanel.swift"] && naming("music.press(").isEmpty)
        #expect(text.filter { !$0.key.hasPrefix("SkymacApp/") }.allSatisfy { !$0.value.contains("MusicWatch") && !$0.value.contains("com.spotify.client") })
    }
}

/// Facts and an invented clock.
@Suite struct MusicStateTests {
    private let press = Island.Event.playing(.next, .music)

    @Test func theRowWaitsBeforeItTakesAPress() {
        var island = Island.playing()
        #expect(island.showsMusic)
        #expect(island.take(press, at: 0.5) == [])
        #expect(island.take(press, at: 0.7) == [.playing(.next, .music)])
        // A new title is the same buttons.
        island.take(.player(song), at: 5)
        #expect(island.take(press, at: 5.1) == [.playing(.next, .music)])
        // Another app, or one that came: the click may have been meant for what was there.
        island.take(.player(.init(app: .spotify)), at: 10)
        #expect(island.take(press, at: 12) == [], "Not the app that is there.")
        #expect(island.take(.playing(.next, .spotify), at: 10.5) == [])
        #expect(island.take(.playing(.next, .spotify), at: 10.7) == [.playing(.next, .spotify)])
        island.take(.player(nil), at: 20)
        #expect(!island.showsMusic && island.take(press, at: 25) == [])
        island.take(.player(song), at: 30)
        #expect(island.take(press, at: 30.5) == [] && island.take(press, at: 30.7) == [.playing(.next, .music)])
    }

    @Test func afterANoNothingIsPressed() {
        var island = Island.playing(.init(app: .music, isRefused: true))
        #expect(island.showsMusic && island.take(press, at: 5) == [])
    }

    @Test func neverWhileSkymacWorksShownOrNot() {
        let events: [Island.Event] = [
            .began(id: "one", text: "go", place: "Claude"), .microphone(true), .lesson(Teacher.Lesson(name: nil, start: Island.start)),
            .beside(id: "a", number: 2, app: nil), .asking(true), .covered(true),
        ]
        for event in events {
            for isOn in [true, false] {
                var island = Island.playing()
                island.take(.on(isOn), at: 1)
                island.take(event, at: 2)
                #expect(!island.showsMusic && island.take(press, at: 5) == [], "\(event) \(isOn)")
            }
        }
        // Over, and it is back after a moment.
        var island = Island.playing()
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 1)
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 2)
        island.take(.tick, at: 30)
        #expect(island.showsMusic && island.take(press, at: 30.3) == [] && island.take(press, at: 30.7) == [.playing(.next, .music)])
    }

    @Test func onlyOnTheOpenFirstTabAndNothingSendsByItself() {
        var island = Island.notched()
        var effects: [Island.Effect] = []
        for (index, event) in ([.player(song), .entered, .tick, .left, .clicked, .player(.init(app: .spotify)), .tick, .player(nil), .player(song), .dismissed, .notch(Island.Notch())] as [Island.Event]).enumerated() {
            effects += island.take(event, at: Double(index) * 2)
        }
        #expect(effects.isEmpty)
        #expect(!island.showsMusic && island.take(press, at: 60) == [], "Shut.")
        #expect(island.wake == nil, "No timer at all.")
        var other = Island.playing()
        other.take(.tab(.day), at: 1)
        #expect(!other.showsMusic && other.take(press, at: 5) == [])
        #expect(Island.playing().wake == nil)
    }

    @Test func theSwitchIsOnToBeginWithAndCanBeFound() {
        let defaults = UserDefaults(suiteName: "skymac.tests.music")!
        defaults.removePersistentDomain(forName: "skymac.tests.music")
        #expect(NotchSettings.notch(defaults)?.showsPlaying == true)
        defaults.set(false, forKey: NotchSettings.playing)
        #expect(NotchSettings.notch(defaults)?.showsPlaying == false)
        defaults.removePersistentDomain(forName: "skymac.tests.music")
        #expect(SettingsSearch.control.contains { $0.hit.id == "notch.playing" && $0.words.contains("spotify") })
    }
}

@MainActor
@Suite struct MusicViewTests {
    static let playing = Playing(app: .music, title: "Weightless", artist: "Marconi Union")
    static let looks: [(String, Playing)] = [
        ("playing", playing), ("paused", Playing(app: .spotify, title: "Weightless", artist: "Marconi Union", isPlaying: false)),
        ("long", Playing(app: .music, title: MusicWatch.clean(String(repeating: "A very long title ", count: 20)), artist: MusicWatch.clean(String(repeating: "and band ", count: 30)))),
        ("refused", Playing(app: .music, title: "Weightless", artist: "Marconi Union", isRefused: true)),
    ]

    static func view(_ island: Island, _ playing: Playing?, safeTop: CGFloat = 0, power: PowerFacts = .onBattery) -> IslandView {
        var view = IslandView(island: island.shown, notch: NotchPanelTests.look(safeTop: safeTop, cutout: safeTop > 0 ? 180 : 0, power: power))
        view.playing = playing
        view.more = FirstTabTests.more
        return view
    }

    private func buttons(in view: NSView) -> [RealButtonView] { view.subviews.flatMap { ($0 as? RealButtonView).map { [$0] } ?? buttons(in: $0) } }

    @Test func onlyARealClickPresses() throws {
        var pressed = 0
        for (look, labels) in [
            (Self.looks[0].1, ["Previous track in Music", "Pause in Music", "Next track in Music"]),
            (Self.looks[1].1, ["Previous track in Spotify", "Play in Spotify", "Next track in Spotify"]), (Self.looks[3].1, []),
        ] {
            var view = Self.view(.playing(.init(app: look.app, isRefused: look.isRefused)), look)
            view.control = { _ in pressed += 1 }
            let host = IslandHost(rootView: view)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let found = buttons(in: host)
            // Talk is in the row above.
            #expect(found.compactMap { $0.accessibilityLabel() }.sorted() == (labels + ["Talk to Claude"]).sorted())
            // Where a button is, a click goes to it and not to the symbol on it.
            // In a window that is never shown: where a button is, a click goes to it and not to the symbol on it.
            let window = IslandWindow()
            window.contentView = host
            window.setFrame(NSRect(origin: .zero, size: host.fittingSize), display: true)
            host.layoutSubtreeIfNeeded()
            for button in buttons(in: host) {
                #expect(host.hitTest(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)) === button)
            }
            for button in found {
                #expect(!button.accessibilityPerformPress())
                let middle = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    if type == .leftMouseDown { button.mouseDown(with: event) } else { button.mouseUp(with: event) }
                }
            }
        }
        #expect(pressed == 0)
    }

    /// It gives way between the states: other tests on the main actor wait for moments of their own.
    @Test func staysWithin300PointsInEveryStateWithTheRow() async {
        let access = Island.Event.access(.init(apps: ["Shortcuts", "System Settings", "commands"], until: Island.start + 600, commands: 3, isRunningOne: false))
        let away = Island.Event.away("Calculator")
        let request = Island.Event.began(id: "one", text: String(repeating: "word ", count: 60), place: "Claude")
        let states: [[Island.Event]] = [[], [access], [away, access], [request], [request, away, access], [.on(false), request, access], [.timeUp(true), access]]
        // The longest words and both buttons, and every power line. It is one row, so no more is drawn: others wait for the main actor.
        let recording = RecordingFacts(state: .interrupted(isRecording: true), isSetUp: true)
        for safeTop in [0.0, 38.0] {
            for state in states {
                // The two that differ in height.
                for (name, look) in Self.looks where ["long", "refused"].contains(name) {
                    await Task.yield()
                    var island = Island.playing()
                    island.take(.recorder(recording), at: 0.1)
                    for event in state { island.take(event, at: 1) }
                    let size = IslandHost(rootView: Self.view(island, look, safeTop: safeTop, power: FirstTabTests.charging)).fittingSize
                    #expect(size.width == 360 && size.height <= 300, "\(safeTop) \(name) \(state): \(size)")
                }
            }
        }
    }

    @Test func theRowTakesTheRoomOfTwoLinesAndTheClosedNotchHasNothing() {
        #expect(PlayingRow.height + 4 == 2 * 19 && PlayingRow.lines == 2)
        let closed = Island.notched()
        #expect(IslandHost(rootView: Self.view(closed, Self.playing)).fittingSize == CGSize(width: 192, height: 30))
        #expect(PlayingRow.words(Playing(app: .music, title: "Only")) == "\u{2068}Only\u{2069}")
    }
}

/// Only with SKYMAC_WINDOW_PICTURES. No window is shown, and everything is made up.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil))
struct MusicPictureTests {
    @Test func drawsTheRowAndItsSwitch() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var island = Island.playing()
        island.take(.recorder(RecordingFacts(state: .recording, isSetUp: true)), at: 0.1)
        var tight = island
        tight.take(.access(.init(apps: ["Shortcuts", "commands"], until: Island.start + 600, commands: 2)), at: 1)
        var pictures: [(String, IslandView)] = Self.looks.map { ($0.0, MusicViewTests.view(island, $0.1, power: FirstTabTests.charging)) }
        pictures.append(("tight", MusicViewTests.view(tight, MusicViewTests.playing, safeTop: 38, power: FirstTabTests.charging)))
        for (name, view) in pictures {
            let host = NSHostingView(rootView: view)
            var size = host.fittingSize
            size.height = (size.height / 4).rounded(.up) * 4
            try Self.draw(host, size, to: folder.appending(path: "music-\(name).png"))
        }
        let rows = NotchRows(shows: .constant(true), opensOnClick: .constant(false), isSmall: .constant(false), showsBattery: .constant(true))
        try Self.draw(NSHostingView(rootView: rows.frame(width: 620, height: 520).background(.background)), CGSize(width: 620, height: 520), to: folder.appending(path: "music-settings.png"))
    }

    private static var looks: [(String, Playing)] { MusicViewTests.looks }

    /// It draws at the screen's scale only inside a window. This one is never shown.
    private static func draw(_ host: NSView, _ size: CGSize, to file: URL) throws {
        let window = IslandWindow()
        window.contentView = host
        window.setFrame(NSRect(origin: .zero, size: size), display: true)
        RunLoop.main.run(until: .now + 0.05)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }
}
