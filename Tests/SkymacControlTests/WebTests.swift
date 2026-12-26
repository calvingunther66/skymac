import AppKit
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

/// Reads pages in Google Chrome, so it only runs with SKYMAC_WEB_TEST=1, and only if Chrome is installed.
///
/// Each test starts a Chrome of its own in the background, with a new and empty profile and a local file. It is found by that
/// profile's folder, used by its process id, and ended afterwards. The person's own Chrome is not looked at. An Electron app cannot
/// be started like this; `PageTests` has a stand-in for one.
@MainActor
@Suite(
    .serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WEB_TEST"] == "1"),
    .enabled(if: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil, "Google Chrome is not installed."))
final class WebTests {
    private let folder: URL
    private var pid: pid_t = 0
    private var hands: Hands!
    private var request = ""

    init() {
        let place = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(filePath: $0) } ?? .temporaryDirectory
        folder = place.appending(path: "skymac-web-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        hands = Hands(log: ActionLog(nil)) { _ in false }
        request = hands.begin()
    }

    isolated deinit {
        // The watcher ends with the folder.
        for signal in [SIGTERM, SIGKILL] {
            // The browser first. It ends its helpers itself.
            let left = processes()
            if left.contains(where: { $0 == pid }) { kill(pid, signal) } else { left.forEach { kill($0, signal) } }
            for _ in 0..<30 where !processes().isEmpty { usleep(200_000) }
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// The processes of the Chrome with this test's profile, and no others.
    private func processes(browserOnly: Bool = false) -> [pid_t] {
        let (ps, output) = (Process(), Pipe())
        (ps.executableURL, ps.arguments, ps.standardOutput) = (URL(filePath: "/bin/ps"), ["-axo", "pid=,args="], output)
        try? ps.run()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        return lines.filter { $0.contains("Google Chrome") && $0.contains("--user-data-dir=\(folder.path)") && !(browserOnly && $0.contains("--type=")) }
            .compactMap { $0.split(separator: " ").first.flatMap { pid_t($0) } }
    }

    /// Ends that Chrome and removes its profile if this process ends first, as when the test runs out of time or is stopped.
    private func watch() throws {
        let watcher = Process()
        watcher.executableURL = URL(filePath: "/bin/sh")
        watcher.arguments = ["-c", """
            trap '' INT TERM HUP
            while kill -0 "$1" 2>/dev/null; do [ -d "$2" ] || exit 0; sleep 1; done
            for signal in TERM KILL; do
                ps -axo pid=,args= | grep -F "Google Chrome" | grep -F -- "--user-data-dir=$2" | while read -r pid rest; do kill -$signal "$pid"; done
                sleep 3
            done
            rm -rf "$2"
            """, "skymac-web-watcher", String(getpid()), folder.path]
        (watcher.standardOutput, watcher.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try watcher.run()
    }

    /// All that it uses, in MB.
    private func memory() -> Int {
        processes().reduce(0) { sum, pid in
            var usage = rusage_info_v4()
            let isKnown = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0 }
            }
            return sum + (isKnown ? Int(usage.ri_phys_footprint) / 1_048_576 : 0)
        }
    }

    private func chrome(_ page: String, at place: String = "") async throws -> NSRunningApplication {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "page.html")
        try page.write(to: file, atomically: true, encoding: .utf8)
        try watch()
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = [
            "-g", "-n", "-a", "Google Chrome", "--args", "--user-data-dir=\(folder.path)", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain",
            "--disable-sync", "--window-size=700,600", "--window-position=60,100", file.absoluteString + place,
        ]
        try open.run()
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(250))
            guard let found = processes(browserOnly: true).first else { continue }
            pid = found
            guard let app = NSRunningApplication(processIdentifier: found), AXNode.application(pid: found).windows.contains(where: { $0.title.contains("skymac") }) else { continue }
            // Its first pictures take a moment, and nothing here depends on how long.
            try await Task.sleep(for: .seconds(1))
            return app
        }
        throw Problem.didNotStart
    }

    private enum Problem: Error { case didNotStart }

    /// The hands find an app by its name, so they refuse the test's Chrome while the person's own runs.
    private func needsToBeTheOnlyChrome() throws {
        if Apps.find("com.google.Chrome")?.processIdentifier != pid { try Test.cancel("Another Chrome is running, so steps in this one are refused. Not tested.") }
    }

    private func id(_ part: String, in app: NSRunningApplication) async throws -> String {
        String(try #require(try await hands.look(at: app, for: request).lines.first { $0.contains(part) }, "\(part)").prefix { $0 != " " })
    }

    private static let page = """
        <!doctype html><meta charset="utf-8"><title>skymac test page</title>
        <h1>A page for skymac</h1><p id="s">Nothing yet</p>
        <p><button onclick="s.textContent='Counted'">Count</button> <button onclick="s.textContent='Deleted'">Delete account</button></p>
        <p><input placeholder="Note"> <input type="password" placeholder="Secret" value="hunter2secret"> <input type="search" placeholder="Look up"></p>
        <p><textarea aria-label="Message">draft</textarea> <a href="#x">A link</a></p>
        <div aria-label="Delete all" onclick="s.textContent='Wiped'"><p>Invoice</p></div>
        <div role="alertdialog" aria-label="Account"><p>This cannot be undone.</p><button>OK</button></div>
        \((1...90).map { "<div role='group' aria-label='Level \($0)'>" }.joined())<input aria-label="Deep note">\(String(repeating: "</div>", count: 90))
        """

    @Test func onlyTheRunningRequestWakesAPage() async throws {
        let app = try await chrome(Self.page)
        #expect(await PageEngine.of(app.bundleURL) == .browser)
        func isAwake() async -> Bool { await WindowReader.read(pid, limit: 400).hasPage }
        try #require(await !isAwake(), "It was awake before anything asked, so this test says nothing.")
        // Nobody's request, an old one, and one that was stopped.
        let old = request
        request = hands.begin()
        for id in [nil, old] {
            let reading = try await hands.look(at: app, for: id)
            #expect(reading.isPageMissing && !reading.lines.isEmpty)
        }
        hands.stop()
        #expect(try await hands.look(at: app, for: request).isPageMissing)
        try await Task.sleep(for: .seconds(1))
        #expect(await !isAwake())

        request = hands.begin()
        let before = memory()
        var first: (Reading, Duration)?
        // It stays awake, so there is only one round.
        try await undisturbed("waking a page", rounds: 1) {
            let start = ContinuousClock.now
            let reading = try await hands.look(at: app, for: request)
            first = first ?? (reading, start.duration(to: .now))
        }
        let (reading, time) = try #require(first)
        print("Web: the page came \(time) after look. Chrome used \(before) MB before and \(memory()) MB after.")
        #expect(time < .seconds(3))
        #expect(!reading.isPageMissing && !reading.isLate && !reading.isCut)
        for text in ["button \"Count\"", "button \"Delete account\"", "textfield \"Note\"", "password field", "textarea \"Message\"", "\"A page for skymac\""] {
            #expect(reading.lines.contains { $0.contains(text) }, "\(text)")
        }
        #expect(!reading.lines.contains { $0.contains("hunter2") || $0.contains("•") })
        // The setting for screen readers was not touched.
        #expect(AXNode.application(pid: pid).attr("AXEnhancedUserInterface") as? Bool == false)
    }

    @Test func theGateKnowsWhatIsInAPage() async throws {
        let app = try await chrome(Self.page)
        _ = try await hands.look(at: app, for: request)
        let reader = ScreenReader()
        let lines = await reader.read(app, limit: 400).lines
        func target(_ part: String) throws -> ActionTarget {
            let line = try #require(lines.first { $0.contains(part) }, "\(part)")
            return ScreenReader.target(try #require(reader.element(String(line.prefix { $0 != " " }))).node)
        }
        func judge(_ action: Action, _ part: String, knowsHistory: Bool = false) throws -> Bool {
            if case .ask = Gate.judge(action, on: try target(part), in: Hands.context(app), knowsHistory: knowsHistory) { true } else { false }
        }
        // The page itself has the focus while none of its fields does, and can listen to keys.
        let page = try #require(AXNode.application(pid: pid).first { $0.role == "AXWebArea" })
        #expect(ScreenReader.target(page).isInWebPage)
        #expect(Gate.judge(.type("one"), on: ScreenReader.target(page), in: Hands.context(app), knowsHistory: true) != .allow)
        // Chrome does not say that the group around it takes the click.
        #expect(try judge(.press, "\"Invoice\"") && !judge(.press, "\"Nothing yet\""))
        for part in ["\"Count\"", "\"Note\"", "\"Message\"", "\"Deep note\"", "password field", "\"A link\""] { #expect(try target(part).isInWebPage, "\(part)") }
        for part in ["\"Reload\"", "\"Address and search bar\""] { #expect(try !target(part).isInWebPage, "\(part)") }
        #expect(try target("password field").isSecure)
        #expect(try judge(.press, "\"Delete account\"") && !judge(.press, "\"Count\""))
        // The page's own dialog.
        #expect(try judge(.press, "button \"OK\""))
        // Return and line breaks can send what is written there, but not from Chrome's own address bar.
        #expect(try judge(.keys(["return"]), "\"Note\"") && judge(.keys(["return"]), "\"Deep note\"") && !judge(.keys(["return"]), "\"Address and search bar\""))
        #expect(try judge(.type("one\ntwo"), "\"Message\"") && !judge(.type("one"), "\"Message\""))
        #expect(try judge(.type("one"), "\"Message\"", knowsHistory: true))
        #expect(try Gate.judge(.type("x"), on: target("password field"), in: Hands.context(app)) == .deny("password fields are for the person"))
    }

    @Test func findsWhatAStepShouldBring() async throws {
        let app = try await chrome(Self.page)
        // It asks for the page itself.
        #expect(try await hands.sees(Expected(text: "a page for SKYMAC", gone: "Counted"), in: app, for: request))
        #expect(try await !hands.sees(Expected(text: "hunter2", gone: nil), in: app, for: request))
    }

    @Test func pressesInAPage() async throws {
        let app = try await chrome(Self.page)
        try needsToBeTheOnlyChrome()
        #expect(await hands.run(.press(id: try await id("\"Count\"", in: app)), in: app, for: request) == .done("press “Count”"))
        #expect(try await hands.sees(Expected(text: "Counted", gone: "Nothing yet"), in: app, for: request))
    }

    /// Chrome moves the cursor a moment after it said that it did.
    @Test func typesIntoTheFieldThatWasNamed() async throws {
        let app = try await chrome(Self.page)
        try needsToBeTheOnlyChrome()
        #expect(await hands.run(.type("one", id: try await id("\"Note\"", in: app), replacing: false), in: app, for: request) == .done("type “one” into “Note”"))
        #expect(await hands.run(.type("two", id: try await id("\"Look up\"", in: app), replacing: false), in: app, for: request) == .done("type “two” into “Look up”"))
        let lines = try await hands.look(at: app, for: request).lines
        #expect(lines.contains { $0.contains("\"Note\" = \"one\"") } && lines.contains { $0.contains("\"Look up\" = \"two\"") })
    }

    /// The same without the hands: when the cursor arrives, and that it can be told by comparing the two.
    @Test func theCursorComesLaterThanChromeSays() async throws {
        let app = try await chrome(Self.page)
        _ = try await hands.look(at: app, for: request)
        let root = AXNode.application(pid: pid)
        for name in ["Note", "Look up", "Note"] {
            let field = try #require(root.first { $0.isText && $0.string("AXPlaceholderValue") == name })
            let start = ContinuousClock.now
            #expect(field.set(kAXFocusedAttribute, kCFBooleanTrue))
            let isThere = { root.focused.map { CFEqual($0.element, field.element) } ?? false }
            let atOnce = isThere()
            while !isThere(), start.duration(to: .now) < .seconds(1) { usleep(2000) }
            print("Web: the cursor was in \(name) \(atOnce ? "at once" : "after \(start.duration(to: .now))").")
            #expect(isThere())
        }
    }

    /// Many sites put their dialogs at the end of the page, in a box without a height.
    @Test func findsADialogAtTheEndOfALongPage() async throws {
        let app = try await chrome("""
            <!doctype html><meta charset="utf-8"><title>skymac dialog</title><div id="l"></div>
            <div style="height:0"><div style="height:0"><div role="dialog" aria-label="Chat" style="position:fixed;top:150px;left:150px;background:white">
            <p>Delete this chat?</p><input type="password" placeholder="Secret" value="hunter2secret"><button>Yes</button></div></div></div><script>
            let h = ""
            for (let i = 1; i <= 3000; i++) h += "<p>Message " + i + " <button>Archive " + i + "</button></p>"
            l.innerHTML = h
            </script>
            """)
        let reading = try await hands.look(at: app, for: request)
        #expect(reading.hasHidden && reading.lines.contains { $0.contains("\"Yes\"") } && reading.lines.contains { $0.contains("Delete this chat?") })
        let start = ContinuousClock.now
        let all = await WindowReader.read(pid, limit: 1300, all: true)
        print("Web: all of a page with 3000 messages took \(start.duration(to: .now)), whole \(all.isWhole).")
        #expect(try await !hands.sees(Expected(text: nil, gone: "Delete this chat"), in: app, for: request))
        #expect(try await hands.sees(Expected(text: nil, gone: "Server error"), in: app, for: request))
        let frames = try #require(await hands.secureFrames(of: app))
        #expect(frames.count == 1)
    }

    /// 5000 messages, once from the start and once scrolled to the end.
    @Test(arguments: [false, true]) func readsALongPageInTime(fromTheEnd: Bool) async throws {
        let app = try await chrome("""
            <!doctype html><meta charset="utf-8"><title>skymac long page</title><div id="l"></div><script>
            let h = ""
            for (let i = 1; i <= 5000; i++) h += "<p>Message " + i + " <a href='#m" + i + "'>Open " + i + "</a> <button>Archive " + i + "</button></p>"
            l.innerHTML = h
            if (location.hash) scrollTo(0, 1e9)
            </script>
            """, at: fromTheEnd ? "#end" : "")
        let before = memory()
        var start = ContinuousClock.now
        _ = try await hands.look(at: app, for: request)
        let first = start.duration(to: .now)
        start = .now
        let reading = try await hands.look(at: app, for: request)
        print("Web: a long page took \(first) with waking and \(start.duration(to: .now)) again, \(reading.lines.count) lines. Chrome used \(before) MB before and \(memory()) MB after.")
        #expect(start.duration(to: .now) < .seconds(WindowReader.seconds))
        #expect(!reading.isLate && !reading.isPageMissing)
        // What is out of view is left out, and it says so.
        #expect(reading.hasHidden)
        #expect(reading.lines.contains { $0.contains("\"Archive \(fromTheEnd ? 5000 : 1)\"") })
        #expect(!reading.lines.contains { $0.contains("\"Archive 2500\"") || $0.contains("\"Archive \(fromTheEnd ? 1 : 5000)\"") })
    }
}
