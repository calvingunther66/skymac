import AppKit
import IOKit.ps
import SkymacLook
import SwiftUI
import Testing

@testable import SkymacApp

extension Island {
    /// With the notch on and nothing going on.
    static func notched(_ notch: Notch = Notch()) -> Island {
        var island = Island()
        island.take(.notch(notch), at: 0)
        return island
    }
}

/// Facts and an invented clock.
@Suite struct NotchStateTests {
    @Test func restsWithoutAWakeAndOpensAfterALongerDwell() {
        var island = Island.notched()
        #expect(island.shape == .rest && island.wake == nil && island.isIdle && island.isAtTop)
        island.take(.entered, at: 1)
        #expect(island.wake == Island.start + 1.35)
        island.take(.tick, at: 1.3)
        #expect(island.shape == .rest)
        island.take(.tick, at: 1.36)
        #expect(island.shape == .open && island.wake == nil && island.tab == .power)
        island.take(.left, at: 2)
        #expect(island.wake == Island.start + 2.4)
        island.take(.tick, at: 2.41)
        #expect(island.shape == .rest && island.wake == nil)
        // A passing pointer opens nothing.
        island.take(.entered, at: 3)
        island.take(.left, at: 3.2)
        island.take(.tick, at: 4)
        #expect(island.shape == .rest && island.wake == nil)
    }

    @Test func aClickPinsAndAClickElsewhereShuts() {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.left, at: 1)
        #expect(island.shape == .open && island.wake == nil)
        island.take(.clicked, at: 2)
        #expect(island.shape == .rest)
        island.take(.clicked, at: 3)
        island.take(.dismissed, at: 4)
        #expect(island.shape == .rest)
    }

    @Test func withClickOnlyHoverDoesNothing() {
        var island = Island.notched(Island.Notch(opensOnHover: false))
        island.take(.entered, at: 0)
        #expect(island.wake == nil)
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 1)
        island.take(.left, at: 1)
        island.take(.entered, at: 2)
        #expect(island.shape == .pill && island.wake == nil)
        island.take(.clicked, at: 3)
        #expect(island.shape == .open)
    }

    @Test func isALipWhenSmallOrCrowded() {
        #expect(Island.notched(Island.Notch(isSmall: true)).shape == .lip)
        var island = Island.notched()
        island.take(.crowded(true), at: 0)
        #expect(island.shape == .lip && island.isAtTop)
        // With something to say it is the pill below the menus.
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 0)
        #expect(island.shape == .pill && !island.isAtTop)
        island.take(.on(false), at: 0)
        #expect(island.shape == .lip && island.isAtTop)
    }

    @Test func isGoneBelowFullScreenAndWhileItAsks() {
        for event in [Island.Event.covered(true), .asking(true)] {
            var island = Island.notched()
            island.take(.clicked, at: 0)
            island.take(event, at: 1)
            #expect(island.shape == .none && island.wake == nil)
            island.take(.covered(false), at: 2)
            island.take(.asking(false), at: 2)
            #expect(island.shape == .rest, "It comes back shut.")
        }
    }

    @Test func switchedOffItSaysNothingAboutRequests() {
        var island = Island.notched()
        island.take(.on(false), at: 0)
        island.take(.began(id: "one", text: "secret words", place: "Claude"), at: 0)
        island.take(.away("Calculator"), at: 0)
        island.take(.beside(id: "a", number: 2, app: "TextEdit"), at: 0)
        island.take(.access(.init(apps: ["Shortcuts"], until: Island.start + 60)), at: 0)
        #expect(island.shape == .rest)
        island.take(.clicked, at: 0)
        let shown = island.shown
        #expect(shown.shape == .open && shown.words.isEmpty && shown.target == nil && shown.beside.isEmpty && shown.cursor == .idle)
        #expect(shown.awayLine == nil && shown.accessLine == nil && !shown.canStop && !shown.canBring)
        // The window of skymac still says it.
        #expect(island.accessLine != nil && island.mood == .thinking)
        #expect(!island.showsClipboardList)
    }

    @Test func theClipboardListIsOnlyThereWhileNothingRuns() {
        var island = Island.notched()
        island.take(.tab(.clipboard), at: 0)
        #expect(island.tab == .power, "No tab while it is shut.")
        island.take(.clicked, at: 0)
        island.take(.tab(.clipboard), at: 1)
        #expect(island.showsClipboardList)
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 2)
        #expect(island.tab == .power && !island.showsClipboardList)
        island.take(.tab(.clipboard), at: 3)
        #expect(island.tab == .clipboard && !island.showsClipboardList)
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 4)
        island.take(.clicked, at: 5)
        #expect(island.tab == .power, "Shut, it goes back to Power.")

        for event in [Island.Event.beside(id: "a", number: 2, app: nil), .lesson(Teacher.Lesson(name: nil, start: Island.start))] {
            var other = Island.notched()
            other.take(event, at: 0)
            other.take(.clicked, at: 0)
            other.take(.tab(.clipboard), at: 1)
            #expect(!other.showsClipboardList)
        }
    }

    @Test func aTabChangeHoldsTheButtonsForAMoment() {
        var island = Island.notched()
        island.take(.access(.init(apps: ["Shortcuts"], until: Island.start + 600)), at: 0)
        island.take(.clicked, at: 0)
        island.take(.tab(.clipboard), at: 5)
        #expect(island.take(.endAccess, at: 5.5) == [])
        #expect(island.take(.endAccess, at: 5.7) == [.endAccess])
    }

    @Test func withoutANotchItIsAsBefore() {
        var island = Island.notched()
        island.take(.notch(nil), at: 0)
        #expect(island.shape == .none && island.wake == nil && !island.isAtTop)
    }
}

/// No window is shown here.
@MainActor
@Suite struct NotchPanelTests {
    private let screen = CGRect(x: 0, y: 0, width: 1637, height: 1024)
    private var visible: CGRect { CGRect(x: 0, y: 0, width: 1637, height: 994) }

    static func look(safeTop: CGFloat = 0, cutout: CGFloat = 0, power: PowerFacts = .onBattery) -> NotchLook {
        NotchLook(band: max(30, safeTop), safeTop: safeTop, cutout: cutout, power: power)
    }

    private func size(_ island: Island, _ look: NotchLook = NotchPanelTests.look()) -> CGSize {
        IslandHost(rootView: IslandView(island: island.shown, notch: look)).fittingSize
    }

    @Test func hangsFromTheTopEdgeInTheMiddle() {
        let band = IslandPlace.band(screen: screen, visible: visible)
        #expect(band == 30 && IslandPlace.band(screen: screen, visible: screen) == 30 && IslandPlace.band(screen: screen, visible: screen, safeTop: 38) == 38)
        #expect(IslandPlace.isMenuBarHidden(screen: screen, visible: screen) && !IslandPlace.isMenuBarHidden(screen: screen, visible: visible))
        func frame(_ width: CGFloat, _ height: CGFloat) -> CGRect { IslandPlace.notchFrame(size: CGSize(width: width, height: height), screen: screen) }
        #expect(frame(192, 30) == CGRect(x: 722, y: 994, width: 192, height: 30))
        #expect(frame(64, 6) == CGRect(x: 786, y: 1018, width: 64, height: 6))
        #expect(frame(200, 30) == CGRect(x: 718, y: 994, width: 200, height: 30))
        #expect(frame(360, 152) == CGRect(x: 638, y: 872, width: 360, height: 152))
    }

    @Test func theTopEdgeIsStillOnIt() {
        let frame = CGRect(x: 722, y: 994, width: 192, height: 30)
        #expect(IslandPlace.holds(frame, CGPoint(x: 800, y: 1024)) && IslandPlace.holds(frame, CGPoint(x: 914, y: 1000)))
        #expect(!IslandPlace.holds(frame, CGPoint(x: 800, y: 993)) && !IslandPlace.holds(frame, CGPoint(x: 915, y: 1000)))
    }

    @Test func staysAtItsLevelAndInTheMenuBar() {
        let window = IslandWindow()
        // What the timeline's share button does to every other window.
        window.level = .screenSaver + 1
        #expect(window.level == .statusBar)
        let frame = NSRect(x: 722, y: 994, width: 192, height: 30)
        #expect(window.constrainFrameRect(frame, to: NSScreen.seen.first) == frame)
        #expect(window.windowNumber > 0, "It can be covered before it is shown.")
    }

    @Test func hasTheSizesOfTheSpecification() {
        var island = Island.notched()
        #expect(size(island) == CGSize(width: 192, height: 30))
        island.take(.crowded(true), at: 0)
        #expect(size(island) == CGSize(width: 64, height: 6))
        for mood in Island.Mood.allCases where mood != .needsYou {
            var busy = Island.example(mood)
            busy.take(.notch(Island.Notch()), at: 0)
            let width: CGFloat = mood == .failed ? 320 : [.done, .stopped].contains(mood) ? 280 : 200
            #expect(size(busy) == CGSize(width: width, height: 30), "\(mood)")
            busy.take(.clicked, at: 0)
            let open = size(busy)
            #expect(open.width == 360 && open.height <= 300, "\(mood): \(open)")
        }
        var open = Island.notched()
        open.take(.clicked, at: 0)
        #expect(size(open).width == 360 && (120...170).contains(size(open).height), "\(size(open))")
    }

    @Test func theMostThereCanBeStillFits() {
        for count in [0, 2, 4] {
            for isAway in [true, false] {
                var island = Island.withTasks(count, isAway: isAway)
                island.take(.notch(Island.Notch()), at: 0)
                island.take(.clicked, at: 0)
                #expect(size(island).height <= 300, "\(count) \(isAway): \(size(island))")
            }
        }
    }

    @Test func goesRoundARealNotch() {
        let look = Self.look(safeTop: 38, cutout: 180)
        #expect(look.rest == CGSize(width: 308, height: 38) && look.lip == CGSize(width: 180, height: 38) && look.rowHeight == 68)
        var island = Island.notched()
        #expect(size(island, look) == CGSize(width: 308, height: 38))
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 0)
        #expect(size(island, look) == CGSize(width: 200, height: 68))
    }

    @Test func theMenusAreInItsWayFromEightPointsBefore() {
        let rest = CGRect(x: 722, y: 994, width: 192, height: 30)
        #expect(!MenuReach.isCrowded(menuEnd: nil, rest: rest) && !MenuReach.isCrowded(menuEnd: 714, rest: rest))
        #expect(MenuReach.isCrowded(menuEnd: 715, rest: rest))
    }

    @Test func theHistoryCoversItBeforeItGrowsAndAWhileAfterItShrinks() async throws {
        var told: [CGRect?] = []
        let mask = HistoryMask { _, rect in told.append(rect) }
        let top = NSScreen.seen.first?.frame.maxY ?? 0
        let small = CGRect(x: 718, y: 994, width: 200, height: 30), large = CGRect(x: 638, y: 872, width: 360, height: 152)
        func global(_ frame: CGRect) -> CGRect { HistoryMask.global(frame, top: top) }
        #expect(HistoryMask.global(small, top: 1024) == CGRect(x: 718, y: 0, width: 200, height: 30))
        mask.words(in: small, window: 7)
        mask.words(in: large, window: 7)
        #expect(told == [global(small), global(large)])
        mask.words(in: small, window: 7)
        #expect(told.last == global(large), "It stays large for a while.")
        try await wait { told.last == global(small) }
        #expect(told.last == global(small))
        // Gone, and back before it was taken off.
        mask.words(in: nil, window: 7)
        mask.words(in: small, window: 7)
        try await Task.sleep(for: .seconds(HistoryMask.keeps + 0.3))
        #expect(told.last == global(small))
        mask.words(in: nil, window: 7)
        #expect(told.last == global(small))
        try await wait { told.last == .some(nil) }
        #expect(told.last == .some(nil))
        // Rest and lip were never covered, and a window without a number cannot be.
        let count = told.count
        HistoryMask { _, rect in told.append(rect) }.words(in: nil, window: 7)
        mask.words(in: small, window: -1)
        #expect(told.count == count)
    }

    /// Longer than the cover is kept, however busy the main thread is with other tests.
    private func wait(_ done: () -> Bool) async throws {
        let end = Date.now + 20
        while !done(), .now < end { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func theSettingsSayWhatTheNotchDoes() throws {
        let suite = "skymac.tests.notch"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(NotchSettings.notch(defaults) == Island.Notch(opensOnHover: true, isSmall: false))
        defaults.set(true, forKey: NotchSettings.opensOnClick)
        defaults.set(true, forKey: NotchSettings.isSmall)
        #expect(NotchSettings.notch(defaults) == Island.Notch(opensOnHover: false, isSmall: true))
        defaults.set(false, forKey: NotchSettings.shows)
        #expect(NotchSettings.notch(defaults) == nil)
        #expect(NSImage(systemSymbolName: WindowPage.notch.symbol, accessibilityDescription: nil) != nil)
    }
}

extension PowerFacts {
    static func made(_ percent: Int, ac: Bool, charging: Bool = false, empty: Int = 0, full: Int = 0, watts: Int? = nil, lowPower: Bool = false, thermal: ProcessInfo.ThermalState = .nominal) -> PowerFacts {
        PowerFacts(
            source: [
                kIOPSCurrentCapacityKey: percent, kIOPSMaxCapacityKey: 100, kIOPSPowerSourceStateKey: ac ? kIOPSACPowerValue : kIOPSBatteryPowerValue,
                kIOPSIsChargingKey: charging, kIOPSTimeToEmptyKey: empty, kIOPSTimeToFullChargeKey: full,
            ], adapter: watts.map { [kIOPSPowerAdapterWattsKey: $0] }, lowPower: lowPower, thermal: thermal)
    }

    static let onBattery = made(82, ac: false, empty: 220)
}

@MainActor
@Suite struct PowerFactsTests {
    @Test func saysWhatIsKnown() {
        let charging = PowerFacts.made(82, ac: true, charging: true, full: 72, watts: 30)
        #expect(charging.headline == "82% · Charging" && charging.lines == ["1 h 12 min until full", "Charger: 30 W"])
        #expect(PowerFacts.onBattery.headline == "82% · On battery" && PowerFacts.onBattery.lines == ["3 h 40 min left"])
        #expect(PowerFacts.made(100, ac: true, watts: 30).headline == "100% · Charged")
        #expect(PowerFacts.made(100, ac: true, watts: 30).lines == ["Charger: 30 W"])
        #expect(PowerFacts.made(82, ac: true).headline == "82% · Plugged in, not charging")
        #expect(PowerFacts.made(82, ac: false, empty: -1).lines == ["Working out the time."])
        #expect(PowerFacts.made(40, ac: false, empty: 45).lines == ["45 min left"])
        #expect(PowerFacts.made(20, ac: false, lowPower: true, thermal: .serious).lines == ["Low battery.", "Low Power Mode is on.", "The Mac is running hot."])
        #expect(PowerFacts.made(21, ac: false, thermal: .fair).lines == [])
        let none = PowerFacts(source: nil, adapter: nil)
        #expect(none.headline == "This Mac has no battery." && none.lines == [] && none.spoken == nil)
        #expect(charging.spoken == "Battery 82 percent, charging")
    }

    @Test func readsOnlyWhileItRunsAndSaysWhenSomethingChanged() {
        var percent = 50, changes = 0
        let feed = PowerFeed { PowerFacts.made(percent, ac: false) }
        feed.onChange = { changes += 1 }
        #expect(!feed.isRunning && feed.facts == PowerFacts())
        feed.start()
        #expect(feed.facts.percent == 50)
        feed.update()
        percent = 49
        feed.update()
        #expect(changes == 1 && feed.facts.percent == 49)
        feed.stop()
        percent = 48
        feed.update()
        #expect(!feed.isRunning && changes == 1)
    }
}

/// Only with SKYMAC_WINDOW_PICTURES. No window is shown, and the power is made up.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil))
struct NotchPictureTests {
    @Test func drawsTheNotch() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lip = Island.notched()
        lip.take(.crowded(true), at: 0)
        var recording = Island.notched()
        recording.take(.recording(true), at: 0)
        var pill = Island.example(.thinking)
        pill.take(.notch(Island.Notch()), at: 0)
        var open = Island.notched()
        open.take(.clicked, at: 0)
        var busy = pill
        busy.take(.clicked, at: 0)
        busy.take(.tab(.clipboard), at: 1)
        let charging = PowerFacts.made(46, ac: true, charging: true, full: 72, watts: 30)
        let pictures: [(String, Island, PowerFacts)] = [
            ("rest", recording, .onBattery), ("rest-charging", Island.notched(), charging), ("lip", lip, .onBattery), ("pill", pill, .onBattery),
            ("open-power", open, charging), ("busy", busy, .onBattery),
        ]
        var list = open
        list.take(.tab(.clipboard), at: 1)
        let now = Date.now
        let rows = [
            ("Meet at the north door at half past three", 5.0), ("https://example.com/notes/2026", 200), ("func notchFrame(size: CGSize, screen: CGRect) -> CGRect {", 900),
            ("Oat milk, lemons, rye bread", 1500), ("The second paragraph says the same thing twice, so one of the two can go without any loss", 2000),
            ("Thanks, that works for me.", 2500), ("A seventh row, below the fold", 3000),
        ].enumerated().map { Clip(id: $0.offset, text: $0.element.0, copied: now - $0.element.1) }
        let clipboards: [(String, ClipLook)] = [
            ("clipboard-off", ClipLook()), ("clipboard-on", ClipLook(state: .on, rows: rows, now: now)),
            ("clipboard-empty", ClipLook(state: .on, now: now)), ("clipboard-paused", ClipLook(state: .paused, rows: Array(rows.prefix(2)), now: now, isCopied: true)),
            ("clipboard-blocked", ClipLook(state: .blocked)),
            ("clipboard-skipping", ClipLook(state: .on, rows: rows, now: now, isSkipping: true)),
            ("clipboard-hidden", ClipLook(state: .on, rows: rows, now: now, hidesText: true)),
            ("clipboard-hidden-one-shown", ClipLook(state: .on, rows: rows, now: now, hidesText: true)),
        ]
        let all = pictures.map { ($0.0, $0.1, $0.2, ClipLook(isHidden: $0.0 == "busy")) } + clipboards.map { ($0.0, list, PowerFacts.onBattery, $0.1) }
        for (name, island, power, clips) in all {
            let host = IslandHost(rootView: IslandView(island: island, notch: NotchPanelTests.look(power: power), clips: clips))
            var size = host.fittingSize
            size.height = (size.height / 4).rounded(.up) * 4
            // It draws at the screen's scale only inside a window. This one is never shown.
            let window = IslandWindow()
            window.contentView = host
            window.setFrame(NSRect(origin: .zero, size: size), display: true)
            RunLoop.main.run(until: .now + 0.05)
            // As if the pointer rested on the second row.
            if name == "clipboard-hidden-one-shown" {
                try #require(ClipNotchTests.areas(in: host).first).moved(36)
                RunLoop.main.run(until: .now + 0.2)
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "notch-\(name).png"))
        }
        let settings = [("light", NSAppearance.Name.aqua, [String]()), ("dark", .darkAqua, []), ("ignored-light", .aqua, ["Mail", "Messages"]), ("ignored-dark", .darkAqua, ["Mail", "Messages"])]
        for (name, look, ignored) in settings {
            let rows = NotchRows(shows: .constant(true), opensOnClick: .constant(false), isSmall: .constant(false), showsBattery: .constant(true), keeps: .constant(true), ignored: ignored, appName: { $0 })
            let host = NSHostingView(rootView: rows.frame(width: 640, height: 900).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: look)
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "settings-notch-\(name).png"))
        }
    }
}
