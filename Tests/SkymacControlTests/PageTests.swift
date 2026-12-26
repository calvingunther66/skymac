import AppKit
import SkymacCore
import Testing

@testable import SkymacControl

@Suite struct PageEngineTests {
    /// By what is in the app. A name says nothing, and Flutter's framework is not Chromium.
    @Test func isFoundByTheFrameworks() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        func app(_ name: String, _ files: String...) throws -> URL {
            let app = folder.appending(path: "\(name).app")
            try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
            for file in files {
                let file = app.appending(path: "Contents/Frameworks/\(file)")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: file)
            }
            return app
        }
        #expect(PageEngine.of(try app("One", "Some Browser Framework.framework/Resources/resources.pak")) == .browser)
        #expect(PageEngine.of(try app("Two", "Squirrel.framework/Resources/Info.plist", "Electron Framework.framework/Resources/resources.pak")) == .electron)
        #expect(PageEngine.of(try app("Google Chrome")) == nil)
        #expect(PageEngine.of(try app("Four", "FlutterMacOS.framework/Resources/icudtl.dat")) == nil)
        #expect(PageEngine.of(nil) == nil)
    }
}

extension LiveTests {
    /// skymac's test app in the shape of an Electron app: it has a framework of that name, and shows its page only while
    /// `AXManualAccessibility` is on. It shows that skymac sets this and puts it back, not that a real Electron app obeys.
    @MainActor
    @Suite(.serialized)
    final class PageTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        private let hands = Hands(log: ActionLog(nil)) { _ in false }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private func standIn(id: String = "test.skymac.page", _ arguments: String...) async throws -> TestApp {
            let contents = folder.appending(path: "\(UUID().uuidString)/Stand-in.app/Contents")
            let files = FileManager.default
            for part in ["MacOS", "Frameworks/Electron Framework.framework/Resources"] {
                try files.createDirectory(at: contents.appending(path: part), withIntermediateDirectories: true)
            }
            try files.copyItem(at: try TestApp.built, to: contents.appending(path: "MacOS/Stand-in"))
            try Data().write(to: contents.appending(path: "Frameworks/Electron Framework.framework/Resources/resources.pak"))
            let about = ["CFBundleIdentifier": id, "CFBundleName": "Stand-in", "CFBundleExecutable": "Stand-in", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: about, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
            return try await TestApp(["--page"] + arguments, at: contents.appending(path: "MacOS/Stand-in"))
        }

        /// What happened to the setting, once the app had time to say so.
        private func changes(_ fixture: TestApp) async throws -> [String] {
            try await Task.sleep(for: .milliseconds(300))
            return fixture.finish().split(separator: "\n").filter { $0.hasPrefix("page") }.map(String.init)
        }

        @Test func isAskedForOnceAndPutBack() async throws {
            let fixture = try await standIn()
            // Without a running request, or for an old one, nothing is asked.
            let old = hands.begin()
            hands.end()
            for id in [nil, old] { #expect(try await hands.look(at: fixture.app, for: id).isPageMissing) }
            var (request, rounds) = ("", 0)
            try await undisturbed("asking for a page", reset: {
                request = hands.begin()
                rounds += 1
                // Until the page of the round before is gone.
                try await Task.sleep(for: .seconds(1))
            }) {
                let reading = try await hands.look(at: fixture.app, for: request)
                #expect(!reading.isPageMissing && reading.lines.contains { $0.contains("button \"Reply\"") })
            }
            _ = try await hands.look(at: fixture.app, for: request)
            hands.end()
            #expect(try await changes(fixture) == Array(repeating: ["page on", "page off"], count: rounds).flatMap(\.self))
        }

        /// Someone else turned it on, and counts on it.
        @Test func whatWasOnStaysOn() async throws {
            let fixture = try await standIn("--page-on")
            let request = hands.begin()
            #expect(try await !hands.look(at: fixture.app, for: request).isPageMissing)
            #expect(await hands.run(.keys(["left"]), in: fixture.app, for: request) == .done("press left on “Message”"))
            hands.end()
            #expect(try await !hands.look(at: fixture.app, for: hands.begin()).isPageMissing)
            hands.end()
            #expect(try await changes(fixture) == [])
            // Also when there is nothing on the page, and it has to look at the setting to know.
            let empty = try await standIn("--page-on", "--page-never")
            #expect(try await hands.look(at: empty.app, for: hands.begin()).isPageMissing)
            hands.end()
            #expect(try await changes(empty) == [])
        }

        /// The page sleeps again after each request. What has the cursor in it is only known once it is awake.
        @Test func aStepWithoutALookWakesThePageFirst() async throws {
            var asked: [Question] = []
            let hands = Hands(log: ActionLog(nil)) { question in
                asked.append(question)
                return false
            }
            let fixture = try await standIn()
            _ = try await hands.look(at: fixture.app, for: hands.begin())
            let request = hands.begin()
            guard case .failed = await hands.run(.keys(["return"]), in: fixture.app, for: request) else {
                Issue.record("It was sent.")
                return
            }
            #expect(asked == [Question(app: "Stand-in", what: "press return on “Message”", why: "Return can send what is written")])
            // Typing goes to the web too.
            hands.knowsHistory = true
            guard case .failed = await hands.run(.type("hello", id: nil, replacing: false), in: fixture.app, for: request) else {
                Issue.record("It was typed.")
                return
            }
            #expect(asked.count == 2)
            hands.end()
            #expect(try await changes(fixture) == ["page on", "page off", "page on", "page off"])
        }

        /// Without a page, nobody can say what Return would do.
        @Test func aPageThatStaysAwayAsks() async throws {
            var asked: [Question] = []
            let hands = Hands(log: ActionLog(nil)) { question in
                asked.append(question)
                return false
            }
            let fixture = try await standIn("--page-never")
            guard case .failed = await hands.run(.keys(["return"]), in: fixture.app, for: hands.begin()) else {
                Issue.record("It was pressed.")
                return
            }
            #expect(asked.map(\.what) == ["press return on something without a name"])
        }

        /// A page that sleeps does not show that something is gone.
        @Test func whatIsInASleepingPageIsNotGone() async throws {
            let fixture = try await standIn()
            #expect(try await !hands.sees(Expected(text: nil, gone: "Reply"), in: fixture.app, for: hands.begin()))
            #expect(try await hands.sees(Expected(text: "Reply", gone: "Server error"), in: fixture.app, for: hands.begin()))
        }

        @Test func isPutBackByStopAndByTheNextRequest() async throws {
            let fixture = try await standIn()
            _ = try await hands.look(at: fixture.app, for: hands.begin())
            hands.stop()
            // The next request may ask again, right after.
            #expect(try await !hands.look(at: fixture.app, for: hands.begin()).isPageMissing)
            _ = hands.begin()
            #expect(try await changes(fixture) == ["page on", "page off", "page on", "page off"])
        }

        @Test func isNotAskedForWhereItMayNot() async throws {
            let secrets = try await standIn(id: "com.1password.stand-in")
            await #expect(throws: HandsError.self) { try await self.hands.look(at: secrets.app, for: self.hands.begin()) }
            #expect(try await changes(secrets) == [])
            // It has no Chromium in it.
            let plain = try await TestApp(["--page"])
            #expect(try await !hands.look(at: plain.app, for: hands.begin()).isPageMissing)
            #expect(try await changes(plain) == [])
        }
    }
}
