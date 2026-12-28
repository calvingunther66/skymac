import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

/// Two real hidden displays, with Calculator and TextEdit. **Only with the person at the Mac**: `SKYMAC_DISPLAY_TEST=1
/// swift test --filter ParallelLiveTests`. It needs what `DisplayLiveTests` needs. Each app is only used if it is not
/// running, and is ended afterwards. It prints the times and the memory level.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_DISPLAY_TEST"] == "1"))
final class ParallelLiveTests {
    private static let apps = [("Calculator", "com.apple.calculator"), ("TextEdit", "com.apple.TextEdit")]
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-parallel-\(UUID().uuidString)")
    private let hands: Hands
    /// A text from before this is never the test's.
    private let began = Date.now

    init() throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hands = Hands(log: ActionLog(nil)) { _ in false }
        hands.hidden.isAllowed = { true }
        hands.hidden.noteURL = folder.appending(path: "hidden.json")
        hands.tasksAtOnce = { 2 }
        let program = try TestApp.built.deletingLastPathComponent().appending(path: "skymac-display")
        let make = hands.makeDisplay
        hands.makeDisplay = {
            let display = make()
            (display.system as! MacScreens).program = program
            return display
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private var level: Int { hands.hidden.system.freeLevel }

    private func isRunning(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }

    /// Why it did not open is what one wants to know.
    private func open(_ name: String, _ id: String) async throws {
        let before = level
        let result = await hands.run(.openHidden(name), in: nil, for: id)
        try #require(result == .done("open \(name) out of sight"), "\(name): \(result), level \(before) before and \(level) after")
    }

    /// A few steps and looks in the task's own app.
    private func work(_ name: String, _ id: String) async throws {
        try await open(name, id)
        let app = try #require(hands.hiddenApp(for: id))
        for _ in 0..<3 {
            let lines = try await hands.look(at: app, for: id).lines
            let step: Step
            if name == "Calculator" {
                let line = try #require(lines.first { $0.contains("button \"7\"") })
                step = .press(id: String(line.prefix { $0 != " " }))
            } else {
                step = .type("out of sight ", id: nil, replacing: false)
            }
            let result = await hands.run(step, in: app, for: id)
            if case .failed(let why) = result { Issue.record("\(name): \(why)") }
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func finish() {
        for (_, id) in Self.apps {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                app.terminate()
                for _ in 0..<40 where !app.isTerminated { RunLoop.main.run(until: .now + 0.05) }
                if !app.isTerminated { app.forceTerminate() }
            }
        }
        trashDrafts()
        for _ in 0..<100 where Self.apps.contains(where: { isRunning($0.1) }) || (1...4).contains(where: { hands.hidden.system.isThere($0) }) {
            RunLoop.main.run(until: .now + 0.05)
        }
    }

    /// TextEdit keeps an untitled text, and opens it again the next time. Then skymac leaves it alone, since it could be the person's.
    /// Only a file with nothing but this test's words goes, to the Trash or to the temporary folder.
    private func trashDrafts() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~TextEdit/Documents")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // TextEdit may name it after its first words.
        for file in files where ["untitled", "out of sight", "still here"].contains(where: file.lastPathComponent.lowercased().hasPrefix) {
            guard let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, made >= began, let text = try? NSAttributedString(url: file, options: [:], documentAttributes: nil).string,
                text.lowercased().wholeMatch(of: /(out of sight ?|still here)+\s*/) != nil
            else { continue }
            // Terminal may not use the Trash.
            if (try? FileManager.default.trashItem(at: file, resultingItemURL: nil)) == nil {
                try? FileManager.default.moveItem(at: file, to: FileManager.default.temporaryDirectory.appending(path: "skymac-draft-\(UUID().uuidString).rtf"))
            }
        }
    }

    /// The time it took, with no window of either app in sight even once.
    private func watched(_ what: String, _ body: () async throws -> Void) async throws -> Duration {
        for (name, id) in Self.apps where isRunning(id) { try Test.cancel("\(name) is running, so it is left alone.") }
        for _ in 0..<240 where hands.hidden.system.pressure != 1 || level < 37 { try await Task.sleep(for: .milliseconds(500)) }
        let real = Displays.all().map { CGRect(x: $0.x, y: $0.y, width: $0.widthPt, height: $0.heightPt) }
        let watchers = Self.apps.map { WindowWatcher($0.0, real: real) }
        watchers.forEach { $0.start() }
        defer {
            hands.endTasks(why: "the test is over")
            watchers.forEach { $0.stop() }
            finish()
        }
        let (main, bounds, before, start) = (CGMainDisplayID(), CGDisplayBounds(CGMainDisplayID()), level, ContinuousClock.now)
        try await body()
        let took = start.duration(to: .now)
        let during = level
        hands.endTasks(why: "the test is done")
        try await Task.sleep(for: .seconds(2))
        for (watcher, app) in zip(watchers, Self.apps) {
            let result = watcher.stop()
            #expect(result.looks > 100 && result.seen.isEmpty, "\(app.0) was in sight at \(Set(result.seen.map(\.debugDescription)))")
        }
        #expect(main == CGMainDisplayID() && bounds == CGDisplayBounds(CGMainDisplayID()))
        print("\(what): \(took). kern.memorystatus_level before \(before), during \(during), after \(level)")
        return took
    }

    @Test func twoAtOnceAgainstOneAfterTheOther() async throws {
        _ = try await watched("One after the other") {
            for (name, _) in Self.apps {
                let id = try hands.beginBeside(app: name, parent: nil).get()
                try await work(name, id)
                hands.endTask(id)
            }
        }
        _ = try await watched("Two at once") {
            let ids = try Self.apps.map { try hands.beginBeside(app: $0.0, parent: nil).get() }
            async let first: Void = work(Self.apps[0].0, ids[0])
            async let second: Void = work(Self.apps[1].0, ids[1])
            _ = try await (first, second)
            #expect(hands.tasksBeside.compactMap(\.pid).count == 2)
        }
    }

    /// macOS moves the display that is left when the other goes, and its window has to stay on it.
    @Test func theOtherOneGoesOnWhenOneEnds() async throws {
        _ = try await watched("One ends, one goes on") {
            let ids = try Self.apps.map { try hands.beginBeside(app: $0.0, parent: nil).get() }
            for ((name, _), id) in zip(Self.apps, ids) { try await open(name, id) }
            hands.endTask(ids[0])
            try await Task.sleep(for: .seconds(2))
            #expect(hands.isBeside(ids[1]) && hands.display(for: ids[1]).work != nil)
            let app = try #require(hands.hiddenApp(for: ids[1]))
            let result = await hands.run(.type("still here", id: nil, replacing: false), in: app, for: ids[1])
            if case .failed(let why) = result { Issue.record("\(why)") }
        }
    }
}
