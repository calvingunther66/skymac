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

    private func isRunning(_ name: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.ids[name]!).isEmpty }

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
        let field = try await id(app, request) { $0.localizedCaseInsensitiveContains("search") && $0.contains("field") }
        await done(.type("window", id: field, replacing: true), app, request)
        try await Task.sleep(for: .seconds(1))
        let lines = try await hands.look(at: app, limit: 400, for: request).lines
        print("Dictionary: \(lines.count) controls after the word")
        #expect(lines.count > 3)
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
                print("\(name): \(try await hands.look(at: app, for: request).lines.count) controls after New")
            }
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
