import AppKit
import Testing

@testable import SkymacControl

@Suite struct ExpectedTests {
    private func sight(_ texts: String..., isWhole: Bool = true) -> ScreenReader.Sight { ScreenReader.Sight(texts: texts, isWhole: isWhole) }

    @Test func looksForTheText() {
        #expect(Expected(text: "saved", gone: nil).isMet(by: sight("Inbox", "Saved at 9:41")))
        #expect(Expected(text: "message  sent", gone: nil).isMet(by: sight("Message\nsent")))
        #expect(!Expected(text: "Saved", gone: nil).isMet(by: sight("Inbox", "Save")))
        #expect(!Expected(text: "Saved", gone: nil).isMet(by: sight()))
    }

    @Test func whatIsGoneMustHaveBeenLookedForEverywhere() {
        #expect(Expected(text: nil, gone: "Saving").isMet(by: sight("Saved")))
        #expect(!Expected(text: nil, gone: "Saving").isMet(by: sight("Saving…")))
        #expect(!Expected(text: nil, gone: "Saving").isMet(by: sight("Saved", isWhole: false)))
        // What is there is there, also in a part.
        #expect(Expected(text: "Saved", gone: nil).isMet(by: sight("Saved", isWhole: false)))
        #expect(!Expected(text: "Saved", gone: "Saving").isMet(by: sight("Saved", "Saving…")))
    }
}

extension LiveTests {
    /// What a step should bring, in skymac's test app.
    @MainActor
    @Suite(.serialized)
    final class SeesTests {
        private let hands = Hands(log: ActionLog(nil)) { _ in false }

        private func time(_ work: () async throws -> Void) async rethrows -> Duration {
            let start = ContinuousClock.now
            try await work()
            return start.duration(to: .now)
        }

        @Test func waitsForWhatTakesAMoment() async throws {
            let fixture = try await TestApp()
            let request = hands.begin()
            let line = try #require(try await hands.look(at: fixture.app).lines.first { $0.contains("\"Save\"") })
            #expect(await hands.run(.press(id: String(line.prefix { $0 != " " })), in: fixture.app, for: request) == .done("press “Save”"))
            let took = try await time { () async throws in #expect(try await hands.sees(Expected(text: "Saved", gone: "Saving"), in: fixture.app, for: request)) }
            print("Saved was seen after \(took). It appears after 1 s.")
            #expect(took > .seconds(0.7) && took < .seconds(2))
            // It is there now, so it does not wait.
            let again = try await time { () async throws in #expect(try await hands.sees(Expected(text: "saved", gone: nil), in: fixture.app, for: request)) }
            #expect(again < .seconds(0.5))
            // A window's title counts too.
            #expect(try await hands.sees(Expected(text: "skymac fixture", gone: nil), in: fixture.app, for: request))
        }

        private func press(_ name: String, in fixture: TestApp, for request: String) async throws {
            let line = try #require(try await hands.look(at: fixture.app).lines.first { $0.contains("button \"\(name)\"") })
            #expect(await hands.run(.press(id: String(line.prefix { $0 != " " })), in: fixture.app, for: request) == .done("press “\(name)”"))
        }

        /// "Loading…" comes 0.15 s after the press, and goes 1 s later.
        @Test func whatIsNotThereYetIsNotGone() async throws {
            let fixture = try await TestApp()
            let request = hands.begin()
            try await press("Load", in: fixture, for: request)
            let took = try await time { () async throws in #expect(try await hands.sees(Expected(text: nil, gone: "Loading"), in: fixture.app, for: request)) }
            print("Loading was gone after \(took). It goes after 1.15 s.")
            #expect(took > .seconds(0.8) && took < .seconds(2.5))
        }

        /// The second "Saved" says nothing if the first one is still there.
        @Test func knowsWhatWasThereBefore() async throws {
            let fixture = try await TestApp()
            let request = hands.begin()
            let saved = Expected(text: "Saved", gone: nil)
            #expect(try await !hands.isAlready(saved, in: fixture.app, for: request))
            try await press("Save", in: fixture, for: request)
            #expect(try await hands.sees(saved, in: fixture.app, for: request))
            #expect(try await hands.isAlready(saved, in: fixture.app, for: request))
            #expect(try await hands.isAlready(Expected(text: nil, gone: "Loading"), in: fixture.app, for: request))
            await #expect(throws: HandsError.over) { try await hands.isAlready(saved, in: fixture.app, for: "old") }
        }

        /// A list shows the first 120 letters of a text. This looks at all of it.
        @Test func readsALongTextToItsEnd() async throws {
            let fixture = try await TestApp(["--card"])
            let request = hands.begin()
            #expect(try await !hands.look(at: fixture.app).lines.contains { $0.contains("Payment failed") })
            #expect(try await hands.sees(Expected(text: "payment failed", gone: nil), in: fixture.app, for: request))
            #expect(try await !hands.sees(Expected(text: nil, gone: "payment failed"), in: fixture.app, for: request))
        }

        @Test func givesUpAfterThreeSeconds() async throws {
            let fixture = try await TestApp()
            let request = hands.begin()
            let took = try await time { () async throws in #expect(try await !hands.sees(Expected(text: "Sent", gone: nil), in: fixture.app, for: request)) }
            #expect(took > .seconds(2.8) && took < .seconds(4))
        }

        @Test func aPasswordIsNeverThere() async throws {
            let fixture = try await TestApp(["--secret", "hunter2"])
            let request = hands.begin()
            for text in ["hunter2", "•"] { #expect(try await !hands.sees(Expected(text: text, gone: nil), in: fixture.app, for: request)) }
            #expect(try await hands.sees(Expected(text: "Count", gone: "hunter2"), in: fixture.app, for: request))
            #expect(try await !hands.look(at: fixture.app).lines.contains { $0.contains("hunter2") || $0.contains("•") })
        }

        /// Also in the middle of one long reading.
        @Test(arguments: [false, true]) func endsAtOnceWithItsRequest(isStop: Bool) async throws {
            let fixture = try await TestApp(["--rows", "2000"])
            let request = hands.begin()
            let waiting = Task { try await hands.sees(Expected(text: "Sent", gone: nil), in: fixture.app, for: request) }
            try await Task.sleep(for: .milliseconds(600))
            let took = await time {
                if isStop { hands.stop() } else { _ = hands.begin() }
                await #expect(throws: isStop ? HandsError.stopped : .over) { try await waiting.value }
            }
            #expect(took < .milliseconds(150))
        }
    }
}
