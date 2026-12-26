import SkymacCore
import Testing

@testable import SkymacControl

extension LiveTests {
    /// Finding what the person named in skymac's own test app, behind the other windows.
    @MainActor
    @Suite(.serialized)
    struct NamedLiveTests {
        private let hands = Hands(log: ActionLog(nil)) { _ in false }

        /// Two windows lie on top of each other, and only the one in front counts.
        @Test func onlyTheWindowInFrontCounts() async throws {
            let fixture = try await TestApp(["--named", "--behind"])
            let request = hands.begin()
            // A look shows all of it.
            let lines = try await hands.look(at: fixture.app, limit: 400).lines
            #expect(lines.count { $0.contains("\"Reply\"") } == 2 && lines.contains { $0.contains("\"Archive\"") })
            // Switched off in front, and on behind it.
            #expect(try await hands.control(named: "Reply", nil, in: fixture.app, for: request) == nil)
            #expect(try await hands.control(named: "Archive", nil, in: fixture.app, for: request) == nil)
            #expect(try await hands.control(named: "Count", nil, in: fixture.app, for: request) != nil)
        }

        /// A page can take the keys for itself, so back and forward are chosen from the menu, whatever its language.
        @Test func choosesFromAMenuThatIsShut() async throws {
            let fixture = try await TestApp(["--menu"])
            let request = hands.begin()
            var aims = 0
            hands.onAim = { _, _, _ in aims += 1 }
            #expect(try await hands.menuItem(for: "]", in: fixture.app, for: request) == nil)
            #expect(try await hands.menuItem(for: "r", in: fixture.app, for: request) == nil)
            for key in ["[", "]"] {
                // macOS takes up to a second to say that an item of a menu that is shut is no longer off.
                var found: String?
                for _ in 0..<30 where found == nil {
                    found = try await hands.menuItem(for: key, in: fixture.app, for: request)
                    if found == nil { try await Task.sleep(for: .milliseconds(100)) }
                }
                let item = try #require(found)
                #expect(await hands.run(.press(id: item), in: fixture.app, for: request) == .done("press “\(key == "[" ? "Zurück" : "Vorwärts")”"))
                try await Task.sleep(for: .milliseconds(200))
            }
            // It is nowhere on the screen, so the pointer does not go there.
            #expect(aims == 0)
            #expect(fixture.finish().split(separator: "\n") == ["Went back", "Went forward"])
        }

        /// After about a second it is for Claude, which would otherwise wait for nothing.
        @Test func givesUpSoon() async throws {
            let fixture = try await TestApp(["--named", "--rows", "300", "--slow", "20000"])
            let request = hands.begin()
            let start = ContinuousClock.now
            #expect(try await hands.control(named: "Count", nil, in: fixture.app, for: request) == nil)
            let time = start.duration(to: .now)
            print("In a very slow app a rule gave up after \(time)")
            #expect(time < .seconds(1.5))
        }
    }
}
