import Foundation
import SQLCipher
import Testing

@testable import SkymacMemory

/// A small database in the recorder's layout, with made-up content.
private final class PretendHistory {
    let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-memory-\(UUID().uuidString)")
    var path: String { folder.appending(path: "retrace.db").path }
    private var db: OpaquePointer?
    private var next: Int64 = 1
    let start = Date(timeIntervalSince1970: 1_790_000_000)

    init(withActions: Bool = true) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sqlite3_open(path, &db)
        run("""
            CREATE TABLE segment (id INTEGER PRIMARY KEY, bundleID TEXT, startDate INTEGER, endDate INTEGER, windowName TEXT, browserUrl TEXT, type INTEGER);
            CREATE TABLE frame (id INTEGER PRIMARY KEY, createdAt INTEGER, segmentId INTEGER, videoId INTEGER, videoFrameIndex INTEGER, processingStatus INTEGER,
              redactionReason TEXT, rewritePurpose TEXT, rewrittenAt INTEGER, encodedAt INTEGER);
            CREATE TABLE video (id INTEGER PRIMARY KEY, path TEXT, frameRate REAL, processingState INTEGER);
            CREATE TABLE doc_segment (docid INTEGER, segmentId INTEGER, frameId INTEGER);
            CREATE TABLE tag (id INTEGER PRIMARY KEY, name TEXT); INSERT INTO tag VALUES (1, 'hidden');
            CREATE TABLE segment_tag (segmentId INTEGER, tagId INTEGER);
            CREATE TABLE semantic_doc_frame (docid INTEGER PRIMARY KEY, frameId INTEGER, createdAt INTEGER);
            CREATE VIRTUAL TABLE searchRanking USING fts5(text, otherText, title, tokenize = 'unicode61');
            CREATE VIRTUAL TABLE semanticRanking USING fts5(description, tokenize = unicode61);
            """)
        if withActions {
            run("""
                CREATE TABLE input_event (id INTEGER PRIMARY KEY, tsMs INTEGER, kind TEXT, button TEXT, clickCount INTEGER, keyCombo TEXT, typedCount INTEGER,
                  scrollDx REAL, scrollDy REAL, bundleId TEXT, windowTitle TEXT, axRole TEXT, axSubrole TEXT, axTitle TEXT, axIdentifier TEXT,
                  privacyState TEXT DEFAULT 'ok', redacted INTEGER DEFAULT 0, preFrameId INTEGER, postFrameId INTEGER);
                """)
        }
        try Data(#"{"com.example.notes":"Notes","com.example.web":"Web","com.example.bank":"Bank"}"#.utf8).write(to: folder.appending(path: "app_names.json"))
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: folder)
    }

    func run(_ sql: String) {
        var message: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &message) != SQLITE_OK { Issue.record("\(String(cString: message!)): \(sql)") }
    }

    /// Returns the picture's id, which is also its segment's.
    @discardableResult
    func screen(_ bundle: String, _ window: String, _ text: String, url: String? = nil, at seconds: Double, hidden: Bool = false, redacted: Bool = false, about: String? = nil) -> Int64 {
        let id = next
        next += 1
        let ms = Int64((start.timeIntervalSince1970 + seconds) * 1000)
        run("INSERT INTO segment VALUES (\(id), '\(bundle)', \(ms), \(ms + 30_000), '\(window)', \(url.map { "'\($0)'" } ?? "NULL"), 0)")
        run("INSERT INTO frame VALUES (\(id), \(ms), \(id), NULL, NULL, 2, \(redacted ? "'x'" : "NULL"), NULL, NULL, \(ms))")
        run("INSERT INTO searchRanking(rowid, text, title) VALUES (\(id), '\(text)', '\(window)'); INSERT INTO doc_segment VALUES (\(id), \(id), \(id))")
        if hidden { run("INSERT INTO segment_tag VALUES (\(id), 1)") }
        if let about { run("INSERT INTO semanticRanking(rowid, description) VALUES (\(id), '\(about)'); INSERT INTO semantic_doc_frame VALUES (\(id), \(id), 0)") }
        return id
    }

    func act(_ kind: String, _ values: [String: String], at seconds: Double) {
        let ms = Int64((start.timeIntervalSince1970 + seconds) * 1000)
        let keys = values.keys.sorted()
        run("INSERT INTO input_event (tsMs, kind, \(keys.joined(separator: ", "))) VALUES (\(ms), '\(kind)', \(keys.map { values[$0]! }.joined(separator: ", ")))")
    }

    func history(_ rules: String = "[privacy]\nexclude_bundles = [\"com.example.bank\"]\nexclude_url_patterns = [\"secret.example\"]") throws -> History {
        let file = folder.appending(path: "rules.toml")
        try Data(rules.utf8).write(to: file)
        return History(path: path) { () throws(HistoryError) in try HistoryRules.load([file]) }
    }
}

@Suite struct HistoryTests {
    @Test func findsWordsAndPicturesOncePerWindow() async throws {
        let mac = try PretendHistory()
        mac.screen("com.example.notes", "Trip", "Pack the tent and the stove", at: 0)
        mac.screen("com.example.web", "Shop", "Buy now", url: "https://shop.example/tents?token=abc", at: 60, about: "A page with a photo of an orange tent")
        let found = try await mac.history().search("tent")
        #expect(Set(found.map(\.app)) == ["Notes", "Web"])
        #expect(found.first { $0.app == "Web" }?.address == "https://shop.example/tents")
        #expect(found.first { $0.app == "Notes" }?.snippet.contains("tent") == true)
    }

    @Test func keepsPrivateThingsOutWithoutUsingUpTheLimit() async throws {
        let mac = try PretendHistory()
        for index in 0..<30 { mac.screen("com.example.bank", "Account", "balance balance balance", at: Double(index)) }
        mac.screen("com.example.web", "x", "balance", url: "https://secret.example/a", at: 40)
        mac.screen("com.example.web", "x", "balance", at: 41, hidden: true)
        mac.screen("com.example.web", "x", "balance", at: 42, redacted: true)
        mac.screen("com.bitwarden.desktop", "Vault", "balance", at: 43)
        let open = mac.screen("com.example.notes", "Budget", "the balance of the design", at: 44)
        let history = try mac.history()
        #expect(try await history.search("balance", limit: 3).map(\.id) == [open])
        for id in 1..<open { await #expect(throws: HistoryError.notThere) { _ = try await history.detail(id) } }
        let stretches = try await history.stretches(from: mac.start, to: mac.start.addingTimeInterval(100))
        // A redacted picture says nothing about its window, whose name is still fine to show.
        #expect(stretches.map(\.app) == ["Web", "Notes"])
    }

    @Test func staysClosedWhenTheRulesCannotBeRead() async throws {
        let mac = try PretendHistory()
        mac.screen("com.example.notes", "a", "word", at: 0)
        let file = mac.folder.appending(path: "bad.toml")
        try Data([0xFF, 0xFE, 0xFF]).write(to: file)
        let history = History(path: mac.path) { () throws(HistoryError) in try HistoryRules.load([file]) }
        await #expect(throws: HistoryError.rules("bad.toml")) { _ = try await history.search("word") }
    }

    @Test func honoursTimeAndApp() async throws {
        let mac = try PretendHistory()
        for index in 0..<10 { mac.screen(index % 2 == 0 ? "com.example.notes" : "com.example.web", "w\(index)", "plan", at: Double(index) * 100) }
        let history = try mac.history()
        let some = try await history.search("plan", app: "notes", from: mac.start.addingTimeInterval(150), to: mac.start.addingTimeInterval(650))
        #expect(Set(some.compactMap(\.window)) == ["w2", "w4", "w6"])
        #expect(try await history.search("plan", app: "Nothing").isEmpty)
    }

    @Test func treatsOperatorsAsWords() {
        #expect(History.terms(#"NEAR(a* "two words") -b OR"#) == ["NEAR", "a", "two words", "b", "OR"])
        #expect(History.terms("\" ( ) *").isEmpty)
    }

    @Test func hidesWhatWasEncrypted() {
        #expect(History.readable("name rtx1.AbC+/9= end") == "name [hidden] end")
    }

    @Test func cannotWrite() async throws {
        let mac = try PretendHistory()
        #expect(throws: (any Error).self) {
            try Reader.visit(mac.path, seconds: 1) { try $0.each("DELETE FROM segment") { _ in true } }
        }
    }

    @Test func noticesThatClicksStopped() async throws {
        #expect(RecordingHealth(recentPictures: 200, recentActions: 0).actionsStopped)
        #expect(!RecordingHealth(recentPictures: 200, recentActions: 3).actionsStopped)
        #expect(!RecordingHealth(recentPictures: 2, recentActions: 0).actionsStopped)
        // A database from before clicks were recorded.
        let old = try PretendHistory(withActions: false)
        #expect(try await old.history().health().lastAction == nil)
        #expect(try await old.history().actions(from: .distantPast, to: .now).actions.isEmpty)
    }
}

@Suite struct DemonstrationTests {
    @Test func readsClicksInOrderAndLeavesOutWhatIsPrivate() async throws {
        let mac = try PretendHistory()
        let page = mac.screen("com.example.web", "Invoices", "New invoice", url: "https://books.example/invoices?id=7", at: 0)
        mac.act("click", ["bundleId": "'com.example.web'", "windowTitle": "'Invoices'", "axRole": "'AXButton'", "axTitle": "'New invoice'", "preFrameId": "\(page)"], at: 1)
        mac.act("typing", ["bundleId": "'com.example.web'", "windowTitle": "'Invoices'", "axRole": "'AXTextField'", "axTitle": "'Customer'", "typedCount": "4"], at: 2)
        mac.act("typing", ["bundleId": "'com.example.web'", "windowTitle": "'Invoices'", "axRole": "'AXTextField'", "axTitle": "'Customer'", "typedCount": "5"], at: 5)
        mac.act("typing", ["bundleId": "'com.example.web'", "axSubrole": "'AXSecureTextField'", "typedCount": "8"], at: 6)
        mac.act("click", ["bundleId": "'com.example.bank'", "axRole": "'AXButton'", "axTitle": "'Pay'"], at: 7)
        mac.act("click", ["bundleId": "'com.example.web'", "axTitle": "'Unsure'", "privacyState": "'ax_unavailable'"], at: 8)
        mac.act("shortcut", ["bundleId": "'com.example.web'", "windowTitle": "'Invoices'", "keyCombo": "'cmd+s'"], at: 9)
        mac.act("click", ["bundleId": "'io.github.calvingunther66.skymac'", "axTitle": "'Send'"], at: 10)
        let (actions, hidden) = try await mac.history().actions(from: mac.start, to: mac.start.addingTimeInterval(60))
        let shown = Demonstration(actions, hidden: hidden)
        #expect(shown.hidden == 3)
        #expect(shown.steps.map(\.what) == [
            "click button “New invoice”", "type 9 characters into textfield “Customer” (what was typed is not recorded)", "press cmd+s",
        ])
        #expect(shown.steps[0].place == "In Web, window “Invoices”, at https://books.example/invoices")
        #expect(!shown.lines.joined().contains("id=7"))
    }

    @Test func joinsScrollsAndDoubleClicks() {
        func action(_ kind: RecordedAction.Kind, _ time: Double, _ change: (inout RecordedAction) -> Void) -> RecordedAction {
            var action = RecordedAction(time: Date(timeIntervalSince1970: time), kind: kind, app: "Notes", bundleID: "n")
            change(&action)
            return action
        }
        let shown = Demonstration([
            action(.scroll, 0) { $0.down = -30 }, action(.scroll, 1) { $0.down = -10 },
            action(.click, 2) { $0.name = "Report"; $0.role = "AXCell" }, action(.click, 2.2) { $0.name = "Report"; $0.role = "AXCell"; $0.count = 2 },
            action(.click, 9) { $0.identifier = "_NS:12"; $0.role = "AXImage" },
        ])
        #expect(shown.steps.map(\.what) == ["scroll down", "double-click cell “Report”", "click a image without a name"])
    }
}

@Suite struct SkillStoreTests {
    private let store = SkillStore(FileManager.default.temporaryDirectory.appending(path: "skymac-skills-\(UUID().uuidString)"))

    @Test func savesAndReadsBack() throws {
        defer { try? FileManager.default.removeItem(at: store.folder) }
        #expect(store.all().isEmpty)
        let draft = try store.draft(name: "File an Expense!", summary: "Files a \"receipt\"\nin the books. Use when asked to expense something.", steps: "1. Open Books.\n---\n2. Press New.")
        #expect(store.all().isEmpty)
        try store.save(draft)
        let read = try store.read("file an expense")
        #expect(read.id == "file-an-expense")
        #expect(read.summary == "Files a 'receipt' in the books. Use when asked to expense something.")
        #expect(read.steps == draft.steps)
        #expect(read.learned != nil)
        #expect(store.all().map(\.id) == ["file-an-expense"])
    }

    @Test func staysInItsFolder() throws {
        #expect(SkillStore.id("../../etc/passwd") == "etc-passwd")
        #expect(throws: SkillError.name) { try store.draft(name: "…/..", summary: "a", steps: "b") }
        #expect(throws: SkillError.summary) { try store.draft(name: "a", summary: " ", steps: "b") }
        #expect(throws: SkillError.steps) { try store.draft(name: "a", summary: "a", steps: String(repeating: "x", count: 12_001)) }
        #expect(throws: SkillError.missing("nope")) { try store.read("nope") }
    }
}
