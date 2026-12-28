import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

/// Looks, again and again, for a window of one app on a display that the person sees.
final class WindowWatcher: @unchecked Sendable {
    struct Window: Sendable {
        let owner: String
        let frame: CGRect
        var alpha = 1.0
    }

    private let owner: String
    private let real: [CGRect]
    private let list: @Sendable () -> [Window]
    private let lock = NSLock()
    private var isOver = false
    private var sightings: [CGRect] = []
    private var times: [ContinuousClock.Instant] = []
    /// From the first to the last time that something was in sight.
    var span: Duration { lock.withLock { times.first.map { $0.duration(to: times.last!) } ?? .zero } }
    private var looks = 0
    private var thread: Thread?

    init(_ owner: String, real: [CGRect], list: @escaping @Sendable () -> [Window] = WindowWatcher.onScreen) {
        (self.owner, self.real, self.list) = (owner, real, list)
    }

    static func onScreen() -> [Window] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerName as String] as? String, let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return Window(owner: owner, frame: frame, alpha: window[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    func look() {
        let seen = list().filter { window in (window.owner == owner || window.owner.hasSuffix("(\(owner))")) && window.alpha > 0 && real.contains { $0.intersects(window.frame) } }
        lock.withLock {
            looks += 1
            sightings += seen.map(\.frame)
            if !seen.isEmpty { times.append(.now) }
        }
    }

    func start() {
        let thread = Thread { [self] in
            while !lock.withLock({ isOver }) {
                autoreleasepool { look() }
                usleep(1000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
    }

    /// Where it was seen, and how often was looked.
    @discardableResult func stop() -> (seen: [CGRect], looks: Int) {
        lock.withLock {
            isOver = true
            return (sightings, looks)
        }
    }
}

/// The watcher itself, with a pretended list of windows.
@Suite struct WindowWatcherTests {
    @Test func itSeesOnlyThatAppOnARealDisplay() {
        let real = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let away = CGRect(x: 1500, y: 950, width: 300, height: 200)
        let peeking = CGRect(x: 1430, y: 890, width: 300, height: 200)
        func seen(_ windows: [WindowWatcher.Window]) -> [CGRect] {
            let watcher = WindowWatcher("Calculator", real: [real]) { windows }
            watcher.look()
            return watcher.stop().seen
        }
        #expect(seen([.init(owner: "Calculator", frame: away), .init(owner: "Notes", frame: real), .init(owner: "Calculator", frame: real, alpha: 0)]).isEmpty)
        #expect(seen([.init(owner: "Calculator", frame: peeking)]) == [peeking])
        // A panel that another process draws for it.
        #expect(seen([.init(owner: "Open and Save Panel Service (Calculator)", frame: peeking)]) == [peeking])
    }

    @Test func itLooksOnAThreadOfItsOwn() async throws {
        let watcher = WindowWatcher("x", real: [CGRect(x: 0, y: 0, width: 10, height: 10)]) { [.init(owner: "x", frame: CGRect(x: 1, y: 1, width: 2, height: 2))] }
        watcher.start()
        try await Task.sleep(for: .milliseconds(100))
        let result = watcher.stop()
        #expect(result.looks > 3 && !result.seen.isEmpty)
    }
}

/// The real helper, a real hidden display and real apps. **Only with the person at the Mac**: `SKYMAC_DISPLAY_TEST=1
/// swift test --filter DisplayLiveTests`. It needs Accessibility, and Screen Recording for the picture, for whatever
/// runs it. Calculator and TextEdit are each only used if they are not running. The apps a test started are ended afterwards.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_DISPLAY_TEST"] == "1"))
final class DisplayLiveTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-display-\(UUID().uuidString)")
    private let hands: Hands

    init() throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hands = Hands(log: ActionLog(nil)) { _ in false }
        hands.hidden.isAllowed = { true }
        hands.hidden.noteURL = folder.appending(path: "hidden.json")
        let build = try TestApp.built.deletingLastPathComponent()
        (hands.hidden.system as! MacScreens).program = build.appending(path: "skymac-display")
        // The test app in a bundle, so that it can be started hidden as any app.
        let bundle = folder.appending(path: "SkymacFixture.app")
        let program = bundle.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: program, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try TestApp.built, to: program.appending(path: "SkymacFixture"))
        let plist: [String: Any] = ["CFBundleIdentifier": HiddenDisplay.fixtureID, "CFBundleName": "SkymacFixture", "CFBundleExecutable": "SkymacFixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: bundle.appending(path: "Contents/Info.plist"))
        hands.hidden.fixture = bundle
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// What the person has in front of them.
    private struct Theirs: Equatable {
        let around = Surroundings()
        let main = CGMainDisplayID()
        let bounds = CGDisplayBounds(CGMainDisplayID())
        var windows: [Int: CGRect] = [:]

        init(without app: String) {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            for window in list where window[kCGWindowLayer as String] as? Int == 0 && window[kCGWindowOwnerName as String] as? String != app {
                if let number = window[kCGWindowNumber as String] as? Int, let bounds = window[kCGWindowBounds as String] as? NSDictionary {
                    windows[number] = CGRect(dictionaryRepresentation: bounds)
                }
            }
        }
    }

    private func isRunning(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }

    /// Opens `name` out of sight, does `work`, and fails if a window of it was in sight even once before it was asked for.
    private func watched(_ name: String, _ id: String, atMost: Duration = .zero, leavesDisplay: Bool = false, ending: ((String) -> Void)? = nil, _ work: (NSRunningApplication, String) async throws -> Void) async throws {
        guard !isRunning(id) else { try Test.cancel("\(name) is running, so it is left alone.") }
        for _ in 0..<40 where CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) < 1 {
            try await Task.sleep(for: .milliseconds(250))
        }
        // Compiling the tests can leave a small Mac short of memory for a while, and then the work is refused.
        for _ in 0..<240 where hands.hidden.system.pressure != 1 || hands.hidden.system.freeLevel < 27 { try await Task.sleep(for: .milliseconds(500)) }
        let (before, touches) = (Theirs(without: name), Surroundings.touches)
        let watcher = WindowWatcher(name, real: Displays.all().map { CGRect(x: $0.x, y: $0.y, width: $0.widthPt, height: $0.heightPt) })
        watcher.start()
        let request = hands.begin()
        defer {
            hands.end()
            watcher.stop()
        }
        let opened = await hands.run(.openHidden(name), in: nil, for: request)
        // One that was refused half way still runs, hidden.
        if opened != .done("open \(name) out of sight") { NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach(finish) }
        try #require(opened == .done("open \(name) out of sight"), "\(opened)")
        let app = try #require(hands.hiddenApp)
        try await work(app, request)
        if let ending { ending(request) } else { hands.end() }
        try await Task.sleep(for: .seconds(1))
        let result = watcher.stop()
        #expect(result.looks > 100)
        if atMost > .zero, !result.seen.isEmpty { print("\(name) was in sight for \(watcher.span)") }
        #expect(result.seen.isEmpty || watcher.span < atMost, "\(name) was in sight for \(watcher.span) at \(Set(result.seen.map(\.debugDescription)))")
        #expect(app.isHidden, "it stays running and hidden")
        #expect((hands.hidden.system as! MacScreens).isHiddenDisplayThere() == leavesDisplay)
        if leavesDisplay {} else if touches == Surroundings.touches { #expect(before == Theirs(without: name)) } else { print("\(name): the person used the Mac, so nothing can be said about their windows.") }
    }

    /// The next test needs it gone, and the display too.
    private func finish(_ app: NSRunningApplication) {
        app.terminate()
        for _ in 0..<40 where !app.isTerminated { RunLoop.main.run(until: .now + 0.05) }
        if !app.isTerminated { app.forceTerminate() }
        for _ in 0..<100 where isRunning(app.bundleIdentifier ?? "") || (hands.hidden.system as! MacScreens).isHiddenDisplayThere() {
            RunLoop.main.run(until: .now + 0.05)
        }
    }

    /// TextEdit keeps an untitled text in its iCloud folder. Only the file that this test made goes, and to the Trash.
    private func trashDraft(since began: Date) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~TextEdit/Documents")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("Untitled") {
            guard let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, made > began,
                let text = try? NSAttributedString(url: file, options: [:], documentAttributes: nil).string, text.lowercased() == "typed out of sight"
            else { continue }
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
    }

    private func id(_ part: String, _ app: NSRunningApplication) async throws -> String {
        let line = try #require(try await hands.look(at: app).lines.first { $0.contains(part) }, "\(part)")
        return String(line.prefix { $0 != " " })
    }
    private func see(_ part: String, _ app: NSRunningApplication, _ location: SourceLocation = #_sourceLocation) async throws {
        try await Task.sleep(for: .milliseconds(400))
        let lines = try await hands.look(at: app).lines
        #expect(lines.contains { $0.contains(part) }, "\(part)", sourceLocation: location)
    }
    private func done(_ step: Step, _ app: NSRunningApplication, _ request: String) async {
        let result = await hands.run(step, in: app, for: request)
        if case .failed(let why) = result { Issue.record("\(step): \(why)") }
    }

    @Test func theTestApp() async throws {
        var app: NSRunningApplication?
        defer { app.map(finish) }
        try await watched("SkymacFixture", HiddenDisplay.fixtureID) { running, request in
            app = running
            await done(.press(id: try await id("button \"Count\"", running)), running, request)
            try await see("Pressed count-button", running)
            // By place: only a click reaches the pad.
            let pad = try #require(try await DryRun().controls(of: RunningApp(id: running.processIdentifier, name: "SkymacFixture")).first { $0.name == "Count" })
            await done(.click(CGPoint(x: pad.frame.midX, y: pad.frame.midY)), running, request)
            await done(.type("typed out of sight", id: try await id("\"Note\"", running), replacing: true), running, request)
            try await see("typed out of sight", running)
            await done(.scroll(id: try await id("\"From 1\"", running), down: 10, right: 0), running, request)
            await done(.press(id: try await id("button \"Ask\"", running)), running, request)
            try await see("Close it", running)
            let picture = try await hands.picture(of: running, for: request)
            #expect(!picture.jpeg.isEmpty && hands.hidden.work?.bounds?.intersects(picture.frame) == true)
            await done(.press(id: try await id("button \"Close it\"", running)), running, request)
        }
    }

    @Test func calculator() async throws {
        var app: NSRunningApplication?
        defer { app.map(finish) }
        try await watched("Calculator", "com.apple.calculator") { running, request in
            app = running
            await done(.press(id: try await id("button \"7\"", running)), running, request)
            await done(.press(id: try await id("button \"5\"", running)), running, request)
            try await see("75", running)
            let picture = try await hands.picture(of: running, for: request)
            #expect(!picture.jpeg.isEmpty)
        }
    }

    @Test func textEdit() async throws {
        var app: NSRunningApplication?
        let began = Date.now
        defer {
            app.map(finish)
            trashDraft(since: began)
        }
        try await watched("TextEdit", "com.apple.TextEdit") { running, request in
            app = running
            for keys in [["cmd", "n"], ["cmd", "o"]] {
                let refused = await hands.run(.keys(keys), in: running, for: request)
                #expect(refused == .failed(Hands.staysInWindow), "\(refused)")
            }
            await done(.type("typed out of sight", id: nil, replacing: false), running, request)
            try await see("typed out of sight", running)
            // TextEdit saves it in a file of its own, and no window opens for that.
            await done(.keys(["cmd", "s"]), running, request)
            try await Task.sleep(for: .seconds(1))
            #expect(hands.hidden.system.windows(running.processIdentifier).count == 1)
        }
    }

    /// It ends with a sheet open, which macOS draws also while the app is hidden. The display stays until it is gone.
    @Test func aSheetLeftOpenShowsNothing() async throws {
        var app: NSRunningApplication?
        defer { app.map(finish) }
        try await watched("SkymacFixture", HiddenDisplay.fixtureID, leavesDisplay: true) { running, request in
            app = running
            await done(.press(id: try await id("button \"Ask\"", running)), running, request)
            try await see("Close it", running)
        }
    }

    @Test func stopHidesItAndBringsItHome() async throws {
        var app: NSRunningApplication?
        defer { app.map(finish) }
        try await watched("SkymacFixture", HiddenDisplay.fixtureID, ending: { _ in self.hands.stop() }) { running, _ in app = running }
        #expect(hands.hidden.work == nil)
    }

    /// skymac is gone from one moment to the next, as in a crash. The helper hides the app before the display goes.
    @Test func losingSkymacShowsNothing() async throws {
        var app: NSRunningApplication?
        defer { app.map(finish) }
        try await watched("SkymacFixture", HiddenDisplay.fixtureID) { running, _ in
            app = running
            (hands.hidden.system as! MacScreens).dropDisplay()
            try await Task.sleep(for: .seconds(1))
            #expect(hands.hidden.work == nil)
        }
    }

    /// The helper alone is killed, so nothing hides the app before the display goes. skymac hides it as soon as it notices.
    @Test func killingTheHelperIsNoticedAtOnce() async throws {
        var app: NSRunningApplication?
        defer { app.map(finish) }
        try await watched("SkymacFixture", HiddenDisplay.fixtureID, atMost: .milliseconds(400)) { running, _ in
            app = running
            let pkill = try Process.run(URL(filePath: "/usr/bin/pkill"), arguments: ["-9", "-P", "\(getpid())", "-x", "skymac-display"])
            pkill.waitUntilExit()
            try await Task.sleep(for: .seconds(1))
            #expect(hands.hidden.work == nil)
        }
    }

    /// The one time a window may show: after the person's "Bring it here", which the watcher is stopped for.
    @Test func bringItHere() async throws {
        guard !isRunning(HiddenDisplay.fixtureID) else { try Test.cancel("The test app is running.") }
        let request = hands.begin()
        defer { hands.end() }
        let watcher = WindowWatcher("SkymacFixture", real: Displays.all().map { CGRect(x: $0.x, y: $0.y, width: $0.widthPt, height: $0.heightPt) })
        watcher.start()
        try #require(await hands.run(.openHidden("SkymacFixture"), in: nil, for: request) == .done("open SkymacFixture out of sight"))
        let app = try #require(hands.hiddenApp)
        defer { finish(app) }
        #expect(watcher.stop().seen.isEmpty)
        hands.hidden.bringHere()
        try await Task.sleep(for: .seconds(1))
        let main = CGDisplayBounds(CGMainDisplayID())
        let shown = WindowWatcher.onScreen().filter { $0.owner == "SkymacFixture" }
        #expect(!shown.isEmpty && shown.allSatisfy { main.intersects($0.frame) })
    }
}
