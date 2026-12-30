import AppKit
import RecorderShared
import SwiftUI
import Testing

@testable import SkymacApp

/// A recorder that only counts. No test reaches the real one.
@MainActor
private final class PretendRecorder {
    var facts = RecordingFacts(state: .recording, isSetUp: true)
    var pauses: [TimeInterval?] = [], starts = 0

    var control: RecordingSwitch { RecordingSwitch(facts: { self.facts }, pause: { self.pauses.append($0) }, start: { self.starts += 1 }) }
}

private let recording = RecordingFacts(state: .recording, isSetUp: true)
private let timed = RecordingFacts(state: .paused(secondsLeft: 252), isSetUp: true)
private let forGood = RecordingFacts(state: .off, isSetUp: true)
private let notSetUp = RecordingFacts(state: .off)
private let trouble = RecordingFacts(state: .interrupted(isRecording: true), isSetUp: true)
private let all = [
    RecordingFacts(), RecordingFacts(state: .failed, isSetUp: true), recording, timed, forGood, notSetUp, trouble,
    RecordingFacts(state: .interrupted(isRecording: false), isSetUp: true),
]

extension Island {
    /// Open on the first tab, long enough for the buttons to take a press.
    fileprivate static func first(_ facts: RecordingFacts) -> Island {
        var island = Island.notched()
        island.take(.recorder(facts), at: 0)
        island.take(.clicked, at: 0)
        return island
    }
}

@MainActor
@Suite struct RecordingControlsTests {
    @Test func saysWhatTheStatusMenuSaysAndOffersOneButton() {
        #expect(all.map(\.words) == [
            "Opening the history", "Not recording: see History", "Recording the screen", "Paused for 4:12", "Not recording", "Not recording",
            "Can’t save the recording. Trying again", "Can’t save the recording. Trying again",
        ])
        #expect(all.map(\.button) == [nil, nil, .pause, .resume, .resume, nil, .pause, nil])
        #expect(all.map(\.isPaused) == [false, false, false, true, true, false, false, false])
    }

    @Test func aPressDoesOnlyWhatTheButtonSaidAndNeverStartsWhatWasNotSetUp() {
        let recorder = PretendRecorder()
        for facts in all where facts.button != .resume {
            recorder.facts = facts
            recorder.control.press(.resume)
        }
        #expect(recorder.starts == 0 && recorder.pauses.isEmpty)
        for facts in all where facts.button != .pause {
            recorder.facts = facts
            recorder.control.press(.pause)
        }
        #expect(recorder.starts == 0 && recorder.pauses.isEmpty)
        recorder.facts = recording
        recorder.control.press(.pause)
        #expect(recorder.pauses == [1800])
        for facts in [timed, forGood] {
            recorder.facts = facts
            recorder.control.press(.resume)
        }
        #expect(recorder.starts == 2)
    }

    @Test func aPressWaitsAndSoDoesTheButtonThatTakesItsPlace() {
        var island = Island.first(recording)
        #expect(island.take(.press(.pause), at: 0.5) == [])
        #expect(island.take(.press(.resume), at: 1) == [], "Not the button that is there.")
        #expect(island.take(.press(.pause), at: 1) == [.press(.pause)])
        #expect(island.take(.press(.pause), at: 1.2) == [], "Not twice.")
        island.take(.recorder(timed), at: 5)
        #expect(island.take(.press(.resume), at: 5.5) == [])
        #expect(island.take(.press(.resume), at: 5.7) == [.press(.resume)])
        // A request over, and they are back.
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 10)
        #expect(!island.showsRecording && island.take(.press(.resume), at: 12) == [] && island.take(.talk, at: 12) == [])
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 13)
        island.take(.tick, at: 30)
        #expect(island.showsRecording && island.take(.talk, at: 30.3) == [])
        #expect(island.take(.talk, at: 30.7) == [.talk])
    }

    @Test func nothingIsPressedByItself() {
        var island = Island.notched()
        var effects: [Island.Effect] = []
        for (index, facts) in (all + all.reversed()).enumerated() {
            effects += island.take(.recorder(facts), at: Double(index))
            effects += island.take(.clicked, at: Double(index) + 0.8)
            effects += island.take(.tick, at: Double(index) + 0.9)
        }
        #expect(effects.isEmpty)
        // Shut, or on another tab, nothing takes a press.
        var shut = Island.notched()
        shut.take(.recorder(recording), at: 0)
        #expect(shut.take(.press(.pause), at: 5) == [] && shut.take(.talk, at: 5) == [])
        var other = Island.first(recording)
        other.take(.tab(.day), at: 1)
        #expect(other.take(.press(.pause), at: 5) == [] && other.take(.talk, at: 5) == [])
    }

    @Test func talkIsLeftOutWhileSkymacWorksListensOrWatches() {
        #expect(Island.first(recording).canTalk)
        let events: [Island.Event] = [
            .began(id: "one", text: "go", place: "Claude"), .microphone(true), .lesson(Teacher.Lesson(name: nil, start: Island.start)),
            .beside(id: "a", number: 2, app: nil),
        ]
        for event in events {
            for isOn in [true, false] {
                var island = Island.first(recording)
                island.take(.on(isOn), at: 1)
                island.take(event, at: 2)
                #expect(!island.canTalk && !island.shown.canTalk, "\(event) \(isOn)")
                #expect(island.take(.talk, at: 5) == [], "\(event) \(isOn)")
            }
        }
    }

    @Test func theCountdownIsDrawnOnlyWhileItShows() {
        var island = Island.first(timed)
        #expect(island.wake == Island.start + 1)
        island.take(.tick, at: 1)
        #expect(island.wake == Island.start + 2)
        island.take(.tab(.clipboard), at: 1.5)
        #expect(island.wake == nil)
        island.take(.tab(.power), at: 1.6)
        #expect(island.wake != nil)
        island.take(.dismissed, at: 2)
        #expect(island.wake == nil && island.shape == .rest)
        for facts in [recording, forGood, notSetUp, trouble] { #expect(Island.first(facts).wake == nil, "\(facts)") }
        var closed = Island.notched()
        closed.take(.recorder(timed), at: 0)
        #expect(closed.wake == nil)
    }

    @Test func aForgottenPauseShowsOnTheClosedNotch() throws {
        var island = Island.notched()
        island.take(.on(false), at: 0)
        island.take(.recorder(forGood), at: 0)
        #expect(island.shown.recorder.isPaused)
        func view(_ isRecording: Bool, _ isPaused: Bool) -> NotchView { NotchView(isLip: false, isRecording: isRecording, isPaused: isPaused, look: NotchPanelTests.look()) }
        var off = view(false, true)
        off.isOff = true
        #expect(off.spoken.hasSuffix(", not recording"), "Off may be no pause of theirs.")
        #expect(view(false, true).spoken.hasSuffix(", recording paused"))
        #expect(view(true, false).spoken.hasSuffix(", recording") && !view(false, false).spoken.contains("record"))
        func drawn(_ view: NotchView) throws -> Data {
            let host = NSHostingView(rootView: view.frame(width: 192, height: 30))
            host.frame = NSRect(x: 0, y: 0, width: 192, height: 30)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try #require(bitmap.tiffRepresentation)
        }
        let pictures = try [drawn(view(false, false)), drawn(view(false, true)), drawn(view(true, false))]
        #expect(Set(pictures).count == 3)
    }

    private func buttons(in view: NSView) -> [RealButtonView] { view.subviews.flatMap { ($0 as? RealButtonView).map { [$0] } ?? buttons(in: $0) } }

    @Test func onlyARealClickPresses() throws {
        var pressed = 0
        for (facts, labels) in [(recording, ["Pause recording for 30 minutes", "Talk to Claude"]), (timed, ["Resume recording", "Talk to Claude"]), (notSetUp, ["Talk to Claude"])] {
            var view = IslandView(island: Island.first(facts).shown, notch: NotchPanelTests.look())
            (view.press, view.talk) = ({ _ in pressed += 1 }, { pressed += 1 })
            let host = IslandHost(rootView: view)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let found = buttons(in: host)
            #expect(found.compactMap { $0.accessibilityLabel() }.sorted() == labels.sorted())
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

    /// One path to the recorder, and only the person's own controls are on it.
    @Test func thereIsOneWayToPauseAndResume() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let text = try Dictionary(uniqueKeysWithValues: files.map { ($0.path.replacing(sources.path + "/", with: ""), try String(contentsOf: $0, encoding: .utf8)) })
        func naming(_ word: String) -> Set<String> { Set(text.filter { $0.value.contains(word) }.map { URL(filePath: $0.key).lastPathComponent }) }
        for word in [".pauseRecording(for", ".startRecording()", "startRecordingNow"] { #expect(naming(word).isSubset(of: ["RecordingSwitch.swift"]), "\(word): \(naming(word))") }
        #expect(naming("RecordingSwitch.recorder") == ["App.swift", "StatusMenu.swift", "PageHost.swift", "MemoryViews.swift"])
        #expect(naming("recording.press(") == ["IslandPanel.swift"] && naming(".press(.") .isEmpty)
    }
}

@MainActor
@Suite struct BatteryTests {
    @Test func leavesOutWhatIsMissingOrCannotBeRight() {
        let good: [String: Any] = ["NominalChargeCapacity": 9800, "DesignCapacity": 10_000, "CycleCount": 41, "Amperage": 1300, "Voltage": 3875]
        let health = BatteryHealth(good)
        #expect(health.healthLine == "Health 98%, 41 cycles" && health.wattsLine == "5 W into the battery")
        #expect(BatteryHealth(nil) == BatteryHealth() && BatteryHealth([:]).healthLine == nil && BatteryHealth([:]).wattsLine == nil)
        #expect(BatteryHealth(["CycleCount": 1]).healthLine == "1 cycle")
        #expect(BatteryHealth(["NominalChargeCapacity": 9800, "DesignCapacity": 10_000]).healthLine == "Health 98%")
        for odd: [String: Any] in [
            ["NominalChargeCapacity": 0, "DesignCapacity": 10_000], ["NominalChargeCapacity": 12_000, "DesignCapacity": 10_000], ["NominalChargeCapacity": 9000, "DesignCapacity": 0],
            ["NominalChargeCapacity": "9000", "DesignCapacity": 10_000], ["CycleCount": -1], ["CycleCount": 5001],
        ] { #expect(BatteryHealth(odd).healthLine == nil, "\(odd)") }
        for odd: [String: Any] in [
            ["Amperage": -900, "Voltage": 3875], ["Amperage": NSNumber(value: UInt64.max - 900), "Voltage": 3875], ["Amperage": 100_000, "Voltage": 3875],
            ["Amperage": 900], ["Voltage": 3875], ["Amperage": 900, "Voltage": 0],
        ] { #expect(BatteryHealth(odd).wattsLine == nil, "\(odd)") }
    }

    @Test func dropsWattsThenHealthThenTheOldScreens() {
        let more = PowerMore(battery: BatteryHealth(["CycleCount": 41, "Amperage": 1300, "Voltage": 3875]), oldScreens: PowerMore.waiting(.lowBattery))
        let power = PowerFacts.made(46, ac: true, charging: true, full: 72, watts: 30)
        let every = ["1 h 12 min until full", "Charger: 30 W", "Old screens wait for power.", "41 cycles", "5 W into the battery"]
        for room in 0...6 { #expect(PowerTab.lines(power, more, room: room) == Array(every.prefix(room))) }
        #expect(!PowerTab.lines(.onBattery, more, room: 9).contains("5 W into the battery"), "Nothing flows in unplugged.")
        #expect(PowerTab.lines(PowerFacts(), more, room: 9) == ["Old screens wait for power."])
    }

    @Test func saysThatOldScreensWaitOnlyWhenSomeDo() {
        func wait(_ unread: Int, _ held: Int, onlyPluggedIn: Bool = false, onBattery: Bool = true, _ hold: BackgroundWork.Hold?) -> BackgroundWork.Hold? {
            BackgroundWork.oldScreensWait(unread: unread, held: held, onlyPluggedIn: onlyPluggedIn, onBattery: onBattery, hold: hold)
        }
        #expect(wait(0, 0, .inUse) == nil && wait(3, 0, .inUse) == nil, "Caught up, or only new ones.")
        #expect(wait(5, 2, .inUse) == .inUse && wait(5, 2, onBattery: false, .hot) == .hot)
        // Only when plugged in: an idle Mac does not help.
        #expect(wait(5, 2, onlyPluggedIn: true, .inUse) == .lowBattery && wait(5, 0, onlyPluggedIn: true, nil) == .lowBattery)
        #expect(wait(0, 0, onlyPluggedIn: true, .inUse) == nil)
        #expect(wait(5, 0, onlyPluggedIn: true, onBattery: false, nil) == nil)
    }

    @Test(.timeLimit(.minutes(5))) func readsAndArmsNothingWhileItIsShut() async throws {
        var reads = 0, asked = 0, cycles = 41, changes = 0
        var hold: BackgroundWork.Hold? = .inUse
        let watch = BatteryWatch(read: { reads += 1; return ["CycleCount": cycles] }, hold: { asked += 1; return hold }, every: .milliseconds(20))
        watch.onChange = { changes += 1 }
        watch.powerChanged()
        try await Task.sleep(for: .milliseconds(60))
        #expect(reads == 0 && asked == 0 && !watch.isArmed && watch.more == PowerMore())
        watch.isWatched = true
        #expect(reads == 1 && watch.isArmed && watch.more.battery.cycles == 41)
        while watch.more.oldScreens == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(asked == 1 && watch.more.oldScreens == "Old screens wait for power or an idle Mac.")
        // The wait's own change has been told.
        changes = 0
        cycles = 42
        // Other tests hold the main actor for a while, so it waits for the change itself.
        while changes == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(watch.more.battery.cycles == 42 && asked == 1, "The wait is not polled.")
        hold = nil
        watch.powerChanged()
        while watch.more.oldScreens != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(asked == 2)
        // An answer that comes after it has shut is dropped.
        hold = .hot
        watch.powerChanged()
        watch.isWatched = false
        let before = reads
        try await Task.sleep(for: .milliseconds(80))
        #expect(reads == before && !watch.isArmed && watch.more == PowerMore())
        #expect(BatteryWatch.every >= .seconds(5))
    }
}

@MainActor
@Suite struct FirstTabTests {
    static let more = PowerMore(
        battery: BatteryHealth(["NominalChargeCapacity": 9800, "DesignCapacity": 10_000, "CycleCount": 41, "Amperage": 1300, "Voltage": 3875]),
        oldScreens: PowerMore.waiting(.memory))
    static let charging = PowerFacts.made(46, ac: true, charging: true, full: 72, watts: 30, lowPower: true, thermal: .serious)
    static let low = PowerFacts.made(15, ac: false, empty: 45, lowPower: true, thermal: .serious)

    /// It gives way between the states: other tests on the main actor wait for moments of their own.
    @Test func staysWithin300PointsWithEveryLine() async {
        let access = Island.Event.access(.init(apps: ["Shortcuts", "System Settings", "commands"], until: Island.start + 600, commands: 3, isRunningOne: false))
        let away = Island.Event.away("Calculator")
        let request = Island.Event.began(id: "one", text: String(repeating: "word ", count: 60), place: "Claude")
        let states: [[Island.Event]] = [[], [access], [away, access], [request], [request, away, access], [.on(false), request, access]]
        for safeTop in [0.0, 38.0] {
            for state in states {
                for facts in all {
                    for power in [Self.charging, Self.low] {
                        await Task.yield()
                        var island = Island.first(facts)
                        for event in state { island.take(event, at: 1) }
                        var view = IslandView(island: island.shown, notch: NotchPanelTests.look(safeTop: safeTop, cutout: safeTop > 0 ? 180 : 0, power: power))
                        view.more = Self.more
                        let size = IslandHost(rootView: view).fittingSize
                        #expect(size.width == 360 && size.height <= 300, "\(safeTop) \(facts.words) \(state): \(size)")
                    }
                }
            }
        }
    }
}

/// Only with SKYMAC_WINDOW_PICTURES. No window is shown, and everything is made up.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil))
struct ControlsPictureTests {
    @Test func drawsTheFirstTab() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var tight = Island.first(recording)
        tight.take(.access(.init(apps: ["Shortcuts", "commands"], until: Island.start + 600, commands: 2)), at: 1)
        var paused = Island.notched()
        paused.take(.recorder(forGood), at: 0)
        let pictures: [(String, Island, PowerFacts, CGFloat)] = [
            ("recording", .first(recording), .onBattery, 0), ("paused-timed", .first(timed), .onBattery, 0), ("paused-for-good", .first(forGood), .onBattery, 0),
            ("not-set-up", .first(notSetUp), .onBattery, 0), ("trouble", .first(trouble), .onBattery, 0), ("charging-all-lines", .first(recording), Self.charging, 0),
            ("on-battery", .first(recording), Self.low, 0), ("tight", tight, Self.charging, 38), ("closed-paused", paused, .onBattery, 0),
        ]
        for (name, island, power, safeTop) in pictures {
            var view = IslandView(island: island.shown, notch: NotchPanelTests.look(safeTop: safeTop, cutout: safeTop > 0 ? 180 : 0, power: power))
            view.more = FirstTabTests.more
            let host = IslandHost(rootView: view)
            var size = host.fittingSize
            if island.shape == .open { size.height = (size.height / 4).rounded(.up) * 4 }
            // It draws at the screen's scale only inside a window. This one is never shown.
            let window = IslandWindow()
            window.contentView = host
            window.setFrame(NSRect(origin: .zero, size: size), display: true)
            RunLoop.main.run(until: .now + 0.05)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "controls-\(name).png"))
        }
    }

    private static var charging: PowerFacts { FirstTabTests.charging }
    private static var low: PowerFacts { FirstTabTests.low }
}
