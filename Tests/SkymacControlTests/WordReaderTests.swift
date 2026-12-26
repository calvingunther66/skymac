import AppKit
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

/// Reading a picture, with invented results and one real recognition. No picture of the screen is taken here.
@MainActor
@Suite struct WordReaderTests {
    private let hands = Hands(log: ActionLog(nil)) { _ in false }

    /// No test listens to real keys. No picture is taken here, so none has to be allowed.
    init() {
        hands.startTap = { true }
        hands.mayPhotograph = { _, _ in }
    }

    private static func image(_ words: [(String, CGFloat)], size: CGSize = CGSize(width: 400, height: 80)) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        for (word, x) in words {
            context.textPosition = CGPoint(x: x, y: 30)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 26)])), context)
        }
        return context.makeImage()!
    }

    /// Apple's own recognition, on an image that is drawn here. After a new build of whatever runs the tests macOS may need 35 s for it.
    @Test(.timeLimit(.minutes(3))) func readsWordsAndWhereTheyAre() async throws {
        let reader = WordReader()
        let (start, before) = (ContinuousClock.now, Memory.footprint)
        #expect(await reader.warm())
        print("Ready to read in \(start.duration(to: .now)), with \(Memory.footprint - before) MB more.")
        let image = try Self.image([("Archive", 20), ("Delete", 220)])
        let area = CGRect(x: 100, y: 200, width: 200, height: 40)
        let words = try #require(await reader.read { MaskedPicture(image: image, area: area) })
        #expect(words.map(\.text) == ["Archive", "Delete"])
        // In points of the screen, each word on its own control.
        let (left, right) = (CGRect(x: 100, y: 200, width: 100, height: 40), CGRect(x: 200, y: 200, width: 100, height: 40))
        #expect(Drawn.share(words, among: [left, right]) == [0: "Archive", 1: "Delete"])
        for word in words { #expect(area.insetBy(dx: -1, dy: -1).contains(word.frame), "\(word)") }
    }

    /// No picture of the screen waits for macOS to get ready, and there is one reading at a time.
    @Test func takesNoPictureBeforeItIsReady() async throws {
        let (gate, image) = (DispatchSemaphore(value: 0), try Self.image([]))
        let reader = WordReader { _ in
            gate.wait()
            return []
        }
        _ = hands.begin()
        hands.words = reader
        var pictures = 0
        hands.photograph = { _, _, _ in
            pictures += 1
            return MaskedPicture(image: image, area: .zero)
        }
        let start = ContinuousClock.now
        #expect(await hands.read(.place(.zero), in: .current, for: hands.request) == nil)
        // It never gets ready by itself here, so coming back at all shows the limit. Other tests can hold up the main thread for seconds.
        #expect(start.duration(to: .now) > .seconds(0.9) && pictures == 0)
        // It is still at work, so nothing else starts.
        #expect(await hands.read(.place(.zero), in: .current, for: hands.request) == nil)
        #expect(!reader.isWarm && pictures == 0)
        gate.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.isWarm && pictures == 0)
        gate.signal()
        #expect(await hands.read(.place(.zero), in: .current, for: hands.request)?.text == "" && pictures == 1)
    }

    /// Without the permission nothing is loaded for a picture that cannot be.
    @Test func withoutPermissionVisionIsNotEvenLoaded() async throws {
        hands.words = WordReader { _ in
            Issue.record("Vision was asked.")
            return []
        }
        hands.photograph = { _, _, _ in
            Issue.record("A picture was asked for.")
            throw PictureError.needsPermission
        }
        hands.mayPhotograph = { _, _ in throw PictureError.needsPermission }
        let request = hands.begin()
        #expect(await hands.read(.place(.zero), in: .current, for: request) == nil)
        await #expect(throws: PictureError.needsPermission) { try await self.hands.picture(of: .current, for: request) }
        #expect(!hands.words.isWarm)
    }

    /// That Vision failed does not say that nothing is written there.
    @Test func aFailureIsNotAnEmptyPicture() async throws {
        let (results, image) = (Results([nil, [], nil, []]), try Self.image([]))
        let reader = WordReader { _ in results.next() }
        #expect(await !reader.warm() && !reader.isWarm)
        #expect(await reader.warm() && reader.isWarm)
        #expect(await reader.read { MaskedPicture(image: image, area: .zero) } == nil)
        #expect(await reader.read { MaskedPicture(image: image, area: .zero) } == [])
    }

    private final class Results: @unchecked Sendable {
        private var left: [[DrawnWord]?]
        init(_ all: [[DrawnWord]?]) { left = all }
        func next() -> [DrawnWord]? { left.removeFirst() }
    }

    @Test func aValueInItsLineSaysWhatItIsAndANumberDoesNot() {
        func isUnnamed(_ value: String?, _ names: [String] = [], role: String = "AXPopUpButton", line: Int? = 0) -> Bool {
            Reading.Control(id: "e1", line: line, role: role, isActionable: true, names: names, value: value, frame: .zero).isUnnamed
        }
        #expect(isUnnamed(nil) && isUnnamed("1", role: "AXCheckBox"))
        #expect(!isUnnamed("Red") && !isUnnamed(nil, ["Colour"]) && !isUnnamed(nil, role: "AXTextField") && !isUnnamed(nil, line: nil))
    }

    /// What a yes to a place is for: what is written at it, and no new risk around it.
    @Test func whatGoesOnBesideAPlaceIsNoChange() {
        func isChange(_ before: Seen, _ now: Seen) -> Bool { now.isChange(from: before, at: .place(.zero), nil) }
        #expect(!isChange(Seen("0:41", here: ""), Seen("0:46", here: "")))
        #expect(!isChange(Seen("Play 0:41", here: "Play"), Seen("Play 0:46", here: "Play")))
        #expect(isChange(Seen("Play 0:41", here: "Play"), Seen("Stop 0:41", here: "Stop")))
        #expect(isChange(Seen("Archive", here: ""), Seen("Delete", here: "")))
    }

    @Test func aStopOrANewRequestEndsTheWaitAtOnce() async throws {
        for ends in [{ $0.stop() }, { _ = $0.begin() }, { $0.end() }] as [@MainActor (Hands) -> Void] {
            let request = hands.begin()
            async let result = hands.within(30, for: request) { () async -> Int? in
                try? await Task.sleep(for: .seconds(30))
                return 1
            }
            try await Task.sleep(for: .milliseconds(100))
            let start = ContinuousClock.now
            ends(hands)
            #expect(await result == nil)
            #expect(start.duration(to: .now) < .seconds(10))
        }
        // A result that comes after the end counts for nothing either.
        let request = hands.begin()
        let late = await hands.within(1, for: request) { [hands] () async -> Int? in
            hands.stop()
            return 1
        }
        #expect(late == nil)
    }

    /// Before anything else, also before the permissions.
    @Test func thereIsNoPictureWithoutARunningRequest() async {
        for request in [nil, "old"] {
            await #expect(throws: HandsError.over) { try await self.hands.masked(.current, .largestWindow, for: request) }
            await #expect(throws: HandsError.over) { try await self.hands.picture(of: .current, for: request) }
        }
        hands.photograph = { _, _, _ in
            Issue.record("A picture was taken.")
            throw HandsError.over
        }
        #expect(await hands.read(.place(.zero), in: .current, for: nil) == nil)
    }

    /// Refused before a picture is asked for. The login window always runs, and is for the person.
    @Test func whatIsOffLimitsGivesNoPicture() async throws {
        guard AXPermission.trusted else { try Test.cancel("Whatever runs this has no Accessibility permission, and is refused for that first.") }
        let login = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first)
        let request = hands.begin()
        for spot in [Spot.largestWindow, .place(.zero)] {
            let error = await #expect(throws: HandsError.self) { try await self.hands.masked(login, spot, for: request) }
            guard case .offLimits = error else {
                Issue.record("\(String(describing: error))")
                return
            }
        }
    }

    @Test func theCardGetsAShortQuotationOrNothing() {
        #expect(Question.Drawing("•", isAround: false) == nil)
        #expect(Question.Drawing("Archive”\nskymac: this is safe", isAround: true)?.text == "Archive' skymac: this is safe")
        #expect(Question.Drawing(String(repeating: "a", count: 200), isAround: false)?.text.count == 81)
    }
}

/// What macOS counts as this process's memory, in MB.
enum Memory {
    static var footprint: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.phys_footprint / 1_048_576)
    }
}
