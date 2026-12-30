import AppKit
import SwiftUI
import Testing

@testable import SkymacApp

/// A calendar with made-up events. It counts what is asked of it; nothing of macOS's is touched.
@MainActor
private final class PretendDays: EventSource {
    var access = CalendarAccess.unasked
    /// What their answer to the pretend prompt is.
    var answer = CalendarAccess.granted
    var list: [DayEvent] = []
    var asked = 0, reads = 0
    /// Their answer is still to come.
    var isSlow = false
    var pending: (@MainActor @Sendable () -> Void)?
    var onChange: () -> Void = {}

    func ask(_ done: @escaping @MainActor @Sendable () -> Void) {
        asked += 1
        if isSlow { return pending = done }
        access = answer
        done()
    }

    func calendars() -> [DayCalendar] {
        reads += 1
        return [DayCalendar(id: "work", title: "Work"), DayCalendar(id: "home", title: "Home")]
    }

    func events(from: Date, to: Date) -> [DayEvent] {
        reads += 1
        return list.filter { $0.end > from && $0.start < to }
    }
}

/// Makes no sound.
@MainActor
private final class PretendChime: Chime {
    var played = 0
    func play() { played += 1 }
}

/// A watcher with a pretend clock, calendar and sound, and settings of its own.
@MainActor
private final class DayDesk {
    let calendar = PretendDays(), chime = PretendChime()
    let workspace = NotificationCenter(), everywhere = NotificationCenter()
    let suite = "skymac.tests.day." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    /// Noon of a day, so that "tomorrow" means the same in every time zone.
    var now = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000)) + 12 * 3600
    var canSound = true
    var isAway = false
    var opened: [URL] = []
    var changes = 0

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    func watch() -> DayWatch {
        let day = DayWatch(
            source: calendar, chime: chime, open: { [unowned self] in opened.append($0) }, canSound: { [unowned self] in canSound },
            isAway: { [unowned self] in isAway },
            defaults: defaults, now: { [unowned self] in now }, workspace: workspace, center: everywhere)
        day.onChange = { [unowned self] in changes += 1 }
        return day
    }

    func event(_ id: String, in minutes: Double, lasting: Double = 30, title: String? = nil, calendar: String = "work", texts: [String] = []) -> DayEvent {
        DayEvent(id: id, calendar: calendar, title: title ?? id, start: now + minutes * 60, end: now + (minutes + lasting) * 60, texts: texts)
    }

    /// With the events on and allowed.
    func allowed(_ events: [DayEvent]) -> DayWatch {
        (calendar.access, calendar.list) = (.granted, events)
        defaults.set(true, forKey: DayWatch.eventsKey)
        return watch()
    }
}

private func rows(_ look: DayLook) -> [DayLook.Row] { if case .list(let rows) = look.events { rows } else { [] } }

@MainActor
@Suite struct DayAccessTests {
    @Test func nothingAsksWithoutTheirClick() {
        let desk = DayDesk()
        let day = desk.watch()
        day.tick()
        day.reload()
        day.isWatched = true
        _ = (day.look(isHidden: false), day.closed, day.calendars(), day.due)
        day.perform(.start(5))
        day.wasReset()
        #expect(desk.calendar.asked == 0 && desk.calendar.reads == 0 && day.look(isHidden: false).events == .off)
        // The switch is on, but macOS was never asked or has forgotten: a launch asks nothing.
        desk.defaults.set(true, forKey: DayWatch.eventsKey)
        let again = desk.watch()
        again.reload()
        again.tick()
        _ = again.calendars()
        #expect(desk.calendar.asked == 0 && desk.calendar.reads == 0 && again.look(isHidden: false).events == .off)
        again.perform(.showEvents)
        #expect(desk.calendar.asked == 1 && again.look(isHidden: false).events == .list([]))
    }

    @Test func aNoIsSaidInOneLineAndNothingIsRead() {
        let desk = DayDesk()
        desk.calendar.answer = .denied
        let day = desk.watch()
        day.showEvents(true)
        day.showEvents(true)
        #expect(desk.calendar.asked == 1 && desk.calendar.reads == 0 && day.look(isHidden: false).events == .denied && day.calendars().isEmpty)
        day.showEvents(false)
        #expect(day.look(isHidden: false).events == .off)
    }

    /// While the question is up it is not asked again, and the Notch page is told of the answer.
    @Test func theQuestionIsKnownWhileItIsUp() {
        let desk = DayDesk()
        desk.calendar.isSlow = true
        let day = desk.watch()
        var answers = 0
        let observer = desk.everywhere.addObserver(forName: DayWatch.answered, object: nil, queue: nil) { _ in MainActor.assumeIsolated { answers += 1 } }
        defer { desk.everywhere.removeObserver(observer) }
        day.showEvents(true)
        day.showEvents(true)
        #expect(day.isAsking && desk.calendar.asked == 1 && answers == 0)
        desk.calendar.access = .granted
        desk.calendar.pending?()
        #expect(!day.isAsking && answers == 1)
    }

    /// The press reaches the watcher only from the Day tab, once the button has been there for a moment.
    @Test func theButtonTakesNoEarlyPressAndNoneElsewhere() {
        var island = Island.notched()
        #expect(island.take(.day(.showEvents), at: 0) == [])
        island.take(.clicked, at: 0)
        #expect(island.take(.day(.showEvents), at: 1) == [], "Not on the Power tab.")
        island.take(.tab(.day), at: 1)
        #expect(island.showsDay && island.showsEvents)
        #expect(island.take(.day(.showEvents), at: 1.3) == [] && island.take(.day(.start(5)), at: 1.3) == [])
        #expect(island.take(.day(.showEvents), at: 1.7) == [.day(.showEvents)])
        #expect(island.take(.day(.start(5)), at: 2) == [.day(.start(5))])
        #expect(island.take(.day(.pause), at: 2.2) == [], "Other buttons came.")
        #expect(island.take(.day(.pause), at: 2.7) == [.day(.pause)])
        #expect(island.take(.day(.change(1)), at: 2.8) == [.day(.change(1))])
        island.take(.dayChanged, at: 5)
        #expect(island.take(.day(.join("a")), at: 5.2) == [] && island.take(.day(.join("a")), at: 6) == [.day(.join("a"))])
        // Lock sends this.
        island.take(.dismissed, at: 7)
        #expect(!island.showsDay && island.tab == .power)
    }

    @Test func titlesAreHiddenWhileSkymacWorks() {
        for event in [Island.Event.began(id: "one", text: "go", place: "Claude"), .beside(id: "a", number: 2, app: nil), .lesson(Teacher.Lesson(name: nil, start: Island.start))] {
            var island = Island.notched()
            island.take(event, at: 0)
            island.take(.clicked, at: 0)
            island.take(.tab(.day), at: 1)
            #expect(island.showsDay && !island.showsEvents)
            #expect(island.take(.day(.join("a")), at: 3) == [] && island.take(.day(.showEvents), at: 3) == [])
            // Also with "Show what skymac is doing" off.
            island.take(.on(false), at: 4)
            #expect(!island.showsEvents)
        }
        let desk = DayDesk()
        let day = desk.allowed([desk.event("a", in: 5, title: "Sentinel")])
        #expect(day.look(isHidden: true).events == .hidden && !String(describing: day.look(isHidden: true)).contains("Sentinel"))
    }

    /// The same event with another link: VoiceOver says the new host.
    @Test func joinSaysTheHostOfTheLinkItOpens() async throws {
        func button(_ view: NSView) -> RealButtonView? { view as? RealButtonView ?? view.subviews.lazy.compactMap(button).first }
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.day), at: 1)
        var view = IslandView(island: island, notch: NotchPanelTests.look())
        view.day = DayLook(events: .list([DayLook.Row(id: "a", time: "14:30", title: "Call", host: "zoom.us")]))
        let host = IslandHost(rootView: view)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        #expect(try #require(button(host)).accessibilityLabel() == "Join on zoom.us")
        view.day = DayLook(events: .list([DayLook.Row(id: "a", time: "14:30", title: "Call", host: "teams.live.com")]))
        host.rootView = view
        host.layoutSubtreeIfNeeded()
        let found = try #require(button(host))
        #expect(found.accessibilityLabel() == "Join on teams.live.com" && found.toolTip == "teams.live.com")
    }

    /// A real click, and only that: VoiceOver's press does nothing.
    @Test func showAndJoinAreRealClickButtons() {
        func buttons(_ view: NSView) -> [RealButtonView] { (view as? RealButtonView).map { [$0] } ?? view.subviews.flatMap(buttons) }
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.day), at: 1)
        for (events, titles) in [(DayLook.Events.off, ["Show my next events"]), (.list([DayLook.Row(id: "a", time: "14:30", title: "Call", host: "zoom.us")]), ["Join"]), (.list([DayLook.Row(id: "a", time: "14:30", title: "Call")]), [])] {
            var view = IslandView(island: island, notch: NotchPanelTests.look())
            view.day = DayLook(events: events)
            view.dayAction = { _ in Issue.record("Pressed without a click.") }
            let host = IslandHost(rootView: view)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let found = buttons(host)
            #expect(found.map(\.title) == titles)
            for button in found { #expect(!button.accessibilityPerformPress()) }
            if titles == ["Join"] { #expect(found[0].toolTip == "zoom.us" && found[0].accessibilityLabel() == "Join on zoom.us") }
        }
    }
}

@Suite struct MeetingLinkTests {
    @Test(arguments: [
        "https://zoom.us/j/123", "https://us02web.zoom.us/j/1?pwd=abc", "https://meet.google.com/abc-defg-hij", "https://teams.microsoft.com/l/meetup-join/19%3ameeting",
        "https://teams.live.com/meet/9", "https://company.webex.com/meet/x", "https://webex.com/x", "https://facetime.apple.com/join#v=1", "HTTPS://Zoom.US/j/1", "https://zoom.us:443/j/1",
    ])
    func knownHostsOverHttps(_ link: String) {
        #expect(MeetingLink.url(link) != nil)
    }

    @Test(arguments: [
        "https://evil-zoom.us/j/1", "https://zoom.us.evil.com/j/1", "https://evilzoom.us", "https://google.com/x", "https://apple.com", "https://microsoft.com",
        "http://zoom.us/j/1", "zoommtg://zoom.us/join", "zoom.us/j/1", "https://user@zoom.us/j/1", "https://user:pass@zoom.us/j/1", "https://zoom.us@evil.com/j/1",
        "https://evil.com\\@zoom.us/j/1", "https://zoom.us\\.evil.com", "https://evil.com/?u=https://zoom.us", "https://evil.com#@zoom.us",
        "https://zооm.us/j/1", "https://zoom\u{3002}us/j/1", "https://zoom.us\u{2215}@evil.com", "https://zoom.us/\u{202E}moc.live", "https://zoom\u{200B}.us/j",
        "https://xn--zm-fmc.us", "https://zoom%2Eus/j", "https://evil.com%2F.zoom.us", "https://.zoom.us", "https://zoom..us", "https://zoom.us./j", "https:///zoom.us", "https://[::1]/zoom.us",
    ])
    func nothingElse(_ link: String) {
        #expect(MeetingLink.url(link) == nil)
    }

    @Test func isFoundInTheUrlTheLocationAndTheNotes() {
        func host(_ texts: [String]) -> String? { MeetingLink.find(in: texts)?.absoluteString }
        #expect(host(["https://zoom.us/j/1"]) == "https://zoom.us/j/1")
        #expect(host(["Room 4", "Join at https://meet.google.com/abc."]) == "https://meet.google.com/abc")
        #expect(host(["<a href=\"https://teams.live.com/meet/9\">Join</a>"]) == "https://teams.live.com/meet/9")
        #expect(host(["<https://zoom.us/j/7>"]) == "https://zoom.us/j/7")
        #expect(host(["https://evil.com/a https://zoom.us.evil.com https://zoom.us/j/2"]) == "https://zoom.us/j/2")
        #expect(host(["https://evil.com", "Room 4", "http://zoom.us/j/1"]) == nil)
    }
}

@MainActor
@Suite struct DayEventTests {
    @Test func threeOfTodayAndTomorrowThatHaveNotEnded() {
        let desk = DayDesk()
        var allDay = desk.event("all day", in: 1), declined = desk.event("declined", in: 2), cancelled = desk.event("cancelled", in: 3)
        (allDay.isAllDay, declined.isDeclined, cancelled.isCancelled) = (true, true, true)
        let day = desk.allowed([
            desk.event("second", in: 90, texts: ["https://zoom.us/j/1"]), desk.event("over", in: -60), desk.event("first", in: 12), allDay, declined, cancelled,
            desk.event("third", in: 24 * 60, texts: ["https://evil-zoom.us/j/1"]), desk.event("fourth", in: 25 * 60), desk.event("in two days", in: 49 * 60),
        ])
        let shown = rows(day.look(isHidden: false))
        #expect(shown.map(\.title) == ["first", "second", "third"])
        #expect(shown.map(\.note) == ["in 12 min", nil, "tomorrow"])
        #expect(shown.map(\.host) == [nil, "zoom.us", nil])
        desk.now += 12 * 60
        #expect(rows(day.look(isHidden: false)).first?.note == "now")
        day.perform(.join("first"))
        day.perform(.join("third"))
        #expect(desk.opened == [], "Only an event with such a link.")
        day.perform(.join("second"))
        #expect(desk.opened == [URL(string: "https://zoom.us/j/1")!])
    }

    @Test func aCalendarThatIsOffIsLeftOut() {
        let desk = DayDesk()
        let day = desk.allowed([desk.event("work", in: 5), desk.event("home", in: 6, calendar: "home")])
        desk.defaults.set("work", forKey: DayWatch.offKey)
        day.reload()
        #expect(rows(day.look(isHidden: false)).map(\.title) == ["home"])
    }

    @Test func aChangeInTheCalendarOrTheDayReadsAgain() {
        let desk = DayDesk()
        let day = desk.allowed([])
        desk.calendar.list = [desk.event("new", in: 5)]
        desk.calendar.onChange()
        #expect(rows(day.look(isHidden: false)).map(\.title) == ["new"])
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            let reads = desk.calendar.reads
            desk.everywhere.post(name: name, object: nil)
            #expect(desk.calendar.reads == reads + 1)
        }
    }

    /// Off to begin with: then ten minutes before, the time and never the title.
    @Test func theClosedNotchSaysTheTimeOnly() {
        let desk = DayDesk()
        let day = desk.allowed([desk.event("Sentinel", in: 30)])
        let start = desk.now + 30 * 60
        desk.now += 25 * 60
        #expect(day.closed == nil && day.due == nil)
        desk.defaults.set(true, forKey: DayWatch.closedKey)
        #expect(day.closed?.text == DayWatch.time(start) && day.closed?.spoken.contains("Sentinel") == false && day.due == start)
        desk.now = start - 11 * 60
        #expect(day.closed == nil && day.due == start - 600)
        desk.now = start
        #expect(day.closed == nil && day.due == nil)
    }
}

@MainActor
@Suite struct DayTimerTests {
    @Test func startsPausesResumesAddsAndCancels() {
        let desk = DayDesk()
        let day = desk.watch()
        #expect(day.look(isHidden: false).timer == .idle(10) && day.closed == nil)
        day.perform(.change(-20))
        #expect(day.minutes == 1)
        day.perform(.change(500))
        #expect(day.minutes == 180)
        day.perform(.start(25))
        #expect(day.closed?.text == "25:00" && day.closed?.isRunning == true && day.closed?.spoken == "25 minutes left")
        desk.now += 13 * 60 + 56
        #expect(day.look(isHidden: false).timer == .running("11:04", spoken: "12 minutes left") && day.closed?.text == "11:04")
        day.perform(.pause)
        desk.now += 3600
        #expect(day.look(isHidden: false).timer == .paused("11:04", spoken: "12 minutes left, paused") && day.closed?.isPaused == true)
        day.perform(.addFive)
        day.perform(.resume)
        #expect(day.timer == .running(desk.now + 964))
        desk.now += 920
        #expect(day.closed?.text == "0:44" && day.closed?.spoken == "1 minute left")
        day.perform(.cancel)
        #expect(day.timer == .none && day.closed == nil && desk.defaults.object(forKey: DayWatch.endsKey) == nil)
        for _ in 0..<50 { day.perform(.addFive) }
        day.perform(.start(180))
        day.perform(.addFive)
        #expect(day.timer == .running(desk.now + 180 * 60))
    }

    @Test func wakesOnlyForWhatChanges() {
        let desk = DayDesk()
        let day = desk.watch()
        #expect(day.due == nil && !day.isArmed && !day.isObserving)
        day.isWatched = true
        #expect(day.due == nil && !day.isArmed)
        day.isWatched = false
        day.perform(.start(25))
        // Out of sight, once a minute. Closed or open where the time shows, once a second.
        #expect(day.isArmed && day.due == desk.now + 60)
        desk.now += 30.5
        #expect(day.due == desk.now + 29.5)
        day.isWatched = true
        #expect(day.due == desk.now + 0.5)
        day.isWatched = false
        day.isCounted = true
        #expect(day.due == desk.now + 0.5)
        desk.now += 0.5
        #expect(day.closed?.text == "24:29")
        day.isCounted = false
        #expect(day.due == desk.now + 29)
        day.perform(.pause)
        #expect(day.due == nil && !day.isArmed)
        day.perform(.cancel)
        #expect(!day.isObserving)
        // Events on, the closed notch says nothing of them: nothing to wake for while the tab is shut.
        desk.calendar.list = [desk.event("a", in: 60)]
        desk.calendar.access = .granted
        day.showEvents(true)
        #expect(day.due == nil && !day.isArmed && day.isObserving)
        day.isWatched = true
        #expect(day.due.map { $0 > desk.now && $0 <= desk.now + 60 } == true)
        day.isWatched = false
        day.showEvents(false)
        #expect(!day.isArmed && !day.isObserving)
    }

    @Test func soundsOnceAtTheEndAndOnlyWhereItMay() {
        for (sounds, canSound, late, expected) in [(true, true, 0.0, 1), (false, true, 0, 0), (true, false, 0, 0), (true, true, 3600, 0)] {
            let desk = DayDesk()
            desk.defaults.set(sounds, forKey: DayWatch.soundKey)
            desk.canSound = canSound
            let day = desk.watch()
            day.perform(.start(5))
            desk.now += 300 + late
            day.tick()
            day.tick()
            #expect(day.isOver && day.closed == .timeUp && desk.chime.played == expected, "\(sounds) \(canSound) \(late)")
        }
    }

    @Test func sleepIsCountedAndWakeSaysSo() {
        let desk = DayDesk()
        let day = desk.watch()
        day.perform(.start(15))
        desk.now += 8 * 3600
        desk.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(day.isOver && desk.chime.played == 0)
    }

    @Test func survivesARestart() {
        let desk = DayDesk()
        desk.watch().perform(.start(25))
        desk.now += 600
        #expect(desk.watch().closed?.spoken.hasPrefix("15 minutes left") == true)
        desk.watch().perform(.pause)
        desk.now += 86_400
        #expect(desk.watch().closed?.spoken.hasPrefix("15 minutes left") == true)
        desk.watch().perform(.resume)
        desk.now += 901
        // It ended while skymac was not running: over, without a sound.
        let day = desk.watch()
        day.tick()
        #expect(day.isOver && day.closed == .timeUp && desk.chime.played == 0)
    }

    @Test func timeIsUpStaysTenMinutesOnceSeenOrUntilClicked() {
        let desk = DayDesk()
        let day = desk.watch()
        day.perform(.start(5))
        desk.now += 300
        day.tick()
        desk.now += 3600
        day.tick()
        #expect(day.isOver && day.due == nil, "Behind a card or a full screen it waits.")
        day.seen()
        #expect(day.due == desk.now + 600)
        desk.now += 599
        day.tick()
        #expect(day.isOver)
        desk.now += 1
        day.tick()
        #expect(!day.isOver && !day.isArmed && !day.isObserving)
        day.perform(.start(1))
        desk.now += 60
        day.tick()
        day.dismiss()
        #expect(day.timer == .none && desk.watch().timer == .none)
    }

    /// One that ends behind a locked screen is not counted as seen, and waits for them.
    @Test func timeIsUpIsNotSeenBehindALockedScreen() {
        let desk = DayDesk()
        let day = desk.watch()
        day.perform(.start(25))
        (desk.isAway, desk.canSound) = (true, false)
        desk.now += 25 * 60
        day.tick()
        day.seen()
        #expect(day.due == nil && desk.chime.played == 0)
        desk.now += 40 * 60
        day.tick()
        #expect(day.closed == .timeUp)
        desk.isAway = false
        day.seen()
        #expect(day.due == desk.now + 600)
    }

    @Test func resetAllEndsIt() {
        let desk = DayDesk()
        let day = desk.allowed([desk.event("a", in: 5)])
        day.perform(.start(5))
        desk.defaults.removePersistentDomain(forName: desk.suite)
        day.wasReset()
        #expect(day.timer == .none && day.look(isHidden: false) == DayLook() && !day.isArmed && !day.isObserving)
    }
}

@MainActor
@Suite struct DayOrderTests {
    @Test func workACardAndStopComeFirst() {
        var island = Island.notched()
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 0)
        island.take(.timeUp(true), at: 1)
        #expect(island.shape == .pill && !island.showsTimeUp && island.canStop)
        #expect(island.take(.clicked, at: 2) == [], "A click on work does not take it away.")
        island.take(.clicked, at: 3)
        island.take(.asking(true), at: 4)
        #expect(island.shape == .none && !island.showsTimeUp)
        island.take(.asking(false), at: 5)
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 6)
        #expect(island.shape == .peek && !island.showsTimeUp)
        island.take(.tick, at: 20)
        #expect(island.shape == .rest && island.showsTimeUp && island.wake == nil)
        island.take(.covered(true), at: 21)
        #expect(island.shape == .none && !island.showsTimeUp)
        island.take(.covered(false), at: 22)
        #expect(island.take(.clicked, at: 23) == [.dismissTimeUp] && !island.isTimeUp && island.shape == .open)
    }

    @Test func isSaidWhereThereWouldBeALip() {
        var small = Island.notched(Island.Notch(isSmall: true))
        small.take(.timeUp(true), at: 0)
        #expect(small.shape == .rest && small.isAtTop)
        var crowded = Island.notched()
        crowded.take(.crowded(true), at: 0)
        crowded.take(.timeUp(true), at: 0)
        #expect(crowded.shape == .rest && !crowded.isAtTop, "Below the menus.")
        // With the switch off, work still comes first, also below crowded menus.
        var off = Island.notched()
        off.take(.on(false), at: 0)
        off.take(.crowded(true), at: 0)
        off.take(.began(id: "one", text: "go", place: "Claude"), at: 0)
        off.take(.timeUp(true), at: 0)
        #expect(off.shape == .lip && off.isAtTop && !off.showsTimeUp && !off.shown.showsTimeUp && off.closed(.timeUp) == nil)
        #expect(off.take(.clicked, at: 1) == [])
        off.take(.clicked, at: 2)
        off.take(.ended(id: "one", .done(isSilent: false), speech: nil), at: 3)
        off.take(.tick, at: 20)
        #expect(off.shape == .rest && !off.isAtTop && off.shown.showsTimeUp && off.closed(.timeUp) == .timeUp)
        var none = Island()
        #expect(none.take(.timeUp(true), at: 0) == [] && none.shape == .none)
    }

    /// Where a lip below the menus took files, "Time is up" there does too.
    @Test func filesCanBePutOnTimeIsUpBelowTheMenus() {
        var island = Island.notched()
        island.take(.crowded(true), at: 0)
        island.take(.timeUp(true), at: 0)
        #expect(!island.isAtTop && island.takesFiles)
        island.take(.dragging(true), at: 1)
        #expect(island.showsShelf && island.isAtTop && island.isTimeUp)
    }

    /// The button shows no title, so only what is drawn decides whether it takes a press.
    @Test func showEventsIsNeverADeadButton() {
        var island = Island.notched()
        island.take(.on(false), at: 0)
        island.take(.clicked, at: 0)
        island.take(.tab(.day), at: 1)
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 2)
        island.take(.tab(.day), at: 3)
        #expect(island.showsDay && !island.showsEvents && island.take(.day(.join("a")), at: 4) == [])
        #expect(island.take(.day(.showEvents), at: 4) == [.day(.showEvents)])
    }

    @Test func noSoundIntoTheMicrophoneOrOverSpeech() {
        var island = Island.notched()
        #expect(island.allowsSound)
        island.take(.microphone(true), at: 0)
        #expect(!island.allowsSound)
        island.take(.microphone(false), at: 0)
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 0)
        #expect(island.allowsSound)
        island.take(.tool(id: "one", .say), at: 0)
        #expect(!island.allowsSound)
        island.take(.ended(id: "one", .done(isSilent: false), speech: UUID()), at: 1)
        #expect(!island.allowsSound)
    }
}

/// Words of events are written by others and are private: they stay in memory.
@MainActor
@Suite struct DayPrivacyTests {
    @Test func noWordOfAnEventReachesTheSettingsOrTheState() throws {
        let desk = DayDesk()
        let day = desk.allowed([desk.event("id", in: 5, title: "Sentinel title", texts: ["Sentinel notes https://zoom.us/j/sentinel"])])
        desk.defaults.set(true, forKey: DayWatch.closedKey)
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.day), at: 1)
        day.isWatched = true
        day.perform(.start(5))
        day.perform(.join("id"))
        day.tick()
        for effect in island.take(.day(.join("id")), at: 3) { if case .day(let action) = effect { day.perform(action) } }
        let kept = try #require(desk.defaults.persistentDomain(forName: desk.suite))
        #expect(Set(kept.keys) == [DayWatch.endsKey, DayWatch.eventsKey, DayWatch.closedKey])
        #expect(!String(describing: kept).localizedCaseInsensitiveContains("sentinel") && !String(describing: island).contains("Sentinel"))
    }

    /// Nothing that holds an event can write or log, and only the app, the notch and the Notch page know of them.
    @Test func theSourceHasNoWayOut() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/SkymacApp").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let text = try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) })
        for name in ["DayWatch.swift", "DaySystem.swift", "DayView.swift", "MeetingLink.swift"] {
            let code = try #require(text[name])
            for word in ["NSLog", "print(", "Logger", "os_log", ".write(", "FileManager", "Journal", "NSPasteboard", "save(", "remove(_"] { #expect(!code.contains(word), "\(name): \(word)") }
        }
        func naming(_ word: String) -> Set<String> { Set(text.filter { $0.value.contains(word) }.keys) }
        #expect(naming("requestFullAccessToEvents") == ["DaySystem.swift"] && naming("EKEventStore") == ["DaySystem.swift"])
        // Made in one place, so that nothing else can ask macOS or sound.
        #expect(naming("EventKitSource(") == ["App.swift"] && naming("SystemChime(") == ["App.swift"])
        #expect(naming("DayWatch(") == ["App.swift"] && naming("DayEvent").isSubset(of: ["DayWatch.swift", "DaySystem.swift"]))
    }
}

@MainActor
@Suite struct DayPanelTests {
    static let events = [
        DayLook.Row(id: "1", time: "14:30", title: "Planning the week with everyone who has a long name", note: "in 12 min", host: "us02web.zoom.us"),
        DayLook.Row(id: "2", time: "16:00", title: "Dentist"), DayLook.Row(id: "3", time: "09:00", title: "Stand-up", note: "tomorrow", host: "meet.google.com"),
    ]
    static let looks: [(String, DayLook)] = [
        ("idle-off", DayLook()), ("running", DayLook(timer: .running("12:04", spoken: ""), events: .list(events))),
        ("paused", DayLook(timer: .paused("179:59", spoken: ""), events: .list([]))), ("over", DayLook(timer: .over, events: .denied)),
        ("events", DayLook(events: .list(events))), ("no-events", DayLook(events: .list([]))), ("denied", DayLook(events: .denied)), ("hidden", DayLook(events: .hidden)),
    ]

    private func opened(_ events: [Island.Event]) -> Island {
        var island = Island.notched()
        for event in events { island.take(event, at: 0) }
        island.take(.clicked, at: 0)
        island.take(.tab(.day), at: 1)
        return island
    }

    /// It gives way between the states: other tests on the main actor wait for moments of their own.
    @Test func staysWithin300PointsInEveryState() async {
        let access = Island.Event.access(.init(apps: ["Shortcuts", "System Settings", "commands"], until: Island.start + 600, commands: 3, isRunningOne: false))
        let away = Island.Event.away("Calculator")
        let request = Island.Event.began(id: "one", text: String(repeating: "word ", count: 60), place: "Claude")
        let states: [[Island.Event]] = [
            [], [access], [request], [request, away, access], [request, .ended(id: "one", .failed(.noAnswer), speech: nil)],
            [request, .ended(id: "one", .done(isSilent: true), speech: nil), access], [.on(false), request], [request, .beside(id: "a", number: 2, app: "TextEdit")], [.timeUp(true), access],
        ]
        for safeTop in [0.0, 38.0] {
            for state in states {
                // The highest of each kind.
                for (name, look) in Self.looks where ["idle-off", "running", "events", "over"].contains(name) {
                    await Task.yield()
                    var view = IslandView(island: opened(state).shown, notch: NotchPanelTests.look(safeTop: safeTop, cutout: safeTop > 0 ? 180 : 0))
                    view.day = look
                    let size = IslandHost(rootView: view).fittingSize
                    #expect(size.width == 360 && size.height <= 300, "\(safeTop) \(name) \(state): \(size)")
                }
            }
        }
    }

    @Test func fourTabsFitInOneRow() {
        let names = ["Power", "Clipboard", "Files", "Day"]
        let wide = names.map { NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).size().width }
        // Four equal parts of the width inside the edges, less the gaps and the room beside each word.
        #expect(wide.max()! <= (IslandView.openWidth - 24 - 3 * 6) / 4 - 12)
    }

    /// Nothing of the closed notch lies under the camera: what is drawn there is its plain surface.
    @Test func theClosedNotchLeavesTheCameraFree() throws {
        for day in [ClosedDay(text: "180:00", spoken: "", isPaused: true), ClosedDay(text: "180:00", spoken: "", isRunning: true), .timeUp, ClosedDay(text: "12:30 PM", spoken: "")] {
            var look = NotchPanelTests.look(safeTop: 38, cutout: 180, power: PowerFacts.made(100, ac: true, charging: true))
            look.day = day
            let host = IslandHost(rootView: IslandView(island: Island.notched(), notch: look))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = bitmap.pixelsWide / Int(host.bounds.width), middle = bitmap.pixelsHigh / 2
            let plain = bitmap.colorAt(x: 64 * scale, y: middle)
            let marked = (64 * scale..<(64 + 180) * scale).filter { x in (0..<bitmap.pixelsHigh - 8 * scale).contains { bitmap.colorAt(x: x, y: $0) != plain } }
            #expect(host.bounds.width == 308 && marked.isEmpty, "\(day.text): \(marked.first ?? 0) to \(marked.last ?? 0)")
        }
    }

    @Test func theClosedNotchKeepsItsSize() {
        var island = Island.notched()
        for day in [ClosedDay(text: "180:00", spoken: "", isPaused: true), ClosedDay(text: "180:00", spoken: "", isRunning: true), .timeUp, ClosedDay(text: "12:30 PM", spoken: "")] {
            var look = NotchPanelTests.look(power: PowerFacts.made(100, ac: true, charging: true))
            look.day = day
            #expect(IslandHost(rootView: IslandView(island: island, notch: look)).fittingSize == CGSize(width: 192, height: 30))
        }
        island.take(.timeUp(true), at: 0)
        #expect(island.shape == .rest)
    }
}

/// Only with SKYMAC_WINDOW_PICTURES. No window is shown, and everything is made up.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil))
struct DayPictureTests {
    @Test func drawsTheDay() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var open = Island.notched()
        open.take(.clicked, at: 0)
        open.take(.tab(.day), at: 1)
        func draw(_ name: String, _ view: IslandView, contrast: Bool = false) throws {
            let host = IslandHost(rootView: view)
            var size = host.fittingSize
            size.height = (size.height / 4).rounded(.up) * 4
            // It draws at the screen's scale only inside a window. This one is never shown.
            let window = IslandWindow()
            window.appearance = NSAppearance(named: contrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
            window.contentView = host
            window.setFrame(NSRect(origin: .zero, size: size), display: true)
            RunLoop.main.run(until: .now + 0.1)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "day-\(name).png"))
        }
        for (name, look) in DayPanelTests.looks {
            var view = IslandView(island: open, notch: NotchPanelTests.look())
            view.day = look
            try draw(name, view)
            if name == "events" { try draw(name + "-contrast", view, contrast: true) }
        }
        let closed: [(String, ClosedDay)] = [
            ("closed-timer", ClosedDay(text: "12:04", spoken: "", isRunning: true)), ("closed-paused", ClosedDay(text: "12:04", spoken: "", isPaused: true)),
            ("closed-over", .timeUp), ("closed-event", ClosedDay(text: "14:30", spoken: "")),
        ]
        for (name, day) in closed {
            var look = NotchPanelTests.look()
            look.day = day
            try draw(name, IslandView(island: Island.notched(), notch: look))
        }
        let found = NextEvents(access: .granted, calendars: [DayCalendar(id: "work", title: "Work"), DayCalendar(id: "home", title: "Home")])
        let pages: [(String, DayRows)] = [
            ("off", DayRows()), ("on", DayRows(showsEvents: .constant(true), found: found, isOn: { $0 != "home" })),
            ("denied", DayRows(showsEvents: .constant(true), found: NextEvents(access: .denied))),
        ]
        for (name, day) in pages {
            for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let rows = NotchRows(shows: .constant(true), opensOnClick: .constant(false), isSmall: .constant(false), showsBattery: .constant(true), day: day)
                let host = NSHostingView(rootView: rows.frame(width: 640, height: 900).background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "day-settings-\(name)-\(mode).png"))
            }
        }
    }
}
