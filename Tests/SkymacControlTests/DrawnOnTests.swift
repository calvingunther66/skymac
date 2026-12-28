import AppKit
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

extension LiveTests {
    /// skymac's test app has a button without a name that a word is drawn on, and two that are drawn as "Delete": one called OK, and one that a label beside it calls Fine.
    @MainActor
    @Suite(.serialized)
    final class DrawnOnTests {
        private let fixture: TestApp
        private let app: NSRunningApplication
        private let logFile = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8)).log")
        private let log: ActionLog
        private var hands: Hands!
        private var request = ""
        private var questions: [Question] = []
        private var answer = true
        /// While the person looks at the card.
        private var onAsk: @MainActor () -> Void = {}
        /// What the invented recognition finds, and how often a picture was taken for it.
        private var drawn: String? = "Archive"
        private var pictures = 0
        /// What it finds at the right edge of a small picture, and in one of the whole window, in global points.
        private var beside: String?
        private var onWindow: [DrawnWord] = []
        private var isFailing = false
        /// Of the latest picture, if it is of the whole window.
        private var window: CGRect?

        init() async throws {
            fixture = try await TestApp(["--drawn", "Archive", "--then", "Delete"])
            app = fixture.app
            log = ActionLog(logFile)
            hands = Hands(log: log) { [weak self] question in
                self?.questions.append(question)
                self?.onAsk()
                return self?.answer == true ? .yes : .no
            }
            request = hands.begin()
        }

        deinit { try? FileManager.default.removeItem(at: logFile) }

        private func lines() async throws -> [String] { try await hands.look(at: app).lines }
        private func id(_ part: String) async throws -> String {
            String(try #require(try await lines().first { $0.contains(part) }, "\(part)").prefix { $0 != " " })
        }
        /// It is the only one with nothing after its role.
        private func unnamed() async throws -> String { String(try #require(try await lines().first { $0.hasSuffix(" button") }).prefix { $0 != " " }) }
        private func shows(_ part: String) async throws -> Bool { try await lines().contains { $0.contains(part) } }
        private func frame(_ id: String) async throws -> CGRect {
            try #require(try await DryRun().controls(of: RunningApp(id: app.processIdentifier, name: "")).first { $0.identifier == id }).frame
        }
        private func press(_ id: String) async -> StepResult { await hands.run(.press(id: id), in: app, for: request) }

        private func find() -> [DrawnWord]? {
            if isFailing { return nil }
            if let window {
                return onWindow.map { word in
                    let frame = word.frame.offsetBy(dx: -window.minX, dy: -window.minY)
                    return DrawnWord(word.text, CGRect(x: frame.minX / window.width, y: frame.minY / window.height, width: frame.width / window.width, height: frame.height / window.height))
                }
            }
            let words = [(drawn, 0.45), (beside, 0.85)].compactMap { text, x in text.map { DrawnWord($0, CGRect(x: x, y: 0.45, width: 0.1, height: 0.1)) } }
            return words.filter { !$0.text.isEmpty }
        }

        /// Pictures are blank, and `drawn` is found in the middle of what is asked for. Nil: no permission.
        private func invent() {
            hands.words = WordReader { [weak self] _ in DispatchQueue.main.sync { MainActor.assumeIsolated { self?.find() } } }
            hands.mayPhotograph = { [weak self] _, _ in if self?.drawn == nil { throw PictureError.needsPermission } }
            hands.photograph = { [weak self] app, spot, _ in
                guard let self, drawn != nil else { throw PictureError.needsPermission }
                pictures += 1
                window = nil
                let image = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
                let area: CGRect = switch spot {
                case .control(_, let frame): frame
                case .place(let point): CGRect(x: point.x - 80, y: point.y - 24, width: 160, height: 48)
                case .largestWindow, .window: AXNode.application(pid: app.processIdentifier).windows.first?.frame ?? .zero
                }
                if case .largestWindow = spot { window = area }
                if case .window = spot { window = area }
                return MaskedPicture(image: image, area: area)
            }
        }

        /// The words are on the card, and neither in the answer to the brain nor in the log. They also do not make it pass.
        @Test func theCardSaysWhatIsDrawnThere() async throws {
            invent()
            answer = false
            for word in ["Archive", "Cancel"] {
                drawn = word
                guard case .failed(let why) = await press(try await unnamed()) else {
                    Issue.record("It was pressed.")
                    return
                }
                #expect(!why.contains(word))
            }
            #expect(questions.map(\.drawn) == [.init("Archive", isAround: false), .init("Cancel", isAround: false)])
            #expect(questions.allSatisfy { $0.what == "press something without a name" })
            log.flush()
            let written = try String(contentsOf: logFile, encoding: .utf8)
            #expect(written.contains("declined") && !written.contains("Archive") && !written.contains("Cancel"))
        }

        /// The pad below Save is unknown to accessibility.
        @Test func aPlaceIsReadToo() async throws {
            invent()
            let save = try await frame("save-button")
            _ = await hands.run(.click(CGPoint(x: save.midX, y: save.maxY + 8 + 12)), in: app, for: request)
            #expect(questions.map(\.drawn) == [.init("Archive", isAround: true)])
            // The click takes a moment to arrive.
            try await Task.sleep(for: .milliseconds(200))
            #expect(fixture.finish().contains("Pad 1"))
        }

        @Test func withoutAPictureItAsksAsBefore() async throws {
            invent()
            drawn = nil
            #expect(await press(try await unnamed()) == .done("press something without a name"))
            #expect(questions.count == 1 && questions.first?.drawn == nil)
            #expect(try await shows("Pressed icon"))
        }

        @Test func aSlowReadingIsNotWaitedFor() async throws {
            invent()
            hands.photograph = { _, _, _ in
                try await Task.sleep(for: .seconds(8))
                throw PictureError.noWindow
            }
            let id = try await unnamed()
            let start = ContinuousClock.now
            #expect(await press(id) == .done("press something without a name"))
            let time = start.duration(to: .now)
            #expect(time > .seconds(0.9) && time < .seconds(3))
            #expect(questions.count == 1 && questions.first?.drawn == nil)
        }

        @Test func aStopWhileItReadsAsksNothing() async throws {
            invent()
            hands.photograph = { [weak self] _, _, _ in
                self?.hands.stop()
                try await Task.sleep(for: .seconds(8))
                throw PictureError.noWindow
            }
            let id = try await unnamed()
            let start = ContinuousClock.now
            #expect(await press(id) == .failed(HandsError.stopped.localizedDescription))
            #expect(start.duration(to: .now) < .seconds(0.9) && questions.isEmpty)
        }

        /// Recognition can be off by a letter the second time. The yes still holds, also if it cannot be read again.
        @Test func aLetterMoreOrLessDoesNotUndoAYes() async throws {
            invent()
            for second in ["Archlve", nil] {
                drawn = "Archive"
                onAsk = { [weak self] in self?.drawn = second }
                #expect(await press(try await unnamed()) == .done("press something without a name"))
            }
            #expect(questions.count == 2)
        }

        /// The same control in the same place, still without a name. Only the picture tells.
        @Test func anotherWordThereUndoesAYes() async throws {
            invent()
            onAsk = { [weak self] in self?.drawn = "Delete" }
            #expect(await press(try await unnamed()) == .failed("what is drawn there has changed. Look again."))
            #expect(questions.count == 1)
            #expect(try await shows("Nothing yet"))
        }

        /// Recognition fails the second time. That says nothing, so the yes holds.
        @Test func aFailedReadingUndoesNoYes() async throws {
            invent()
            onAsk = { [weak self] in self?.isFailing = true }
            #expect(await press(try await unnamed()) == .done("press something without a name"))
            #expect(questions.map(\.drawn) == [.init("Archive", isAround: false)])
        }

        /// A clock or a counter beside it goes on while the person reads the card.
        @Test func aNumberBesideAPlaceMayChange() async throws {
            invent()
            let save = try await frame("save-button")
            let pad = CGPoint(x: save.midX, y: save.maxY + 8 + 12)
            beside = "0:41"
            onAsk = { [weak self] in self?.beside = "0:46" }
            guard case .done = await hands.run(.click(pad), in: app, for: request) else {
                Issue.record("It was not clicked.")
                return
            }
            #expect(questions.first?.drawn?.text == "Archive 0:41")
            onAsk = { [weak self] in self?.drawn = "Delete" }
            #expect(await hands.run(.click(pad), in: app, for: request) == .failed("what is drawn there has changed. Look again."))
            try await Task.sleep(for: .milliseconds(200))
            let printed = fixture.finish()
            #expect(printed.contains("Pad 1") && !printed.contains("Pad 2"))
        }

        /// An ordinary press takes no picture, and neither does a look at an app where everything has a name.
        @Test func ordinaryWorkTakesNoPicture() async throws {
            invent()
            #expect(await press(try await id("button \"Count\"")) == .done("press “Count”"))
            #expect(await press(try await id("button \"OK\"")) == .done("press “OK”"))
            let named = try await TestApp(["--named"])
            let reading = try await hands.look(at: named.app)
            #expect(reading.lines.contains { $0.contains("button \"Icon\"") })
            #expect(await hands.readUnnamed(in: reading, of: named.app, for: request).lines == reading.lines)
            #expect(pictures == 0 && questions.isEmpty)
        }

        // MARK: A risk drawn on a control with a name

        private func look() async throws -> [String] { await hands.readUnnamed(in: try await hands.look(at: app), of: app, for: request).lines }
        private func isPressed(_ id: String) async -> Bool { if case .done = await press(id) { true } else { false } }

        /// What was read may add a question. No later reading takes it away, whatever it finds, and neither does an answer.
        @Test func aLaterReadingRemovesNoQuestion() async throws {
            invent()
            onWindow = [DrawnWord("Delete", try await frame("okay").insetBy(dx: 8, dy: 8)), DrawnWord("Archive", try await frame("icon").insetBy(dx: 8, dy: 8))]
            #expect(try await look().contains { $0.hasSuffix(" button (no name; the picture shows \"Archive\")") })
            let okay = try await id("button \"OK\"")
            answer = false
            #expect(await !isPressed(okay))
            #expect(questions.count == 1 && questions.first?.drawn?.text == "Delete")
            // A smaller picture in which the word is missed, one with another word, and one that fails.
            for words in [[], [DrawnWord("Fine", try await frame("okay").insetBy(dx: 8, dy: 8))], nil] as [[DrawnWord]?] {
                (onWindow, isFailing) = (words ?? [], words == nil)
                _ = try await hands.picture(of: app, for: request)
                _ = try await look()
                #expect(await !isPressed(okay))
            }
            #expect(questions.count == 4)
            // Nothing is found on it after the yes, so its name decides. The next press asks all the same.
            (answer, isFailing, drawn) = (true, false, "")
            #expect(await isPressed(okay))
            #expect(await isPressed(okay))
            #expect(questions.count == 6)
            // Another risk than the one on the card.
            onAsk = { [weak self] in self?.drawn = "Send" }
            #expect(await press(okay) == .failed("what is drawn there has changed. Look again."))
            onAsk = {}
            #expect(await isPressed(okay))
            #expect(questions.last?.drawn?.text == "Send")
            request = hands.begin()
            #expect(await isPressed(okay))
            #expect(questions.count == 8)
        }

        /// The picture for Claude is read too.
        @Test func aPictureForClaudeAddsTheQuestion() async throws {
            invent()
            onWindow = [DrawnWord("Delete", try await frame("okay").insetBy(dx: 8, dy: 8))]
            let okay = try await id("button \"OK\"")
            _ = try await hands.picture(of: app, for: request)
            answer = false
            #expect(await !isPressed(okay))
            #expect(pictures == 1 && questions.first?.drawn?.text == "Delete")
        }

        /// Only the label beside it says "Fine". The look and the gate have to agree that it has a name, and the risk counts.
        @Test func aLabelBesideItIsItsName() async throws {
            invent()
            let place = try await frame("linked")
            onWindow = [DrawnWord("Delete", place.insetBy(dx: 8, dy: 8))]
            let line = try #require(try await look().first { $0.contains("(named \"Fine\")") })
            #expect(!line.contains("no name"))
            answer = false
            #expect(await !isPressed(String(line.prefix { $0 != " " })))
            #expect(questions.map(\.what) == ["press “Fine”"] && questions.first?.drawn?.text == "Delete")
        }

        /// A long page is not read in time, so the next look does not wait for it again. The next request tries once more.
        @Test func aLookWaitsOnlyOnce() async throws {
            invent()
            hands.photograph = { [weak self] _, _, _ in
                self?.pictures += 1
                try await Task.sleep(for: .seconds(8))
                throw PictureError.noWindow
            }
            #expect(await hands.words.warm())
            for count in [1, 1] {
                _ = try await look()
                #expect(pictures == count)
            }
            request = hands.begin()
            hands.words = WordReader { _ in [] }
            #expect(await hands.words.warm())
            _ = try await look()
            #expect(pictures == 2)
        }

        // MARK: With real pictures

        private func needsPermission() throws {
            guard CGPreflightScreenCaptureAccess() else { try Test.cancel("Whatever runs this has no Screen Recording permission, so nothing can be said.") }
        }

        /// Until macOS has Vision ready, which can take 35 s after a new build. Then the times below are the ordinary ones.
        private func ready() async throws {
            try needsPermission()
            #expect(await hands.words.warm())
        }

        @Test(.timeLimit(.minutes(3))) func readsTheRealButton() async throws {
            try await ready()
            answer = false
            let before = Memory.footprint
            for round in 1...4 {
                let id = try await unnamed()
                let start = ContinuousClock.now
                _ = await press(id)
                print("Reading the button, round \(round): asked after \(start.duration(to: .now)), \(Memory.footprint - before) MB more than before the first.")
            }
            #expect(questions.map(\.drawn) == Array(repeating: .init("Archive", isAround: false), count: 4))
        }

        @Test(.timeLimit(.minutes(3))) func aRealChangeUndoesAYes() async throws {
            try await ready()
            #expect(await press(try await unnamed()) == .done("press something without a name"))
            onAsk = { [app] in
                kill(app.processIdentifier, SIGUSR1)
                usleep(300_000)
            }
            #expect(await press(try await unnamed()) == .failed("what is drawn there has changed. Look again."))
            #expect(questions.compactMap(\.drawn?.text) == ["Archive", "Archive"])
        }

        /// The unnamed button gets its word, marked as read. The one called OK then asks, for this request only.
        @Test(.timeLimit(.minutes(3))) func aLookReadsTheRealWindow() async throws {
            try await ready()
            let (start, before) = (ContinuousClock.now, Memory.footprint)
            let plain = try await hands.look(at: app)
            let middle = ContinuousClock.now
            let reading = await hands.readUnnamed(in: plain, of: app, for: request)
            print("A look took \(start.duration(to: middle)), and reading its picture \(middle.duration(to: .now)), with \(Memory.footprint - before) MB more.")
            #expect(reading.lines.contains { $0.hasSuffix(" button (named \"Fine\")") })
            #expect(reading.lines.filter { $0.contains("the picture shows") }.map { $0.drop { $0 != " " } } == [" button (no name; the picture shows \"Archive\")"])
            #expect(reading.lines.count == plain.lines.count)
            answer = false
            let okay = try await id("button \"OK\"")
            guard case .failed = await press(okay) else {
                Issue.record("It was pressed.")
                return
            }
            #expect(questions.map(\.what) == ["press “OK”"] && questions.first?.drawn?.text == "Delete")
            answer = true
            #expect(await press(okay) == .done("press “OK”"))
            #expect(questions.count == 2)
            request = hands.begin()
            #expect(await press(try await id("button \"OK\"")) == .done("press “OK”"))
            #expect(questions.count == 2)
        }

        /// What is typed into a password field is black in every picture, also in a small one around it.
        @Test(.timeLimit(.minutes(3))) func aPasswordFieldIsBlack() async throws {
            try await ready()
            let field = try #require(AXNode.application(pid: app.processIdentifier).first { $0.identifier == "secret-field" }?.frame)
            for spot in [Spot.largestWindow, .place(CGPoint(x: field.midX, y: field.midY))] {
                let picture = try await hands.masked(app, spot, for: request)
                let scale = Double(picture.image.width) / picture.area.width
                let part = try #require(picture.image.cropping(to: CGRect(
                    x: (field.midX - 20 - picture.area.minX) * scale, y: (field.minY - picture.area.minY) * scale, width: 40 * scale, height: field.height * scale)))
                let bitmap = NSBitmapImageRep(cgImage: part)
                for x in stride(from: 0, to: part.width, by: 3) { for y in stride(from: 0, to: part.height, by: 3) {
                    #expect((bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.01)
                } }
                // The rest is not: a picture that is black all over would say nothing. This is just below the field.
                let below = try #require(NSBitmapImageRep(cgImage: picture.image).colorAt(x: Int((field.midX - picture.area.minX) * scale), y: Int((field.maxY + 6 - picture.area.minY) * scale)))
                #expect(below.brightnessComponent > 0.05)
            }
        }
    }
}
