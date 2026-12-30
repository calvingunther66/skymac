import AppKit
import SkymacLook
import SwiftUI
import Testing

@testable import SkymacApp

/// A pasteboard of its own that counts what is read. The real one is never touched.
@MainActor
private final class Board: ClipBoard {
    var changeCount = 0
    var access = NSPasteboard.AccessBehavior.alwaysAllow
    var items: [String: String] = [:]
    var reads: [String] = []
    var typeReads = 0
    /// Something else copies while it is read.
    var onRead: () -> Void = {}

    func copy(_ text: String, _ more: [String: String] = [:]) {
        items = more.merging([ClipFilter.plain: text]) { first, _ in first }
        changeCount += 1
    }

    func types() -> Set<String> {
        typeReads += 1
        return Set(items.keys)
    }

    func string(_ type: String) -> String? {
        reads.append(type)
        let text = items[type]
        onRead()
        return text
    }

    func put(_ text: String) -> Int {
        copy(text, [ClipFilter.ours: ""])
        return changeCount
    }
}

/// Settings of its own, and pretend centers for lock and sleep.
@MainActor
private final class Bench {
    let suite: String
    let board = Board()
    let defaults: UserDefaults
    let workspace = NotificationCenter(), everywhere = NotificationCenter()
    final class Facts { var identity = "27.4 one", isSecure = false, front = "com.example.editor" }
    let facts = Facts()
    let watcher: ClipWatcher

    init(_ name: String = #function, kept: Bool = true) {
        suite = "skymac.tests.clipboard.\(name)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        watcher = ClipWatcher(
            board: board, defaults: defaults, identity: { [facts] in facts.identity }, isSecureInput: { [facts] in facts.isSecure }, front: { [facts] in facts.front },
            workspace: workspace, everywhere: everywhere)
        watcher.start()
        if kept {
            watcher.keep(true)
            board.reads = []
        }
    }

    isolated deinit { defaults.removePersistentDomain(forName: suite) }

    func take(_ text: String, _ more: [String: String] = [:]) {
        board.copy(text, more)
        watcher.tick()
    }

    var texts: [String] { watcher.rows.map(\.text) }
}

@Suite struct ClipFilterTests {
    private func reason(_ types: [String], source: String? = nil, secure: Bool = false) -> ClipFilter.Reason? {
        ClipFilter.reason(types: Set(types), source: source, isSecureInput: secure)
    }

    @Test func dropsWhatIsMarkedBeforeItIsRead() {
        #expect(reason([ClipFilter.plain, "public.html"]) == nil)
        for mark in ClipFilter.marks { #expect(reason([ClipFilter.plain, mark]) == .marked, "\(mark)") }
        #expect(ClipFilter.marks.count == 10)
        #expect(reason([ClipFilter.plain, "public.file-url"]) == .file)
        #expect(reason(["public.png"]) == .notText)
    }

    @Test func dropsWhatComesFromAKeeperOfSecrets() {
        for source in ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.bitwarden.desktop"] {
            #expect(reason([ClipFilter.plain], source: source) == .secretsApp, "\(source)")
        }
        #expect(reason([ClipFilter.plain], source: "com.apple.TextEdit") == nil)
        #expect(reason([ClipFilter.plain], secure: true) == .secureInput)
    }

    @Test(arguments: [
        ("123456", ClipFilter.Reason.code), ("123 456", .code), ("Your code is 48213. Do not share it.", .code),
        ("-----BEGIN OPENSSH PRIVATE KEY-----\nabc", .key), ("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl", .key),
        ("sk-proj-abcdefgh", .key), ("export TOKEN=ghp_abcdefgh", .key), ("gho_abcdefgh", .key), ("github_pat_abc", .key), ("xoxb-1-2", .key), ("AKIAIOSFODNN7EXAMPLE", .key), ("AIzaSyAbc", .key),
        ("4111 1111 1111 1111", .card), ("card: 4111-1111-1111-1111 exp 12/30", .card),
        ("4111 1111 1111 1111 12/27", .card), ("4111111111111111 123", .card), ("378282246310005 12/27", .card),
        ("apple banana cherry delta echo forest grape harbor island jungle kettle lemon", .phrase),
        ("https://ann:hunter2@example.com/x", .address), ("see https://example.com/a?access_token=abc", .address), ("https://example.com/r?sig=1", .address),
        ("https://example.com/cb#access_token=abc", .address), ("Tr0ub4dor&3xylophone", .token), ("aB3dE5gH7jK9mN1p", .token),
        ("  \n ", .empty),
    ])
    func dropsLikelySecrets(_ text: String, _ reason: ClipFilter.Reason) {
        #expect(ClipFilter.reason(text: text) == reason, "\(text)")
    }

    @Test func dropsWhatIsTooLong() {
        #expect(ClipFilter.reason(text: String(repeating: "a ", count: 10_001)) == .tooLong)
    }

    @Test(arguments: [
        "hello there", "https://example.com/Some/Long-Path_2026?page=2", "Ann.Smith+List2026@example.com", "/Users/someone/Projects/App-2/main.swift",
        "~/Library/Logs/App-2026.log", "mailto:Ann.Smith2026@example.com", "www.Example.com/Page-2026", "The meeting is on 12 March at 10.",
        "4111 1111 1111 1112", "one two three", "internationalization",
    ])
    func keepsOrdinaryText(_ text: String) {
        #expect(ClipFilter.reason(text: text) == nil, "\(text)")
    }
}

@Suite struct IgnoredAppsTests {
    @Test func appsAreAddedByTheirBundleIdAndRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let apps = try ["mail", "chat"].map { name in
            let app = folder.appending(path: "\(name).app")
            try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.\(name)"], format: .xml, options: 0)
                .write(to: app.appending(path: "Contents/Info.plist"))
            return app
        }
        let both = IgnoredApps.adding(apps + [folder.appending(path: "none.app")], to: "")
        #expect(IgnoredApps.ids(both) == ["com.example.mail", "com.example.chat"])
        #expect(IgnoredApps.adding(apps, to: both) == both, "None twice.")
        #expect(IgnoredApps.removing("com.example.mail", from: both) == "com.example.chat" && IgnoredApps.ids("") == [])
        #expect(IgnoredApps.name("com.example.not-installed") == "com.example.not-installed")
    }
}

@Suite struct ClipHistoryTests {
    @Test func holdsTwentyTheNewestFirstAndNoneTwice() {
        var history = ClipHistory()
        for number in 1...25 { history.add("text \(number)", at: .now) }
        #expect(history.clips.count == 20 && history.clips.first?.text == "text 25" && history.clips.last?.text == "text 6")
        history.add("text 10", at: .now)
        #expect(history.clips.count == 20 && history.clips.first?.text == "text 10" && history.clips.count { $0.text == "text 10" } == 1)
        history.clear()
        #expect(history.clips.isEmpty)
    }

    @Test func holdsAMegabyteAndForgetsTheOld() {
        var history = ClipHistory()
        for number in 0..<20 { history.add(String(repeating: "é", count: 40_000) + "\(number)", at: .now) }
        #expect(history.clips.count == 12)
        var aged = ClipHistory()
        let start = Date.now
        aged.add("old", at: start)
        aged.add("new", at: start + 100)
        aged.prune(at: start + 600, keeping: 600)
        #expect(aged.clips.map(\.text) == ["new"])
    }
}

@MainActor
@Suite struct ClipWatcherTests {
    @Test func readsNothingUntilItIsSwitchedOn() {
        let bench = Bench(kept: false)
        bench.take("hello")
        #expect(bench.watcher.state == .off && !bench.watcher.isPolling && bench.board.reads.isEmpty && bench.board.typeReads == 0)
        bench.watcher.keep(true)
        #expect(bench.board.reads == [ClipFilter.plain] && bench.watcher.state == .on && bench.watcher.isPolling)
        #expect(bench.texts == [], "What was there before is not taken.")
        bench.take("after")
        #expect(bench.texts == ["after"])
        bench.watcher.keep(false)
        #expect(bench.texts == [] && !bench.watcher.isPolling)
    }

    @Test func readsNothingWhenMacOSWouldAskOrSaysNo() {
        for access in [NSPasteboard.AccessBehavior.ask, .alwaysDeny] {
            let bench = Bench("blocked\(access.rawValue)", kept: false)
            bench.board.access = access
            bench.watcher.keep(true)
            bench.board.reads = []
            bench.take("hello")
            #expect(bench.watcher.state == .blocked && !bench.watcher.isPolling && bench.board.reads.isEmpty && bench.board.typeReads == 0)
            // They allow it in System Settings.
            bench.board.access = .alwaysAllow
            bench.watcher.lookAgain()
            bench.take("now")
            #expect(bench.watcher.state == .on && bench.texts == ["now"])
        }
    }

    @Test func withoutALastingYesItStopsAfterAnUpdate() {
        let bench = Bench(kept: false)
        bench.board.access = .default
        bench.board.copy("before")
        bench.watcher.keep(true)
        bench.take("one")
        #expect(bench.watcher.state == .on && bench.texts == ["one"])
        bench.facts.identity = "27.5 one"
        bench.board.reads = []
        bench.board.typeReads = 0
        bench.take("two")
        #expect(bench.watcher.state == .stale && !bench.watcher.isPolling && bench.board.reads.isEmpty && bench.board.typeReads == 0)
        bench.watcher.keep(true)
        bench.take("three")
        #expect(bench.watcher.state == .on && bench.texts == ["three", "one"])
    }

    @Test func aReadThatFoundNoTextProvesNothingWithoutALastingYes() {
        let bench = Bench(kept: false)
        bench.board.access = .default
        bench.watcher.keep(true)
        bench.board.reads = []
        bench.take("hello")
        #expect(bench.watcher.state == .stale && !bench.watcher.isPolling && bench.board.reads.isEmpty && bench.board.typeReads == 0)
        // They press it again with text there.
        bench.watcher.keep(true)
        bench.take("next")
        #expect(bench.watcher.state == .on && bench.texts == ["next"])
        // With a lasting yes an empty clipboard is enough.
        let allowed = Bench("emptyAllowed", kept: false)
        allowed.watcher.keep(true)
        allowed.take("hello")
        #expect(allowed.texts == ["hello"])
    }

    @Test func readsOnlyWhatIsNewAndUnmarked() {
        let bench = Bench()
        bench.take("one")
        let count = bench.board.typeReads
        bench.watcher.tick()
        #expect(bench.board.typeReads == count, "Unchanged, it is not looked at.")
        bench.board.reads = []
        bench.take("hidden", ["org.nspasteboard.ConcealedType": ""])
        #expect(bench.board.reads.isEmpty, "A marked copy is not read.")
        bench.take("from a keeper", [ClipFilter.source: "com.apple.Passwords"])
        bench.facts.front = "com.apple.Passwords"
        bench.take("in front of a keeper")
        bench.facts.front = "com.example.editor"
        bench.facts.isSecure = true
        #expect(bench.watcher.state == .paused)
        bench.board.reads = []
        bench.take("typed secret")
        #expect(bench.board.reads.isEmpty)
        bench.facts.isSecure = false
        bench.watcher.tick()
        #expect(bench.texts == ["one"], "Nothing of those, also later.")
    }

    @Test func aCopyThatChangesWhileItIsReadWaits() {
        let bench = Bench()
        bench.board.onRead = { [board = bench.board] in
            board.onRead = {}
            board.copy("second")
        }
        bench.take("first")
        #expect(bench.texts == [])
        bench.watcher.tick()
        #expect(bench.texts == ["second"])
    }

    @Test func itsOwnCopyBackIsNotTakenAgain() {
        let bench = Bench()
        bench.take("one")
        bench.take("two")
        bench.board.reads = []
        bench.watcher.put("one")
        bench.watcher.tick()
        #expect(bench.board.reads.isEmpty && bench.texts == ["two", "one"])
        #expect(bench.board.items[ClipFilter.plain] == "one")
    }

    @Test func lockSleepAndAnotherUserClearAndStopIt() {
        let bench = Bench()
        var away = 0
        bench.watcher.onAway = { away += 1 }
        let pairs: [(NotificationCenter, Notification.Name, Notification.Name)] = [
            (bench.workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (bench.workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (bench.workspace, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification),
            (bench.everywhere, Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked")),
        ]
        for (center, leave, back) in pairs {
            bench.take("kept")
            center.post(name: leave, object: nil)
            #expect(bench.texts == [] && !bench.watcher.isPolling, "\(leave.rawValue)")
            bench.board.copy("while away")
            center.post(name: back, object: nil)
            bench.watcher.tick()
            #expect(bench.watcher.isPolling && bench.texts == [], "\(back.rawValue)")
        }
        #expect(away == 4)
        // The screen wakes while it is still locked.
        bench.everywhere.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        bench.workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(!bench.watcher.isPolling)
    }

    @Test func theNotchGoingAndResetForget() {
        let bench = Bench()
        bench.take("one")
        bench.watcher.stop()
        #expect(bench.texts == [] && !bench.watcher.isPolling)
        bench.watcher.start()
        bench.take("two")
        bench.defaults.removeObject(forKey: ClipWatcher.keepsKey)
        bench.watcher.wasReset()
        #expect(bench.texts == [] && !bench.watcher.isPolling && bench.watcher.state == .off)
    }

    /// On a pasteboard with a name of its own.
    @Test func putsBackWithItsMarksAndReadsThemBack() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let system = SystemClipBoard(board)
        let count = system.put("hello")
        #expect(count == system.changeCount && system.string(ClipFilter.plain) == "hello")
        #expect(system.types().isSuperset(of: [ClipFilter.plain, ClipFilter.source, ClipFilter.ours]))
        #expect(ClipFilter.reason(types: system.types(), source: nil, isSecureInput: false) == .marked)
    }

    @Test func aTerminalsSecureInputIsNoPasswordField() {
        #expect(!ClipWatcher.isPasswordField(holder: "com.apple.Terminal", front: "com.apple.Terminal"))
        #expect(ClipWatcher.isPasswordField(holder: "com.apple.Terminal", front: "com.apple.Safari"))
        #expect(ClipWatcher.isPasswordField(holder: "com.apple.Safari", front: "com.apple.Safari"))
        #expect(ClipWatcher.isPasswordField(holder: nil, front: "com.apple.Terminal") && ClipWatcher.isPasswordField(holder: nil, front: nil))
    }

    @Test func oneCopyIsRemovedAndTheClipboardStays() {
        let bench = Bench()
        bench.take("one")
        bench.take("two")
        let count = bench.board.changeCount
        bench.watcher.remove("one")
        #expect(bench.texts == ["two"] && bench.board.changeCount == count && bench.board.items[ClipFilter.plain] == "two")
        bench.watcher.tick()
        #expect(bench.texts == ["two"], "It does not come back.")
    }

    @Test func theNextCopyIsSkippedUnread() {
        let bench = Bench()
        var changes = 0
        bench.watcher.onChange = { changes += 1 }
        bench.board.copy("just before the press")
        bench.watcher.skip(true)
        #expect(bench.watcher.isSkipping && bench.texts == ["just before the press"], "What was copied before is not what gets skipped.")
        bench.board.reads = []
        bench.board.typeReads = 0
        changes = 0
        bench.take("short pw")
        #expect(bench.board.reads.isEmpty && bench.board.typeReads == 0 && !bench.watcher.isSkipping && changes == 1)
        bench.watcher.tick()
        bench.take("after")
        #expect(bench.texts == ["after", "just before the press"])
    }

    @Test func puttingARowBackDoesNotUseUpTheSkip() {
        let bench = Bench()
        bench.take("one")
        bench.watcher.skip(true)
        bench.watcher.put("one")
        bench.watcher.tick()
        #expect(bench.watcher.isSkipping)
        bench.take("secret")
        #expect(!bench.watcher.isSkipping && bench.texts == ["one"])
    }

    @Test func theSkipIsOverByItselfAndWithWhatEmptiesTheHistory() {
        let bench = Bench()
        let start = Date.now
        bench.watcher.skip(true, at: start)
        bench.watcher.tick(at: start + 119)
        #expect(bench.watcher.isSkipping)
        var changes = 0
        bench.watcher.onChange = { changes += 1 }
        bench.watcher.tick(at: start + 120)
        #expect(!bench.watcher.isSkipping && changes == 1)
        bench.take("kept")
        #expect(bench.texts == ["kept"])
        // Copied within the two minutes, seen by the first poll after them.
        bench.watcher.skip(true, at: start)
        bench.board.copy("late in the skip")
        bench.watcher.tick(at: start + 120.2)
        #expect(!bench.watcher.isSkipping && bench.texts == ["kept"])
        let ends: [(String, () -> Void)] = [
            ("cancel", { bench.watcher.skip(false) }),
            ("lock", { bench.everywhere.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil) }),
            ("sleep", { bench.workspace.post(name: NSWorkspace.willSleepNotification, object: nil) }),
            ("switch off", { bench.watcher.keep(false) }),
            ("clear", { bench.watcher.clear() }),
            ("the notch goes", { bench.watcher.stop() }),
            ("reset", { bench.watcher.wasReset() }),
        ]
        for (name, end) in ends {
            bench.watcher.start()
            bench.everywhere.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
            bench.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
            bench.watcher.keep(true)
            bench.watcher.skip(true)
            #expect(bench.watcher.isSkipping, "\(name)")
            end()
            #expect(!bench.watcher.isSkipping, "\(name)")
        }
        bench.watcher.keep(false)
        bench.watcher.skip(true)
        #expect(!bench.watcher.isSkipping, "Off, there is nothing to skip.")
    }

    @Test func copiesFromIgnoredAppsAreNotKept() {
        let bench = Bench()
        bench.defaults.set("com.example.Mail\ncom.example.chat", forKey: IgnoredApps.key)
        bench.facts.front = "com.example.mail"
        bench.board.reads = []
        bench.take("from the app in front")
        #expect(bench.board.reads.isEmpty)
        bench.facts.front = "com.example.editor"
        bench.take("marked as from there", [ClipFilter.source: "com.example.chat"])
        #expect(bench.board.reads == [ClipFilter.source], "The text is not read.")
        // The copy's own mark goes before the app in front.
        bench.facts.front = "com.example.chat"
        bench.take("marked as from elsewhere", [ClipFilter.source: "com.example.editor"])
        #expect(bench.texts == ["marked as from elsewhere"])
        bench.defaults.removeObject(forKey: IgnoredApps.key)
        bench.take("back")
        #expect(bench.texts == ["back", "marked as from elsewhere"], "A reset empties the list.")
    }

    @Test func theSignatureSaysWhichMacOSAndWhichBuild() {
        #expect(ClipWatcher.signature().hasPrefix(ProcessInfo.processInfo.operatingSystemVersionString))
    }
}

/// The notch's side of it. No window is shown: the island is below a full-screen app, so to speak, or only asked.
@MainActor
@Suite struct ClipNotchTests {
    @Test func theButtonsTakeAMomentAndOnlyWorkOnTheList() {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        #expect(island.take(.keepClips, at: 5) == [], "Not on the Power tab.")
        island.take(.tab(.clipboard), at: 5)
        #expect(island.take(.keepClips, at: 5.5) == [] && island.take(.pickClip(1), at: 5.5) == [])
        #expect(island.take(.keepClips, at: 5.7) == [.keepClips])
        #expect(island.take(.pickClip(1), at: 5.7) == [.pickClip(1)])
        #expect(island.take(.clearClips, at: 5.7) == [.clearClips])
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 6)
        island.take(.tab(.clipboard), at: 7)
        #expect(island.take(.pickClip(1), at: 9) == [])
    }

    @Test func theListComingBackAfterARequestTakesAMoment() {
        var island = Island.notched()
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 0)
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 1)
        island.take(.clicked, at: 1)
        island.take(.tab(.clipboard), at: 1.5)
        #expect(!island.showsClipboardList)
        // The peek is over by the clock, and the press itself is what finds that out.
        let limit = 1 + Island.peekDone + 1
        #expect(island.take(.clearClips, at: limit) == [])
        #expect(island.showsClipboardList)
        #expect(island.take(.clearClips, at: limit + 0.1) == [] && island.take(.keepClips, at: limit + 0.1) == [])
        #expect(island.take(.clearClips, at: limit + 0.7) == [.clearClips])
    }

    @Test func removingAndSkippingStartTheGuardAgain() {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        #expect(island.take(.removeClip(1), at: 5) == [] && island.take(.skipClip(true), at: 5) == [], "Not on the Power tab.")
        island.take(.tab(.clipboard), at: 5)
        #expect(island.take(.removeClip(1), at: 5.5) == [] && island.take(.skipClip(true), at: 5.5) == [])
        #expect(island.take(.removeClip(1), at: 5.7) == [.removeClip(1)])
        // A second click where the first one was does nothing.
        #expect(island.take(.removeClip(2), at: 6) == [] && island.take(.pickClip(2), at: 6) == [] && island.take(.clearClips, at: 6) == [])
        #expect(island.take(.removeClip(2), at: 6.4) == [.removeClip(2)])
        #expect(island.take(.skipClip(true), at: 7.1) == [.skipClip(true)])
        #expect(island.take(.skipClip(false), at: 7.3) == [], "A double click does not cancel.")
        #expect(island.take(.skipClip(false), at: 7.8) == [.skipClip(false)])
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 9)
        island.take(.tab(.clipboard), at: 10)
        #expect(island.take(.removeClip(1), at: 12) == [] && island.take(.skipClip(true), at: 12) == [])
    }

    @Test func saysHowLongAHiddenTextIsAndFindsTheRowUnderThePointer() {
        #expect(ClipLook.hidden("abcdefghijklmnopqrstuvwx") == "Hidden text, 24 characters" && ClipLook.hidden("é") == "Hidden text, 1 character")
        #expect(ClipLook.row(at: nil, scrolled: 0, count: 8) == nil && ClipLook.row(at: 0, scrolled: 0, count: 8) == 0)
        #expect(ClipLook.row(at: 30, scrolled: 0, count: 8) == 1 && ClipLook.row(at: 30, scrolled: 48, count: 8) == 3)
        #expect(ClipLook.row(at: 143, scrolled: 48, count: 8) == 7 && ClipLook.row(at: 144, scrolled: 48, count: 8) == nil && ClipLook.row(at: -1, scrolled: 0, count: 8) == nil)
    }

    /// No window is shown.
    @Test func onlyAHiddenListWatchesThePointerWithOneAreaThatTakesNoClick() {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.clipboard), at: 1)
        let rows = (0..<8).map { Clip(id: $0, text: "made up \($0)", copied: .now) }
        for hides in [false, true] {
            let host = IslandHost(rootView: IslandView(island: island, notch: NotchPanelTests.look(), clips: ClipLook(state: .on, rows: rows, now: .now, hidesText: hides)))
            let window = IslandWindow()
            window.contentView = host
            window.setFrame(NSRect(origin: .zero, size: host.fittingSize), display: true)
            host.layoutSubtreeIfNeeded()
            let areas = Self.areas(in: host)
            #expect(areas.count == (hides ? 1 : 0))
            for area in areas {
                #expect(area.trackingAreas.count == 1 && area.hitTest(NSPoint(x: area.frame.midX, y: area.frame.midY)) == nil)
                #expect(area.frame.height == 144, "Six rows show.")
                #expect(area.frame.width == 360 - 2 * 12 - ClipboardTab.removeWidth, "Not over the ✕ column.")
            }
        }
    }

    /// No window is shown. The pictures say which text is there.
    @Test func aListThatComesBackShowsNoTextUnderAPointerThatIsGone() throws {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.clipboard), at: 1)
        let rows = (0..<3).map { Clip(id: $0, text: "made up \($0)", copied: .now) }
        func view(isHidden: Bool) -> IslandView {
            IslandView(island: island, notch: NotchPanelTests.look(), clips: ClipLook(state: .on, rows: isHidden ? [] : rows, now: .now, isHidden: isHidden, hidesText: true))
        }
        let host = IslandHost(rootView: view(isHidden: false))
        let window = IslandWindow()
        window.contentView = host
        window.setFrame(NSRect(origin: .zero, size: host.fittingSize), display: true)
        func picture() throws -> Data {
            RunLoop.main.run(until: .now + 0.2)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let hidden = try picture()
        try #require(Self.areas(in: host).first).moved(36)
        #expect(try picture() != hidden, "The second row shows.")
        host.rootView = view(isHidden: true)
        _ = try picture()
        host.rootView = view(isHidden: false)
        #expect(try picture() == hidden)
    }

    static func areas(in view: NSView) -> [PointerArea.Area] { view.subviews.flatMap { ($0 as? PointerArea.Area).map { [$0] } ?? areas(in: $0) } }

    @Test func saysAgesAndOneLineOfACopy() {
        #expect(ClipLook.age(20) == "now" && ClipLook.age(200) == "3 min" && ClipLook.age(7300) == "2 h")
        #expect(ClipLook.spokenAge(200) == "copied 3 minutes ago" && ClipLook.spokenAge(3700) == "copied 1 hour ago")
        #expect(ClipLook.kept(10) == "10 minutes" && ClipLook.kept(60) == "1 hour" && ClipLook.kept(480) == "8 hours")
        #expect(ClipLook.line("\n  two\t words \nmore") == "two words")
        #expect(ClipLook.line(String(repeating: "x", count: 500)).count == 200)
    }

    @Test func theFullListStillFits() {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.clipboard), at: 1)
        let rows = (0..<20).map { Clip(id: $0, text: String(repeating: "A long line of text. ", count: 9), copied: .now) }
        for state in [ClipState.off, .on, .paused, .blocked, .stale] {
            for isSkipping in [false, true] {
                let view = IslandView(island: island, notch: NotchPanelTests.look(), clips: ClipLook(state: state, rows: rows, now: .now, minutes: 10, isSkipping: isSkipping))
                let size = IslandHost(rootView: view).fittingSize
                #expect(size.width == 360 && size.height <= 300, "\(state): \(size)")
            }
        }
    }

    /// Extra access above the tabs, or a real notch. Both at once do not fit beside five rows.
    @Test func fiveRowsStillFitWhenSomethingElseTakesRoom() {
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.clipboard), at: 1)
        var access = island
        access.take(.access(.init(apps: ["Shortcuts"], until: Island.start + 600)), at: 1)
        let rows = (0..<20).map { Clip(id: $0, text: "made up \($0)", copied: .now) }
        for (island, safeTop) in [(access, CGFloat(0)), (island, 38)] {
            for state in [ClipState.on, .paused] {
                let clips = ClipLook(state: state, rows: rows, now: .now, isCopied: true, isSkipping: true, hidesText: true)
                let host = IslandHost(rootView: IslandView(island: island, notch: NotchPanelTests.look(safeTop: safeTop, cutout: safeTop > 0 ? 180 : 0), clips: clips))
                let size = host.fittingSize
                #expect(size.width == 360 && size.height <= 300, "\(safeTop) \(state): \(size)")
                let window = IslandWindow()
                window.contentView = host
                window.setFrame(NSRect(origin: .zero, size: size), display: true)
                host.layoutSubtreeIfNeeded()
                #expect(Self.areas(in: host).first?.frame.height == 5 * ClipboardTab.rowHeight)
            }
        }
    }
}
