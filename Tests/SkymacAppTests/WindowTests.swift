import AppKit
import SkymacLook
import SwiftUI
import Testing

@testable import SkymacApp
@testable import SkymacModel
@testable import SkymacControl
@testable import SkymacMemory

private let environment = ProcessInfo.processInfo.environment
/// Noon, so that a few hours either way stay on the same day.
private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!

private func entry(
    _ hoursAgo: Double = 0, by: Journal.Entry.Maker = .claude, origin: Journal.Entry.Origin = .spoken, ending: Journal.Entry.Ending = .done,
    apps: [String] = [], steps: [String: Int] = [:], refusals: [Journal.Entry.Refusal] = [], approvals: [Journal.Entry.Approval] = [],
    skills: [String] = [], sealed: Bool = true
) -> Journal.Entry {
    let started = noon.addingTimeInterval(-hoursAgo * 3600)
    return Journal.Entry(
        id: UUID(), started: started, ended: started.addingTimeInterval(12), origin: origin, by: by, rule: by == .rule ? "open" : nil,
        model: by == .claude ? "claude-haiku-5-5" : nil, ending: ending,
        sealed: sealed ? .init(key: .locked, secret: Data(), box: Data()) : nil, steps: steps, apps: apps, refusals: refusals, approvals: approvals,
        skills: skills, tokens: nil)
}

private func approval(_ answer: Journal.Entry.Approval.Answer) -> Journal.Entry.Approval {
    .init(app: "Mail", kind: "send", answer: answer, seconds: 4)
}

@MainActor
@Suite struct WindowPageTests {
    @Test func theIdsStay() {
        #expect(
            WindowPage.allCases.map(\.id) == [
                "now", "activity", "skills", "history", "health", "voice", "notch", "claude", "models", "safety", "permissions", "recording", "privacy", "storage",
                "power", "tags", "ai", "general", "advanced",
            ])
        #expect(WindowPage.main + WindowPage.settings == WindowPage.allCases)
    }

    @Test func settingsAreFoundByTheirWords() {
        #expect(WindowPage.settings(matching: "") == WindowPage.settings)
        #expect(WindowPage.settings(matching: "battery") == [.notch, .power])
        #expect(WindowPage.settings(matching: "Touch ID") == [.activity])
        #expect(WindowPage.settings(matching: "let claude look") == [.claude])
        #expect(WindowPage.settings(matching: "show what skymac is doing") == [.voice])
        // Words that the recorder's own search knew.
        for words in ["dark mode", "export", "import", "notification", "frame rate", "quick comment", "startup", "sensitive phrase"] {
            #expect(!WindowPage.settings(matching: words).isEmpty, "\(words)")
        }
        #expect(WindowPage.settings(matching: "zebra").isEmpty)
    }

    @Test func eachTabOfTheRecorderHasAPage() {
        for page in WindowPage.allCases { if let tab = page.recorderTab { #expect(WindowPage(tab) == page) } }
    }

    @Test func leavingActivityEndsTheVisit() {
        let model = WindowModel()
        var left = 0
        model.leftActivity = { left += 1 }
        model.go(.activity)
        model.openRows = [UUID()]
        model.go(.activity)
        #expect(left == 0 && model.openRows.count == 1)
        model.go(.now)
        #expect(left == 1 && model.openRows.isEmpty)
    }
}

@MainActor
@Suite struct ActivityWordsTests {
    @Test func aRowSaysOnlyGeneralThings() {
        #expect(ActivityWords.title(entry(apps: ["Mail", "Safari", "Mail"])) == "Asked aloud, worked in Mail and Safari")
        #expect(ActivityWords.title(entry(origin: .typed)) == "Typed, no steps on the screen")
        #expect(ActivityWords.title(entry(origin: .shortcut, steps: ["scroll": 2])) == "From a shortcut, took 2 steps")
        #expect(ActivityWords.list(["A", "B", "C", "D"]) == "A, B and 2 more")
    }

    @Test func endingsClaimNoSuccess() {
        #expect(ActivityWords.ending(entry()) == "Answered")
        #expect(ActivityWords.ending(entry(by: .rule)) == "Done")
        #expect(ActivityWords.ending(entry(ending: .replaced)) == "Replaced by a new request")
        #expect(ActivityWords.length(entry()) == "12 s")
    }

    @Test func factsInWords() {
        #expect(ActivityWords.steps(["press": 2, "type": 1]) == "2 presses, 1 time typing")
        #expect(ActivityWords.answer(approval(.timedOut)) == "No answer · Mail · asked because it may send or publish something · waited 4 s")
        #expect(
            ActivityWords.refusal(.init(app: nil, kind: "open", reason: "badAddress"))
                == "opening · refused because it was not something that can be opened")
    }

    @Test func singleStepsAndRemovalsInWords() {
        #expect(ActivityWords.step("press") == "Pressed" && ActivityWords.step("open") == "Opened")
        #expect(ActivityWords.removal(requests: 8, conversations: 0) == "This removes 8 requests for good.")
        #expect(ActivityWords.removal(requests: 1, conversations: 2) == "This removes 1 request and 2 stored conversations for good.")
    }

    @Test func filters() {
        let entries = [
            entry(approvals: [approval(.allowed)]), entry(refusals: [.init(app: "Mail", kind: "press", reason: "delete")]), entry(ending: .noAnswer),
            entry(ending: .stopped),
        ]
        #expect(entries.filter(ActivityFilter.all.has).count == 4)
        #expect(entries.filter(ActivityFilter.neededYou.has) == [entries[0]])
        #expect(entries.filter(ActivityFilter.refused.has) == [entries[1]])
        #expect(entries.filter(ActivityFilter.failed.has) == [entries[2]])
    }

    @Test func daysNewestFirstAndBarsForThirtyDays() {
        let entries = [entry(48), entry(1, by: .rule), entry(0), entry(24 * 29), entry(24 * 30)]
        let days = ActivityDay.days(entries)
        #expect(days.count == 4)
        #expect(days.first?.entries == [entries[2], entries[1]])
        let bars = ActivityBar.bars(entries, now: noon)
        #expect(bars.map(\.count).reduce(0, +) == 4)
        #expect(bars.suffix(2).map(\.maker) == [.claude, .rule])
    }

    @Test func todayIsCounted() {
        let entries = [
            entry(steps: ["press": 3], approvals: [approval(.allowed), approval(.declined), approval(.timedOut)]),
            entry(by: .rule, refusals: [.init(app: nil, kind: "open", reason: "badAddress")]), entry(30, steps: ["press": 9]),
        ]
        let today = DaySummary(entries, on: noon)
        #expect(today.requests == 2 && today.withoutClaude == 1 && today.steps == 3)
        #expect(today.yes == 1 && today.no == 1 && today.refused == 1)
    }

    @Test func skillsUsedAreCountedOncePerRequest() {
        let uses = SkillUse.uses([entry(30, skills: ["file-an-expense"]), entry(skills: ["file-an-expense", "file-an-expense"])])
        #expect(uses["file-an-expense"]?.times == 2 && uses["file-an-expense"]?.last == noon)
    }
}

@MainActor
@Suite struct NowTests {
    @Test func theWorstComesFirst() {
        #expect(Need.needs(Need.Facts()).isEmpty)
        var facts = Need.Facts(
            historyFailed: true, hasAccessibility: false, hasScreenRecording: false, hasMicrophone: false, hasInputMonitoring: false,
            recordsClicks: true, hasClaude: false, recordingInterrupted: true, recordingEnded: true, storageFull: true, textStopped: true, outsideWaits: true,
            crashed: true, recoveryFailed: true, restartNotAllowed: true, restartOff: true, remindsOfLogin: true)
        #expect(Need.needs(facts) == Need.allCases)
        facts.recordsClicks = false
        #expect(!Need.needs(facts).contains(.inputMonitoring))
    }

    @Test func everyNeedLeadsSomewhere() {
        // Those without a page do it where they are, and only reports and the reminder can just be put away.
        #expect(Need.allCases.filter { $0.page == nil } == [.recoveryFailed, .crashed, .restartNotAllowed, .restartOff, .openAtLogin])
        #expect(Need.allCases.filter(\.canBePutAway) == [.recoveryFailed, .crashed, .openAtLogin])
    }

    @Test func theHeaderNeverSaysTheWordsOrTheControl() {
        var island = Island()
        #expect(NowState(island) == NowState())
        _ = island.take(.began(id: "one", text: "Telltale words", place: "Claude"), at: noon)
        #expect(NowState(island).sentence == "Claude is thinking." && NowState(island).canStop)
        _ = island.take(.step(id: "one", .init(kind: .press, name: "Telltale control", app: "Mail"), isOver: false), at: noon)
        #expect(NowState(island).sentence == "Claude is working on the screen.")
        _ = island.take(.ended(id: "one", .stopped, speech: nil), at: noon)
        #expect(NowState(island) == NowState())
    }
}

/// SKYMAC_WINDOW_PICTURES names a folder for pictures of the pages with made-up data, in light and dark. No window
/// is shown, nothing is recorded from the screen, and materials come out plain.
@MainActor
@Suite(.serialized, .enabled(if: environment["SKYMAC_WINDOW_PICTURES"] != nil))
struct WindowPictureTests {
    @Test func drawsThePages() throws {
        let folder = URL(filePath: try #require(environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var first = entry(
            0.1, apps: ["Mail", "Safari"], steps: ["press": 3, "type": 1, "open": 1], refusals: [.init(app: "Mail", kind: "press", reason: "delete")],
            approvals: [approval(.allowed), approval(.timedOut)], skills: ["file-an-expense"])
        first.session = UUID()
        var entries = [first, entry(2, by: .rule, origin: .typed, apps: ["Notes"], steps: ["open": 1]), entry(26, ending: .noAnswer)]
        for day in 2..<28 { entries.append(entry(Double(day) * 24, by: day % 3 == 0 ? .rule : .claude, origin: .shortcut)) }
        let made = Details(
            words: "Send Ana the tent’s price",
            steps: [.init(kind: "open", name: nil, app: "Safari"), .init(kind: "press", name: "New Message", app: "Mail")])
        let shown = DetailAccess(state: .open, details: { $0.id == first.id ? made : nil })
        let skill = Skill(
            id: "file-an-expense", summary: "When a receipt has to be filed.", steps: "1. Open the expense page.\n2. Press “New”.",
            file: URL(filePath: "/tmp/SKILL.md"), learned: noon)

        let earlier = [SessionFiles.Kept(id: UUID(), used: noon.addingTimeInterval(-40 * 86_400), bytes: 212_000, isEarlier: true)]
        let goingOn = DetailAccess(continuable: [first.session!])
        let sealing = DetailAccess(isTurning: true)

        var asking = Question(app: "TextEdit", what: "press “Delete”", why: "it deletes something")
        asking.isOutOfSight = true
        var shownThere = asking
        shownThere.picture = HiddenSeenTests.picture(width: 600, height: 400)
        var away = Island()
        _ = away.take(.began(id: "one", text: "Add up the receipts", place: "Claude"), at: noon)
        _ = away.take(.away("Calculator"), at: noon)
        var opened = away
        _ = opened.take(.clicked, at: noon)

        var open = Island()
        _ = open.take(.access(Island.Access(apps: ["Shortcuts", "Mail"], until: noon.addingTimeInterval(24 * 60))), at: noon)
        var openWide = open
        _ = openWide.take(.clicked, at: noon)
        var extra = entry(0.2, apps: ["Shortcuts"])
        extra.access = [
            .init(what: .asked, app: "Shortcuts", kind: "use"), .init(what: .allowed, app: "Shortcuts", kind: "use"),
            .init(what: .ended, app: "Shortcuts", kind: "use", ending: "button"),
        ]

        var ran = entry(0.2)
        ran.commands = [.init(code: 0, ending: "done", seconds: 1)]
        let older = UUID().uuidString, newer = UUID().uuidString
        ran.commandFolders = [older, newer]

        func tasks(_ count: Int) -> AnyView {
            var closed = Island()
            for number in 0..<count { _ = closed.take(.beside(id: "\(number)", number: number + 2, app: number % 2 == 0 ? "Calculator" : "TextEdit"), at: noon) }
            _ = closed.take(.step(id: "0", .init(kind: .press, name: "Equals", app: "Calculator"), isOver: false), at: noon)
            var alone = closed
            _ = alone.take(.clicked, at: noon)
            var during = closed
            _ = during.take(.began(id: "one", text: "Add up the receipts and write them down in a letter", place: "Claude"), at: noon)
            _ = during.take(.clicked, at: noon)
            return AnyView(VStack(spacing: 24) {
                IslandView(island: closed).frame(width: IslandView.said.width, height: IslandView.said.height)
                IslandView(island: alone).frame(width: IslandView.openWidth).fixedSize(horizontal: false, vertical: true)
                IslandView(island: during).frame(width: IslandView.openWidth).fixedSize(horizontal: false, vertical: true)
            })
        }
        var two = Island()
        _ = two.take(.beside(id: "a", number: 2, app: "Calculator"), at: noon)
        _ = two.take(.beside(id: "b", number: 3, app: "TextEdit"), at: noon)
        var opening = StepNote(kind: .open, name: nil, app: "Calculator")
        opening.isOutOfSight = true
        _ = two.take(.step(id: "a", opening, isOver: true), at: noon)
        var fromTask = shownThere
        fromTask.from = "Task 2, TextEdit"

        let pages: [(String, AnyView)] = [
            ("island-tasks-1", tasks(1)),
            ("island-tasks-2", tasks(2)),
            ("island-tasks-4", tasks(4)),
            ("now-tasks", AnyView(NowPage(state: NowState(two), history: HistoryLine(recording: .off, bytes: 0)))),
            ("card-task", AnyView(CardView(question: fromTask) { _ in })),
            ("island-access", AnyView(VStack(spacing: 24) {
                IslandView(island: open).frame(width: IslandView.said.width, height: IslandView.said.height)
                IslandView(island: openWide).frame(width: IslandView.openWidth, height: 110)
            })),
            ("now-access", AnyView(NowPage(state: NowState(open, now: noon), history: HistoryLine(recording: .off, bytes: 0)))),
            ("activity-access", AnyView(ActivityPage(entries: [extra], now: noon, open: .constant([extra.id])))),
            (
                "activity-files",
                AnyView(ActivityPage(
                    entries: [ran], now: noon, open: .constant([ran.id]), files: [
                        older: .kept(until: .now.addingTimeInterval(5 * 86_400), canOpen: true),
                        newer: .kept(until: .now.addingTimeInterval(7 * 86_400), canOpen: false),
                    ]))
            ),
            ("activity-files-gone", AnyView(ActivityPage(entries: [ran], now: noon, open: .constant([ran.id]), files: [older: .gone, newer: .gone]))),
            ("card-away", AnyView(CardView(question: shownThere) { _ in })),
            ("card-away-no-picture", AnyView(CardView(question: asking) { _ in })),
            ("island-away", AnyView(VStack(spacing: 24) {
                IslandView(island: away).frame(width: IslandView.said.width, height: IslandView.said.height)
                IslandView(island: opened).frame(width: IslandView.openWidth, height: 150)
            })),
            ("now-away", AnyView(NowPage(state: NowState(away), history: HistoryLine(recording: .off, bytes: 0)))),
            ("now-quiet", AnyView(NowPage(history: HistoryLine(recording: .off, bytes: 0)))),
            ("now-held", AnyView(NowPage(history: HistoryLine(recording: .off, bytes: 0), isHeld: true))),
            (
                "now-trouble",
                AnyView(NowPage(needs: Need.allCases, today: DaySummary(entries, on: noon), history: HistoryLine(recording: .interrupted)))
            ),
            (
                "now",
                AnyView(
                    NowPage(
                        state: NowState(cursor: .acting, sentence: "Claude is working on the screen.", canStop: true),
                        needs: [.accessibility, .textStopped], today: DaySummary(entries, on: noon), recent: Array(entries.prefix(5)),
                        history: HistoryLine(recording: .on(since: noon.addingTimeInterval(-7200)), bytes: 14_200_000_000)))
            ),
            ("activity-empty", AnyView(ActivityPage(entries: [], now: noon, open: .constant([])))),
            ("activity-full", AnyView(ActivityPage(entries: entries, now: noon, open: .constant([])))),
            ("activity-locked", AnyView(ActivityPage(entries: entries, now: noon, open: .constant([first.id])))),
            ("activity-shown", AnyView(ActivityPage(entries: entries, access: shown, now: noon, open: .constant([first.id])))),
            ("activity-continue", AnyView(ActivityPage(entries: [first], access: goingOn, now: noon, open: .constant([first.id]), stored: earlier))),
            (
                "activity-continue-on",
                AnyView(ActivityPage(
                    entries: [], access: DetailAccess(state: .open, showsFreely: true), now: noon, open: .constant([]), stored: earlier))
            ),
            ("activity-sealing", AnyView(ActivityPage(entries: entries, access: sealing, now: noon, open: .constant([first.id])))),
            ("settings-permissions", AnyView(PermissionRows(granted: [.microphone, .screenRecording]))),
            ("skills", AnyView(SkillsPage(skills: [skill], uses: SkillUse.uses(entries)))),
            ("settings-models", AnyView(ModelsPage(models: Self.models, tallies: ["mine": [.choose: Tally(same: 29, of: 34), .plan: Tally(same: 4, of: 11)]]))),
            ("settings-models-empty", AnyView(ModelsPage(models: []))),
            ("settings-models-no-apple", AnyView(ModelsPage(models: [], appleUse: .use, appleProblem: .intelligenceOff))),
        ]
        for (name, page) in pages {
            for width in [760.0, 1040] {
                for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let picture = try #require(Self.picture(of: page, width: width, NSAppearance(named: appearance)!))
                    try picture.write(to: folder.appending(path: "\(name)-\(Int(width))-\(look).png"))
                }
            }
        }
    }

    /// Made up: one that is in, one that wants in, and one that was just added.
    private static let models: [ModelHub.Info] = {
        func file(_ id: String) -> URL { URL(filePath: "/Users/me/Library/Application Support/io.github.calvingunther66.skymac/models/\(id).json") }
        return [
            ModelHub.Info(
                id: "mine", state: .connected, card: ModelCard(id: "mine", jobs: [.choose, .plan, .control], senses: [.elements]),
                settings: [.choose: .use, .plan: .compare], file: file("mine")),
            ModelHub.Info(
                id: "remote", state: .wantsIn, card: ModelCard(id: "remote", jobs: [.choose, .ground], senses: [.elements, .image], place: .hosted), settings: [:],
                file: file("remote")),
            ModelHub.Info(id: "new-one", state: .neverConnected, card: nil, settings: [:], file: file("new-one")),
        ]
    }()

    /// The whole window with its sidebar, at its usual size and its smallest. It is never put on the screen.
    @Test func drawsTheWindow() async throws {
        let folder = URL(filePath: try #require(environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let journal = Journal(file: nil, details: DetailLock(folder: nil))
        for hours in [0.1, 2, 26, 50] {
            journal.add(entry(hours, apps: ["Mail", "Safari"], steps: ["press": 3]), details: Details(words: "made up", steps: []))
        }
        // Nothing of the person's is read: no skills, no history, no program.
        let empty = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        let services = WindowServices(journal: journal, skills: SkillStore(empty))
        for page in [WindowPage.now, .activity] {
            for size in [NSSize(width: 1040, height: 720), NSSize(width: 760, height: 560)] {
                for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let model = WindowModel()
                    model.go(page)
                    let view = AnyView(MainView(model: model, services: services))
                    let picture = try #require(Self.picture(of: view, size: size, NSAppearance(named: appearance)!))
                    try picture.write(to: folder.appending(path: "window-\(page.id)-\(Int(size.width))-\(look).png"))
                }
            }
        }
    }

    // Tall, so that an open row is in it.
    private static func picture(of page: AnyView, width: Double, _ appearance: NSAppearance) -> Data? {
        picture(of: page, size: NSSize(width: width, height: 1100), appearance)
    }

    private static func picture(of page: AnyView, size: NSSize, _ appearance: NSAppearance) -> Data? {
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.2)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
