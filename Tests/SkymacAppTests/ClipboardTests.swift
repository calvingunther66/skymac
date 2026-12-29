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
            let view = IslandView(island: island, notch: NotchPanelTests.look(), clips: ClipLook(state: state, rows: rows, now: .now, minutes: 10))
            let size = IslandHost(rootView: view).fittingSize
            #expect(size.width == 360 && size.height <= 300, "\(state): \(size)")
        }
    }
}
