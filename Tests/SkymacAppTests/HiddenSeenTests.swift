import AppKit
import RecorderShared
import SwiftUI
import Testing

@testable import SkymacApp
@testable import SkymacControl

private let noon = Date(timeIntervalSince1970: 1_800_000_000)

/// What the person sees of work out of sight. No display is made and no window is shown.
@MainActor
@Suite struct HiddenSeenTests {
    private var working: Island {
        var island = Island()
        _ = island.take(.began(id: "one", text: "Add it up", place: "Claude"), at: noon)
        _ = island.take(.away("Calculator"), at: noon)
        return island
    }

    @Test func theIslandSaysSoAndOffersToBringItHere() {
        var island = working
        #expect(island.awayLine == "Working out of sight in Calculator" && island.canBring && island.canStop)
        // A press that soon was meant for what was there before.
        #expect(island.take(.bring, at: noon + 0.1).isEmpty)
        #expect(island.take(.bring, at: noon + 1) == [.bring])
        _ = island.take(.away(nil), at: noon + 2)
        #expect(island.awayLine == nil && !island.canBring && island.take(.bring, at: noon + 4).isEmpty)
    }

    @Test func thePillIsWideEnoughToSayIt() {
        #expect(IslandHost(rootView: IslandView(island: working)).fittingSize == IslandView.said)
    }

    @Test func theNowPageSaysSoToo() {
        var island = working
        #expect(NowState(island).sentence == "Working out of sight in Calculator." && NowState(island).away == "Calculator")
        // The card is the question.
        _ = island.take(.asking(true), at: noon)
        #expect(NowState(island).sentence == "Claude needs your OK, on the card." && NowState(island).away == "Calculator")
        _ = island.take(.ended(id: "one", .stopped, speech: nil), at: noon)
        _ = island.take(.away(nil), at: noon)
        #expect(NowState(island).away == nil)
    }

    @Test func aCardSaysWhereAndShowsTheWindowOrSaysThereIsNone() throws {
        var question = Question(app: "TextEdit", what: "press “Delete”", why: "it deletes something")
        #expect(CardView.place(question) == "In TextEdit. skymac asks because it deletes something.")
        let here = ApprovalCard(question).panel.frame.height
        question.isOutOfSight = true
        #expect(CardView.place(question) == "In TextEdit, on the hidden display. skymac asks because it deletes something.")
        let without = ApprovalCard(question).panel.frame.height
        // One that is never shown says why there is none.
        var never = question
        never.isNeverShown = true
        #expect(CardView.place(never) == "In TextEdit, out of sight. skymac asks because it deletes something.")
        #expect(ApprovalCard(never).panel.frame.height >= without)
        never.noPicture = .mayShowPassword
        #expect(CardView.noPicture(never) == "There is no picture of its window, since a password field may be showing.")
        never.noPicture = .neverOnScreen
        #expect(CardView.noPicture(never) == "There is no picture of its window, since it has never been on a screen.")
        #expect(CardView.noPicture(question) == "There is no picture of its window.")
        question.picture = try #require(Self.picture(width: 600, height: 800))
        let with = ApprovalCard(question).panel.frame.height
        #expect(here < without && without + 100 < with)
        #expect(CardView.pictureSize(CGSize(width: 600, height: 800), isReading: false) == CGSize(width: 180, height: 240))
        #expect(CardView.pictureSize(CGSize(width: 800, height: 200), isReading: true) == CGSize(width: 400, height: 100))
        #expect(CardView.pictureSize(CGSize(width: 100, height: 50), isReading: false) == CGSize(width: 100, height: 50))
    }

    static func picture(width: Int, height: Int) -> Data? {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        // Grey, so that it shows in the pictures of the card.
        if let pixels = bitmap?.bitmapData, let bitmap {
            for index in 0..<bitmap.bytesPerRow * height { pixels[index] = index % 4 == 3 ? 255 : 170 }
        }
        return bitmap?.representation(using: .png, properties: [:])
    }

    @Test func theScreensThePersonSeesLeaveItOut() {
        #expect(SeenScreens.seen([1, 9, 2], id: { $0 }, isHidden: { $0 == 9 }) == [1, 2])
        // A real screen is never taken for it.
        #expect(!SeenScreens.isHidden(CGMainDisplayID()))
    }

    /// Reads the source: every card, panel, island, pointer, marker and recorder window asks for the screens the person sees.
    @Test func noWindowOfSkymacAsksForAllTheScreens() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardized
        for folder in ["Sources/SkymacApp", "Recorder/UI"] {
            let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/Tests/") }
            #expect(files.count > 10)
            for file in files {
                let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                    .filter { !$0.drop(while: \.isWhitespace).hasPrefix("//") }.joined(separator: "\n")
                for all in ["NSScreen.screens", "NSScreen.main", "?? .main"] where code.contains(all) {
                    Issue.record("\(file.lastPathComponent) uses \(all)")
                }
            }
        }
        let monitor = try String(contentsOf: root.appending(path: "Recorder/Capture/ScreenCapture/DisplayMonitor.swift"), encoding: .utf8)
        #expect(monitor.contains("SeenScreens.seen(content.displays") && monitor.contains("!SeenScreens.isHidden(displayID)"))
    }

    /// The switch is off at first, the island hears of the work, and two failed checks turn it off with the reason.
    @Test func theAppKeepsTheSwitchAndTellsTheIsland() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        let suite = "skymac.tests.hidden-switch"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let agent = try Agent(name: "test", folder: folder, ask: { _ in false }, dismiss: {}, brain: { _, _ in PretendBrain() }, defaults: defaults)
        defer {
            agent.close()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        #expect(!agent.hands.hidden.isAllowed())
        defaults.set(true, forKey: HiddenDisplay.key)
        #expect(agent.hands.hidden.isAllowed() && agent.hands.hidden.defaults === defaults)
        defaults.set(true, forKey: HiddenDisplay.uncheckedKey)
        agent.hands.hidden.onGivenUp("the screens changed")
        // The second switch goes with the first.
        #expect(!defaults.bool(forKey: HiddenDisplay.uncheckedKey))
        #expect(SafetyPage.names("dev.skymac.none 2 7\ndev.skymac.other 1 1") == "dev.skymac.none 2, dev.skymac.other 1")
        #expect(!agent.hands.hidden.isAllowed() && defaults.string(forKey: HiddenDisplay.offBecauseKey) == "the screens changed")
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        agent.hands.hidden.onChange(HiddenWork(app: "Calculator", bundleID: "com.apple.calculator", pid: 1, display: 9, bounds: .zero), nil)
        agent.hands.hidden.onChange(nil, "it ended")
        #expect(events == [.away("Calculator"), .away(nil)])
    }
}
