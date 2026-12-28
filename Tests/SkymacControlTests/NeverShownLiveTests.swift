import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

/// Real apps that are never shown. **Only with the person at the Mac**: `SKYMAC_DISPLAY_TEST=1 scripts/test.sh --filter
/// NeverShownLiveTests`. It needs what `DisplayLiveTests` needs. Each app is only used if it is not running, and only what
/// was started here is quit afterwards.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_DISPLAY_TEST"] == "1"))
final class NeverShownLiveTests {
    private static let ids = [
        "Calculator": "com.apple.calculator", "Dictionary": "com.apple.Dictionary", "Chess": "com.apple.Chess", "Grapher": "com.apple.grapher",
    ]
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-never-\(UUID().uuidString)")
    private let suite = "skymac-never-live-\(UUID().uuidString)"
    private let hands: Hands
    /// The processes that were started here.
    private var started: [pid_t] = []

    init() throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A step that asks gets no.
        hands = Hands(log: ActionLog(nil)) { _ in false }
        hands.hidden.isAllowed = { true }
        hands.hidden.defaults = UserDefaults(suiteName: suite)
        hands.hidden.noteURL = folder.appending(path: "hidden.json")
        hands.tasksAtOnce = { 2 }
        let program = try TestApp.built.deletingLastPathComponent().appending(path: "skymac-display")
        (hands.hidden.system as! MacScreens).program = program
        let make = hands.makeDisplay
        hands.makeDisplay = {
            let display = make()
            (display.system as! MacScreens).program = program
            return display
        }
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func isRunning(_ name: String) -> Bool { Self.ids[name].map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false }

    private func open(_ name: String, _ request: String) async throws -> NSRunningApplication {
        let result = await hands.run(.openHidden(name), in: nil, for: request)
        try #require(result == .done("open \(name) out of sight"), "\(name): \(result)")
        let app = try #require(hands.hiddenApp(for: request))
        started.append(app.processIdentifier)
        return app
    }

    private func id(_ app: NSRunningApplication, _ request: String, _ matches: (String) -> Bool) async throws -> String {
        let lines = try await hands.look(at: app, limit: 400, for: request).lines
        let found = lines.first(where: matches)
        let line = try #require(found, "\(lines.prefix(60))")
        return String(line.prefix { $0 != " " })
    }

    private func done(_ step: Step, _ app: NSRunningApplication, _ request: String) async {
        let result = await hands.run(step, in: app, for: request)
        if case .failed(let why) = result { Issue.record("\(app.localizedName ?? ""): \(why)") }
    }

    /// Quits what was started here, and nothing else.
    private func quit() {
        for app in started.compactMap({ NSRunningApplication(processIdentifier: $0) }) {
            app.terminate()
            for _ in 0..<40 where !app.isTerminated { RunLoop.main.run(until: .now + 0.05) }
            if !app.isTerminated { app.forceTerminate() }
        }
        started = []
    }

    /// No window of these comes on the real screen even once.
    private func watched(_ names: [String], _ body: () async throws -> Void) async throws {
        for name in names where isRunning(name) { try Test.cancel("\(name) is running, so it is left alone.") }
        // The build that came before this takes memory, and gives it back in a moment.
        let system = hands.hidden.system
        for _ in 0..<60 where system.pressure != 1 || system.freeLevel < 30 { try await Task.sleep(for: .seconds(0.5)) }
        print("Memory: level \(system.freeLevel), pressure \(system.pressure)")
        let real = Displays.all().map { CGRect(x: $0.x, y: $0.y, width: $0.widthPt, height: $0.heightPt) }
        let watchers = names.map { WindowWatcher($0, real: real) }
        watchers.forEach { $0.start() }
        defer {
            hands.end()
            hands.endTasks(why: "the test is over")
            watchers.forEach { $0.stop() }
            quit()
        }
        try await body()
        hands.end()
        hands.endTasks(why: "the test is done")
        try await Task.sleep(for: .seconds(2))
        for (watcher, name) in zip(watchers, names) {
            let result = watcher.stop()
            #expect(result.looks > 100 && result.seen.isEmpty, "\(name) was in sight at \(Set(result.seen.map(\.debugDescription)))")
        }
    }

    private func dictionary(_ request: String) async throws {
        let app = try await open("Dictionary", request)
        // It puts the word of last time into the field a moment after it opens. The answer is then to look again, as Claude does.
        var typed = StepResult.failed("")
        for _ in 0..<3 {
            let field = try await id(app, request) { $0.localizedCaseInsensitiveContains("search") && $0.contains("field") }
            typed = await hands.run(.type("window", id: field, replacing: true), in: app, for: request)
            guard case .failed(let why) = typed, why.contains("Look again") else { break }
            try await Task.sleep(for: .seconds(1))
        }
        if case .failed(let why) = typed { Issue.record("Dictionary: \(why)") }
        await done(.keys(["return"]), app, request)
        try await Task.sleep(for: .seconds(2))
        let lines = try await hands.look(at: app, limit: 400, for: request).lines
        print("Dictionary: \(lines.count) controls after the word, such as \(lines.prefix(40))")
        #expect(lines.contains { $0.localizedCaseInsensitiveContains("opening") }, "the page of the word")
        // Hidden, macOS calls every window a dialog.
        #expect(!lines.contains { $0.contains("[dialog]") })
    }

    @Test func dictionaryChessAndGrapherOneAfterAnother() async throws {
        try await watched(["Dictionary", "Chess", "Grapher"]) {
            var request = hands.begin()
            try await dictionary(request)
            // A new game and a new graph, and nothing is saved.
            for name in ["Chess", "Grapher"] {
                request = hands.begin()
                let app = try await open(name, request)
                await done(.keys(["cmd", "n"]), app, request)
                try await Task.sleep(for: .seconds(2))
                let picture = try? await hands.picture(of: app, for: request)
                print("\(name): \(try await hands.look(at: app, for: request).lines.count) controls after New, \(picture.map { "a picture of \($0.jpeg.count) bytes" } ?? "no picture")")
            }
        }
    }

    /// Each app on the list that is installed and not running. Only counts are printed, since some hold what is the person's.
    @Test func everyAppOnTheListOpensAndCanBeRead() async throws {
        for id in HiddenDisplay.neverShown.sorted() {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
                print("\(name): it is running, so it is left alone")
                continue
            }
            try await watched([name]) {
                let request = hands.begin()
                let result = await hands.run(.openHidden(name), in: nil, for: request)
                started += NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier)
                guard case .done = result, let app = hands.hiddenApp(for: request) else { return print("\(name): \(result)") }
                let count = try await hands.look(at: app, for: request).lines.count
                let picture = (try? await hands.picture(of: app, for: request)) != nil
                print("\(name): \(count) controls, \(picture ? "a picture" : "no picture")")
            }
        }
    }

    /// Digital Color Meter is not on the list. It is refused until the second switch is on, here only in this test's own settings.
    @Test func oneThatIsNotOnTheListNeedsTheSecondSwitch() async throws {
        let (name, id) = ("Digital Color Meter", "com.apple.DigitalColorMeter")
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { try Test.cancel("\(name) is running, so it is left alone.") }
        try await watched([name]) {
            var request = hands.begin()
            let refused = await hands.run(.openHidden(name), in: nil, for: request)
            guard case .failed(let why) = refused else {
                Issue.record("\(refused)")
                return
            }
            #expect(why.contains("has not checked") && NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty)
            hands.hidden.defaults?.set(true, forKey: HiddenDisplay.uncheckedKey)
            request = hands.begin()
            let app = try await open(name, request)
            print("\(name): \(try await hands.look(at: app, for: request).lines.count) controls")
            #expect(hands.hidden.defaults?.string(forKey: HiddenDisplay.cameIntoSightKey) == nil)
        }
    }

    /// Print would end Dictionary, since a hidden app has no window that macOS counts as open. It is refused, and the app goes on.
    @Test func printIsRefusedAndTheAppGoesOn() async throws {
        try await watched(["Dictionary"]) {
            let request = hands.begin()
            let app = try await open("Dictionary", request)
            #expect(await hands.run(.keys(["cmd", "p"]), in: app, for: request) == .failed(Hands.printsIt))
            try await Task.sleep(for: .seconds(2))
            #expect(!app.isTerminated)
            #expect(try await !hands.look(at: app, for: request).lines.isEmpty)
        }
    }

    @Test func calculatorOnItsDisplayBesideDictionary() async throws {
        try await watched(["Calculator", "Dictionary"]) {
            let request = hands.begin()
            try await dictionary(request)
            let beside = try hands.beginBeside(app: "Calculator", parent: request).get()
            let app = try await open("Calculator", beside)
            let seven = try await id(app, beside) { $0.contains("button \"7\"") }
            await done(.press(id: seven), app, beside)
        }
    }
}
