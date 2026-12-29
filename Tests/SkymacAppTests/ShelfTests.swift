import AppKit
import SwiftUI
import Testing

@testable import SkymacApp

/// A Trash of its own: a folder. The person's is never touched.
private final class Bin: ShelfTrash {
    let folder: URL
    var refuses = false
    private(set) var taken: [String] = []

    init(_ folder: URL) { self.folder = folder }

    func trash(_ url: URL) throws {
        if refuses { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: folder.appending(path: UUID().uuidString))
        taken.append(url.lastPathComponent)
    }
}

/// A promise that is kept when the test says so.
private final class Promise: ShelfPromise {
    private(set) var folder: URL?
    private var done: (@Sendable (URL, (any Error)?) -> Void)?

    func receive(into folder: URL, done: @escaping @Sendable (URL, (any Error)?) -> Void) { (self.folder, self.done) = (folder, done) }

    /// As the sender would: the name is its own choice.
    func arrive(_ name: String, contents: String? = "promised", error: (any Error)? = nil) {
        guard let folder, let done else { return }
        let url = URL(filePath: folder.path + "/" + name)
        if let contents, !FileManager.default.fileExists(atPath: url.path) { try? Data(contents.utf8).write(to: url) }
        done(url, error)
    }
}

/// A temporary folder for their files and one for skymac's.
@MainActor
private final class Bench {
    let root = FileManager.default.temporaryDirectory.appending(path: "skymac-shelf-\(UUID().uuidString.prefix(8))")
    let theirs: URL, support: URL
    let bin: Bin
    var resolves = 0, sent: [[URL]] = [], shown: [URL] = []
    lazy var shelf = make()

    init() {
        (theirs, support, bin) = (root.appending(path: "theirs"), root.appending(path: "support"), Bin(root.appending(path: "bin")))
        try! FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
    }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    /// As after a start.
    func make() -> FileShelf {
        FileShelf(
            folder: support, trash: bin,
            resolve: { [weak self] in
                self?.resolves += 1
                return FileShelf.resolved($0)
            }, canSend: { _ in true }, send: { [weak self] in self?.sent.append($0) }, reveal: { [weak self] in self?.shown.append($0) })
    }

    func file(_ name: String, _ contents: String = "made up") -> URL {
        let url = theirs.appending(path: name)
        try! Data(contents.utf8).write(to: url)
        return url
    }

    /// Every file of theirs with what is in it.
    var untouched: [String: String] {
        let names = (try? FileManager.default.subpathsOfDirectory(atPath: theirs.path)) ?? []
        return Dictionary(uniqueKeysWithValues: names.map { ($0, (try? String(contentsOf: theirs.appending(path: $0), encoding: .utf8)) ?? "folder") })
    }

    var saved: URL { support.appending(path: FileShelf.fileName) }
    var copies: URL { support.appending(path: FileShelf.folderName) }

    /// What arrives comes in on the main queue.
    func arrivals() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
}

@MainActor
@Suite struct FileShelfTests {
    @Test func theirFilesAreNeverMovedCopiedChangedOrDeleted() throws {
        let bench = Bench()
        let folder = bench.theirs.appending(path: "folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [bench.file("a.txt", "one"), bench.file("b.pdf", "two"), folder]
        let before = bench.untouched
        bench.shelf.add(files)
        #expect(bench.shelf.rows.map(\.name) == ["a.txt", "b.pdf", "folder"])
        #expect(bench.shelf.rows[0].size == 3 && bench.shelf.rows[2].isFolder && bench.shelf.rows[2].detail == "Folder")
        #expect(bench.shelf.rows.allSatisfy { !$0.isCopy && !$0.isMissing })
        bench.shelf.add([files[0]])
        #expect(bench.shelf.rows.count == 3, "None twice.")
        bench.shelf.look()
        bench.shelf.show(bench.shelf.rows[0].id)
        #expect(bench.shown.map(\.lastPathComponent) == ["a.txt"])
        #expect(bench.shelf.urls().count == 3)
        bench.shelf.remove(bench.shelf.rows[0].id)
        #expect(bench.shelf.rows.count == 2)
        #expect(bench.shelf.clear() && bench.shelf.isEmpty)
        bench.shelf.add(files)
        #expect(bench.shelf.empty())
        #expect(bench.untouched == before && bench.bin.taken == [])
        #expect(!FileManager.default.fileExists(atPath: bench.copies.path), "No copy was made.")
    }

    @Test func isKeptOverARestartInAFileThatOnlyTheyCanRead() throws {
        let bench = Bench()
        bench.shelf.add([bench.file("a.txt")])
        let mode = try #require(FileManager.default.attributesOfItem(atPath: bench.saved.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
        bench.shelf = bench.make()
        #expect(bench.shelf.rows.map(\.name) == ["a.txt"])
        bench.shelf.clear()
        #expect(!FileManager.default.fileExists(atPath: bench.saved.path))
    }

    @Test func nothingIsResolvedAfterAStartUntilTheyAsk() throws {
        let bench = Bench()
        let gone = bench.file("gone.txt")
        bench.shelf.add([gone, bench.file("stays.txt")])
        try FileManager.default.removeItem(at: gone)
        bench.shelf = bench.make()
        // What the notch does without a click on the tab: it draws the rows, asks about AirDrop, takes a drop.
        #expect(bench.shelf.rows.map(\.name) == ["gone.txt", "stays.txt"] && !bench.shelf.rows[0].isMissing && !bench.shelf.canAirDrop)
        bench.shelf.add([bench.file("new.txt"), bench.theirs.appending(path: "stays.txt")])
        #expect(bench.shelf.rows.count == 3 && !bench.shelf.canAirDrop && bench.resolves == 0)
        bench.shelf.look()
        #expect(bench.resolves == 3 && bench.shelf.rows.map(\.isMissing) == [true, false, false])
        #expect(bench.shelf.rows[0].detail == "Not found" && bench.shelf.canAirDrop)
        #expect(bench.shelf.urls().map(\.lastPathComponent) == ["stays.txt", "new.txt"])
        bench.shelf.remove(bench.shelf.rows[0].id)
        #expect(bench.shelf.rows.map(\.name) == ["stays.txt", "new.txt"])
    }

    @Test func aRenamedFileIsFollowed() throws {
        let bench = Bench()
        let file = bench.file("old.txt")
        bench.shelf.add([file])
        try FileManager.default.moveItem(at: file, to: bench.theirs.appending(path: "new.txt"))
        bench.shelf = bench.make()
        bench.shelf.look()
        #expect(bench.shelf.rows.map(\.name) == ["new.txt"] && !bench.shelf.rows[0].isMissing)
    }

    @Test func theTwentyFirstIsRefusedAndNothingFallsOff() {
        let bench = Bench()
        let files = (1...22).map { bench.file("\($0).txt") }
        bench.shelf.add(Array(files.prefix(20)))
        #expect(bench.shelf.rows.count == 20 && bench.shelf.note == nil)
        bench.shelf.add(Array(files.suffix(2)))
        #expect(bench.shelf.rows.map(\.name) == (1...20).map { "\($0).txt" })
        #expect(bench.shelf.note == "The shelf holds 20 files. 2 not added.")
        let promise = Promise()
        bench.shelf.receive([promise])
        #expect(promise.folder == nil, "Not even asked for.")
        bench.shelf.remove(bench.shelf.rows[0].id)
        #expect(bench.shelf.note == nil)
    }

    @Test func aPromisedFileIsACopyThatGoesToTheTrash() async throws {
        let bench = Bench()
        let first = Promise(), second = Promise()
        bench.shelf.receive([first, second])
        #expect(first.folder != second.folder && first.folder?.deletingLastPathComponent().lastPathComponent == "Shelf")
        first.arrive("photo.jpg")
        second.arrive("photo.jpg")
        await bench.arrivals()
        #expect(bench.shelf.rows.map(\.name) == ["photo.jpg", "photo.jpg"] && bench.shelf.rows.allSatisfy(\.isCopy), "Neither over the other.")
        #expect(bench.shelf.rows[0].detail.hasSuffix("Copy kept by skymac"))
        bench.shelf = bench.make()
        bench.shelf.look()
        #expect(bench.shelf.rows.count == 2 && !bench.shelf.rows.contains(where: \.isMissing) && bench.resolves == 0)
        bench.shelf.remove(bench.shelf.rows[0].id)
        #expect(bench.bin.taken == ["photo.jpg"] && bench.shelf.rows.count == 1)
        #expect(bench.shelf.clear() && bench.bin.taken == ["photo.jpg", "photo.jpg"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.bin.folder.path).count == 2, "Moved, not deleted.")
    }

    @Test func aCopyStaysWhenTheTrashRefuses() async {
        let bench = Bench()
        let promise = Promise()
        bench.shelf.receive([promise])
        promise.arrive("mail.eml")
        await bench.arrivals()
        bench.shelf.add([bench.file("a.txt")])
        let copy = bench.shelf.urls(bench.shelf.rows[0].id)
        bench.bin.refuses = true
        bench.shelf.remove(bench.shelf.rows[0].id)
        #expect(bench.shelf.rows.count == 2 && bench.shelf.note == FileShelf.refusal)
        #expect(!bench.shelf.clear() && bench.shelf.rows.map(\.name) == ["mail.eml"])
        #expect(!bench.shelf.empty() && bench.shelf.rows.count == 1 && bench.shelf.note == FileShelf.refusal)
        #expect(copy.count == 1 && FileManager.default.fileExists(atPath: copy[0].path))
        bench.bin.refuses = false
        #expect(bench.shelf.empty() && bench.shelf.isEmpty)
    }

    @Test(arguments: ["../escaped.txt", "../../theirs/mine.txt", "..", ".", "deeper/inside.txt", "../../../theirs/mine.txt"])
    func aPromisedNameCannotLeaveTheFolder(_ name: String) async throws {
        let bench = Bench()
        let mine = bench.file("mine.txt", "mine")
        let promise = Promise()
        bench.shelf.receive([promise])
        try FileManager.default.createDirectory(at: try #require(promise.folder).appending(path: "deeper"), withIntermediateDirectories: true)
        promise.arrive(name)
        await bench.arrivals()
        #expect(bench.shelf.isEmpty && bench.shelf.note != nil && bench.bin.taken == [], "\(name)")
        bench.shelf.empty()
        #expect(try String(contentsOf: mine, encoding: .utf8) == "mine")
    }

    @Test func aPromisedLinkToTheirFileIsNotTaken() async throws {
        let bench = Bench()
        let mine = bench.file("mine.txt")
        let promise = Promise()
        bench.shelf.receive([promise])
        try FileManager.default.createSymbolicLink(at: try #require(promise.folder).appending(path: "link"), withDestinationURL: mine)
        promise.arrive("link", contents: nil)
        await bench.arrivals()
        #expect(bench.shelf.isEmpty && FileManager.default.fileExists(atPath: mine.path))
    }

    @Test func aSavedFileThatNamesSomethingOutsideIsLeftAlone() throws {
        let bench = Bench()
        let mine = bench.file("mine.txt")
        try FileManager.default.createDirectory(at: bench.support, withIntermediateDirectories: true)
        let bad = ["../../theirs/mine.txt", "\(UUID().uuidString)/..", "x/y"].enumerated().map { ["id": $0.offset, "name": "bad", "isFolder": false, "path": mine.path, "copy": $0.element] as [String: Any] }
        try JSONSerialization.data(withJSONObject: bad).write(to: bench.saved)
        #expect(bench.shelf.isEmpty)
        bench.shelf.empty()
        #expect(bench.bin.taken == [] && FileManager.default.fileExists(atPath: mine.path))
    }

    @Test func emptyingAlsoTakesWhatIsOnNoRowAndWhatArrivesLate() async throws {
        let bench = Bench()
        let early = Promise(), late = Promise()
        bench.shelf.receive([early, late])
        early.arrive("early.txt")
        await bench.arrivals()
        let stray = bench.copies.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try Data("left".utf8).write(to: stray.appending(path: "left.txt"))
        #expect(bench.shelf.empty())
        #expect(bench.bin.taken.contains("early.txt") && bench.bin.taken.contains(stray.lastPathComponent))
        // A sender that makes the folder again.
        try FileManager.default.createDirectory(at: try #require(late.folder), withIntermediateDirectories: true)
        late.arrive("late.txt")
        await bench.arrivals()
        #expect(bench.shelf.isEmpty && bench.bin.taken.contains("late.txt") && bench.shelf.note == nil)
    }

    /// Delete All Data quits right after: nothing may be left for an arrival to clean up.
    @Test func emptyingLeavesNothingOfAPromiseThatHasNotArrived() throws {
        let bench = Bench()
        let written = Promise(), unwritten = Promise()
        bench.shelf.receive([written, unwritten])
        #expect(bench.shelf.receiving == 2)
        try Data("half".utf8).write(to: try #require(written.folder).appending(path: "video.mov"))
        #expect(bench.shelf.empty() && bench.shelf.receiving == 0)
        #expect(!FileManager.default.fileExists(atPath: bench.copies.path))
        #expect(bench.bin.taken == [written.folder?.lastPathComponent], "Moved, not deleted.")
    }

    @Test func whatAFailedPromiseHadWrittenGoesToTheTrash() async throws {
        let bench = Bench()
        let promise = Promise()
        bench.shelf.receive([promise])
        promise.arrive("half.mov", error: CocoaError(.userCancelled))
        await bench.arrivals()
        #expect(bench.shelf.isEmpty && bench.shelf.note != nil && bench.bin.taken == [promise.folder?.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: try #require(promise.folder).path))
    }

    /// As after a quit while one arrived. What is still on its way stays.
    @Test func clearAlsoTakesCopiesOnNoRow() throws {
        let bench = Bench()
        let promise = Promise()
        bench.shelf.receive([promise])
        let stray = bench.copies.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try Data("left".utf8).write(to: stray.appending(path: "left.txt"))
        bench.bin.refuses = true
        #expect(!bench.shelf.clear() && bench.shelf.note == FileShelf.refusal)
        bench.bin.refuses = false
        #expect(bench.shelf.clear() && bench.bin.taken == [stray.lastPathComponent])
        #expect(FileManager.default.fileExists(atPath: try #require(promise.folder).path))
    }

    @Test func airDropSendsWhatIsOnTheShelf() {
        let bench = Bench()
        #expect(!bench.shelf.canAirDrop)
        bench.shelf.add([bench.file("a.txt"), bench.file("b.txt")])
        #expect(bench.shelf.canAirDrop && bench.sent.isEmpty)
        bench.shelf.airDrop()
        #expect(bench.sent.map { $0.map(\.lastPathComponent) } == [["a.txt", "b.txt"]])
    }
}

@MainActor
@Suite struct ShelfNotchTests {
    private func open(_ island: inout Island) {
        island.take(.clicked, at: 0)
        island.take(.tab(.files), at: 1)
    }

    @Test func aDragOpensTheClosedNotchAndTheLipOnFiles() {
        for crowded in [false, true] {
            var island = Island.notched()
            island.take(.crowded(crowded), at: 0)
            #expect(island.wake == nil, "Nothing runs while it is idle.")
            #expect(island.take(.dragging(true), at: 1) == [], "A drag is no click: nothing is looked up.")
            #expect(island.shape == .open && island.tab == .files && island.wake == nil)
            island.take(.left, at: 2)
            #expect(island.shape == .open && island.wake == nil, "It stays open while the drag goes on.")
            island.take(.dragging(false), at: 3)
            #expect(island.wake == Island.start + 3 + Island.closeDelay)
            island.take(.tick, at: 4)
            #expect(island.shape == (crowded ? .lip : .rest))
        }
    }

    @Test func aDragPassesByWhileItWorksOrAsksOrTheShelfIsOff() {
        let busy: [Island.Event] = [
            .began(id: "one", text: "go", place: "Claude"), .microphone(true), .beside(id: "a", number: 2, app: nil),
            .lesson(Teacher.Lesson(name: nil, start: Island.start)), .asking(true), .covered(true), .notch(Island.Notch(hasShelf: false)), .notch(nil),
        ]
        for event in busy {
            var island = Island.notched()
            island.take(event, at: 0)
            let (shape, tab) = (island.shape, island.tab)
            #expect(!island.takesFiles, "\(event)")
            island.take(.dragging(true), at: 1)
            #expect(island.shape == shape && island.tab == tab && !island.showsShelf, "\(event)")
        }
        // Begun while it was open for the drag: Stop is there, and the drop is refused.
        var island = Island.notched()
        island.take(.dragging(true), at: 0)
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 1)
        #expect(island.tab == .power && !island.takesFiles && island.canStop)
        // Over is over.
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 2)
        #expect(island.takesFiles)
        // Below long menus, with something to say, it is the pill, which has no tabs.
        var crowded = Island.notched()
        crowded.take(.crowded(true), at: 0)
        crowded.take(.access(.init(apps: ["Shortcuts"], until: Island.start + 600)), at: 1)
        #expect(!crowded.isAtTop && !crowded.takesFiles)
        crowded.take(.dragging(true), at: 2)
        #expect(crowded.shape == .pill && !crowded.showsShelf)
    }

    @Test func onlyAClickOnTheTabLooksAndTheButtonsTakeAMoment() {
        var island = Island.notched()
        #expect(island.take(.tab(.files), at: 0) == [], "Shut.")
        island.take(.clicked, at: 0)
        #expect(island.take(.showFile(1), at: 5) == [] && island.take(.airDrop, at: 5) == [], "Not on the Power tab.")
        #expect(island.take(.tab(.files), at: 5) == [.lookAtShelf])
        for event in [Island.Event.showFile(1), .removeFile(1), .clearShelf, .airDrop] { #expect(island.take(event, at: 5.5) == []) }
        #expect(island.take(.showFile(1), at: 5.7) == [.showFile(1)])
        #expect(island.take(.airDrop, at: 5.7) == [.airDrop])
        #expect(island.take(.clearShelf, at: 5.7) == [.clearShelf])
        #expect(island.take(.removeFile(1), at: 5.7) == [.removeFile(1)])
        #expect(island.take(.removeFile(2), at: 6) == [], "A second click does not hit the row that moved up.")
        // A promised file arrives: Clear and "AirDrop…" may have moved under the pointer.
        island.take(.shelfGrew, at: 6.5)
        #expect(island.take(.clearShelf, at: 6.6) == [] && island.take(.airDrop, at: 6.6) == [])
        #expect(island.take(.clearShelf, at: 7) == [] && island.take(.clearShelf, at: 7.2) == [.clearShelf])
        island.take(.notch(Island.Notch(hasShelf: false)), at: 8)
        #expect(island.tab == .power)
    }

    @Test func theHistoryPaintsOverTheRowsWhereverTheyShow() {
        var island = Island.notched()
        #expect(!island.hasWords)
        open(&island)
        #expect(island.showsShelf && island.hasWords, "The panel tells the history the whole window while this is so.")
        var told: [CGRect?] = []
        let mask = HistoryMask { _, rect in told.append(rect) }
        let frame = CGRect(x: 638, y: 724, width: 360, height: 300)
        mask.words(in: island.hasWords ? frame : nil, window: 7)
        #expect(told == [HistoryMask.global(frame, top: NSScreen.seen.first?.frame.maxY ?? 0)])
        island.take(.dismissed, at: 2)
        #expect(!island.hasWords && !island.showsShelf)
    }

    private let rows = (0..<20).map { ShelfRow(id: $0, name: "A made up file with a rather long name \($0).pdf", size: 12_000, isCopy: $0 == 1, isMissing: $0 == 2) }

    @Test func fitsInThreeHundredPoints() {
        var plain = Island.notched()
        open(&plain)
        var access = plain
        access.take(.access(.init(apps: ["Shortcuts"], until: Island.start + 600)), at: 1)
        let looks = [
            ShelfLook(), ShelfLook(rows: Array(rows.prefix(3)), canAirDrop: true), ShelfLook(rows: rows, canAirDrop: true),
            ShelfLook(rows: rows, note: "The shelf holds 20 files. 1 not added.", canAirDrop: true), ShelfLook(isHidden: true),
        ]
        // A request that has just ended, with much to say.
        let endings = [Island.Ending.done(isSilent: false), .failed(.said(String(repeating: "It could not be done. ", count: 9)))].map { ending in
            var island = access
            island.take(.dismissed, at: 2)
            island.take(.began(id: "one", text: String(repeating: "Sort the made up receipts. ", count: 12), place: "Claude"), at: 2)
            island.take(.ended(id: "one", ending, speech: nil), at: 2)
            open(&island)
            #expect(island.showsShelf && island.subject != nil)
            return island
        }
        var states: [(Island, CGFloat)] = [(plain, 0), (access, 0), (plain, 38), (access, 38)]
        for island in endings { states += [(island, 0), (island, 38)] }
        // And one that ended with no extra access.
        var failed = plain
        failed.take(.dismissed, at: 2)
        failed.take(.began(id: "one", text: String(repeating: "Sort the made up receipts. ", count: 12), place: "Claude"), at: 2)
        failed.take(.ended(id: "one", .failed(.noAnswer), speech: nil), at: 2)
        open(&failed)
        states += [(failed, 0), (failed, 38)]
        for (island, safeTop) in states {
            for look in looks + [ShelfLook(rows: rows, canAirDrop: true, receiving: 1)] {
                var view = IslandView(island: island, notch: NotchPanelTests.look(safeTop: safeTop, cutout: safeTop > 0 ? 180 : 0))
                view.shelf = look
                let size = IslandHost(rootView: view).fittingSize
                #expect(size.width == 360 && size.height <= 300, "\(safeTop) \(look.rows.count): \(size)")
            }
        }
    }

    @Test func theSettingIsOnToBeginWith() throws {
        let suite = "skymac.tests.shelf"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(NotchSettings.notch(defaults)?.hasShelf == true)
        defaults.set(false, forKey: NotchSettings.shelf)
        #expect(NotchSettings.notch(defaults)?.hasShelf == false)
        #expect(SettingsSearch.hits(matching: "airdrop").map(\.id) == ["notch.shelf"])
    }

    @Test func aDragOutOffersCopyOnly() {
        #expect(ShelfDragView.offered(.outsideApplication) == .copy && ShelfDragView.offered(.withinApplication) == [])
        #expect(ShelfDrop.operation([.copy, .move, .link]) == .copy && ShelfDrop.operation(.every) == .copy)
        #expect(ShelfDrop.operation(.link) == .link && ShelfDrop.operation(.move) == [] && ShelfDrop.operation([]) == [])
    }

    @Test func theNotchTakesDraggedFilesAndPromises() throws {
        let host = IslandHost(rootView: IslandView(island: .notched(), notch: NotchPanelTests.look()))
        var open = Island.notched()
        open.take(.clicked, at: 0)
        host.rootView = IslandView(island: open, notch: NotchPanelTests.look())
        _ = host.fittingSize
        #expect(Set(ShelfDrop.types).isSubset(of: host.registeredDraggedTypes), "\(host.registeredDraggedTypes)")
        // A pasteboard of its own.
        let board = NSPasteboard(name: .init("skymac.tests.shelf.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let bench = Bench()
        let files = [bench.file("a.txt"), bench.file("b.txt")]
        board.clearContents()
        board.writeObjects(files as [NSURL])
        #expect(ShelfDrop.read(board).files.map(\.lastPathComponent) == ["a.txt", "b.txt"] && ShelfDrop.read(board).promises.isEmpty)
        // A web address is not a file.
        board.clearContents()
        board.writeObjects([URL(string: "https://example.com/x")! as NSURL])
        #expect(ShelfDrop.read(board).files.isEmpty)
    }

    @Test func thePanelTakesADropOnlyWhileItMay() {
        let bench = Bench()
        let board = NSPasteboard(name: .init("skymac.tests.shelf.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([bench.file("a.txt") as NSURL])
        // With no notch there is no window, and nothing is taken.
        let panel = IslandPanel(voice: { nil }, turnedHere: {}, stop: { _ in }, finish: {}, shelf: bench.shelf)
        #expect(!panel.dragEntered() && !panel.drop(board) && bench.shelf.isEmpty && panel.window == nil)
        #expect(panel.shelfLook() == ShelfLook(isHidden: true), "No names unless they show.")
    }

    /// Nothing but the notch and the Notch page can reach the shelf: no tool, command, shortcut, link, log or journal.
    @Test func nothingElseReachesTheShelf() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardizedFileURL
        let names = try FileManager.default.subpathsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }
        let users = try names.filter { try String(contentsOf: sources.appending(path: $0), encoding: .utf8).contains("FileShelf") }
        #expect(Set(users) == ["SkymacApp/App.swift", "SkymacApp/FileShelf.swift", "SkymacApp/IslandPanel.swift"], "\(users)")
        for name in ["SkymacApp/FileShelf.swift", "SkymacApp/ShelfDrag.swift", "SkymacApp/ShelfView.swift"] {
            let text = try String(contentsOf: sources.appending(path: name), encoding: .utf8)
            for word in ["NSLog", "print(", "Logger", "Journal", "UserDefaults", "removeItem"] { #expect(!text.contains(word), "\(name): \(word)") }
        }
    }
}

/// Only with SKYMAC_WINDOW_PICTURES. No window is shown, and the files are made up.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil))
struct ShelfPictureTests {
    @Test func drawsTheShelf() throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var island = Island.notched()
        island.take(.clicked, at: 0)
        island.take(.tab(.files), at: 1)
        let three = [
            ShelfRow(id: 1, name: "Tent quote.pdf", size: 182_000), ShelfRow(id: 2, name: "North door.jpg", size: 2_400_000),
            ShelfRow(id: 3, name: "Packing list.txt", size: 812),
        ]
        let twenty = (0..<20).map { ShelfRow(id: $0, name: "Receipt \($0 + 1) from the hardware shop on Market Street.pdf", size: 41_000 + $0 * 900) }
        let shelves: [(String, ShelfLook)] = [
            ("empty", ShelfLook()), ("3", ShelfLook(rows: three, canAirDrop: true)), ("20", ShelfLook(rows: twenty, canAirDrop: true)),
            ("not-found", ShelfLook(rows: [three[0], ShelfRow(id: 4, name: "Old notes.txt", size: 90, isMissing: true)])),
            ("copy", ShelfLook(rows: [ShelfRow(id: 5, name: "IMG_0412.heic", size: 3_100_000, isCopy: true), three[1]], canAirDrop: true)),
            ("full", ShelfLook(rows: twenty, note: "The shelf holds 20 files. 1 not added.", canAirDrop: true)),
        ]
        for (name, look) in shelves {
            for (scheme, contrast) in [("", false), ("-contrast", true)] {
                var view = IslandView(island: island, notch: NotchPanelTests.look())
                view.shelf = look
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
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "notch-files-\(name)\(scheme).png"))
            }
        }
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let rows = NotchRows(shows: .constant(true), opensOnClick: .constant(false), isSmall: .constant(false), showsBattery: .constant(true))
            let host = NSHostingView(rootView: rows.frame(width: 640, height: 900).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: look)
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "settings-shelf-\(name).png"))
        }
    }
}
