import AppKit
import SwiftUI
import Testing

@testable import SkymacApp
@testable import SkymacControl
@testable import SkymacModel

/// The owner's models beside the app, with pretended ones and an invented window. Nothing here reads the screen or acts.
@MainActor
@Suite(.serialized) final class ModelsTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "sk-\(UUID().uuidString.prefix(8))")
    private let hub: ModelHub
    private let models: Models
    private let hands = Hands(log: ActionLog(nil)) { _ in false }

    init() {
        hub = ModelHub(folder: folder, timing: Timing(refusal: 0.05))
        models = Models(hub)
    }

    deinit {
        hub.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    /// A window with words that must not turn up where they do not belong.
    private var reading: Reading {
        func control(_ id: String, _ role: String, _ name: String, value: String? = nil, y: Double, isEnabled: Bool = true) -> Reading.Control {
            Reading.Control(
                id: id, line: 0, role: role, isActionable: role != "AXStaticText", names: [name], value: value,
                frame: CGRect(x: 110, y: y, width: 100, height: 20), isEnabled: isEnabled)
        }
        var reading = Reading(lines: [])
        (reading.window, reading.title) = (CGRect(x: 100, y: 100, width: 1000, height: 800), "Zebra inbox")
        reading.controls = [
            control("e1", "AXButton", "Walrus reply", y: 140), control("e2", "AXButton", "Walrus archive", y: 180),
            // A reading never has this value. It is not sent even if it had.
            control("e3", "AXSecureTextField", "Walrus password", value: "hunter2-secret", y: 220),
            control("e4", "AXButton", "Walrus off", y: 260, isEnabled: false), control("e5", "AXStaticText", "Walrus text", y: 300),
        ]
        return reading
    }

    private let goal = "tidy the giraffe away"
    private var compared: String { (try? String(contentsOf: folder.appending(path: "models/compared.jsonl"), encoding: .utf8)) ?? "" }

    @Test func aPickIsTheControlAndNoPasswordIsSent() async throws {
        let model = try await PretendModel.connected(to: hub) { _ in ["pick": "e2"] }
        // Agreed to is not yet used.
        #expect(await models.pick(goal, in: reading, app: "Post", hands) == nil)
        #expect(model.messages("open").isEmpty)
        try hub.set(.use, for: .choose, of: "mine")
        let picked = try #require(await models.pick(goal, in: reading, app: "Post", hands))
        #expect(picked.model == "mine" && picked.control.id == "e2")
        let screen = try #require(model.messages("observe").first)
        // Only what a press fits and is enabled, and "none".
        #expect(screen["options"] as? [String] == ["e1", "e2", "none"])
        let elements = try #require(screen["elements"] as? [[String: Any]])
        let password = try #require(elements.first { $0["id"] as? String == "e3" })
        #expect(password["role"] as? String == "password field" && password["value"] == nil && password["frame"] != nil)
        #expect(!model.received.joined().contains("hunter2"))
        #expect((elements[0]["frame"] as? [Double])?.first == 0.01)
        #expect(screen["picture"] == nil)
    }

    @Test(arguments: ["none", "e3", "e4"]) func whatIsNoPickIsForClaude(answer: String) async throws {
        _ = try await PretendModel.connected(to: hub) { _ in ["pick": answer] }
        try hub.set(.use, for: .choose, of: "mine")
        #expect(await models.pick(goal, in: reading, app: "Post", hands) == nil)
    }

    @Test func aReadingThatIsNotWholeAsksNobody() async throws {
        let model = try await PretendModel.connected(to: hub) { _ in ["pick": "e2"] }
        try hub.set(.use, for: .choose, of: "mine")
        for part in [\Reading.isCut, \.isLate, \.isPageMissing, \.hasUnread] {
            var reading = reading
            reading[keyPath: part] = true
            #expect(await models.pick(goal, in: reading, app: "Post", hands) == nil)
        }
        #expect(model.messages("open").isEmpty)
        // Not connected.
        model.hangUp()
        try await PretendModel.wait { self.hub.model(using: .choose) == nil }
        #expect(await models.pick(goal, in: reading, app: "Post", hands) == nil)
    }

    @Test func moreControlsThanAScreenHoldsAskNobody() async throws {
        let model = try await PretendModel.connected(to: hub) { _ in ["pick": "e2"] }
        try hub.set(.use, for: .choose, of: "mine")
        var reading = reading
        let one = reading.controls[0]
        reading.controls += (0..<396).map { n in
            Reading.Control(id: "x\(n)", line: 0, role: one.role, isActionable: true, names: one.names, value: nil, frame: one.frame)
        }
        #expect(reading.controls.count == 401)
        #expect(await models.pick(goal, in: reading, app: "Post", hands) == nil)
        #expect(model.messages("open").isEmpty)
    }

    @Test func aPasswordThatIsShownIsNotSentEither() throws {
        var reading = reading
        reading.controls = [
            Reading.Control(id: "e1", line: 0, role: "AXTextField", isActionable: true, names: ["Password"], value: "hunter2-secret", frame: CGRect(x: 110, y: 140, width: 100, height: 20)),
            Reading.Control(id: "e2", line: 0, role: "AXTextField", isActionable: true, names: ["Subject"], value: "lunch", frame: CGRect(x: 110, y: 180, width: 100, height: 20)),
        ]
        let screen = try #require(Models.screen(reading, app: "Post", options: false))
        #expect(screen.elements.map(\.value) == [nil, "lunch"])
    }

    /// A changed card waits for a yes, and what was agreed to before can still be turned off.
    @Test func whileAChangedCardWaitsTheJobsCanStillBeSet() {
        let card = ModelCard(id: "mine", jobs: [.choose], senses: [.elements])
        let info = ModelHub.Info(id: "mine", state: .wantsIn, card: card, settings: [.choose: .use], file: URL(filePath: "/tmp/mine.json"))
        let host = NSHostingView(rootView: ModelsPage(models: [info]).frame(width: 760, height: 900))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSSegmentedControl? { view as? NSSegmentedControl ?? view.subviews.lazy.compactMap(find).first }
        #expect(find(host) != nil)
    }

    @Test func theTalliesFollowWhatIsRecordedAndRemoved() throws {
        try hub.add("mine")
        func record(same: Bool) { hub.record(Comparison(model: "mine", job: .choose, theirs: "press", ours: "press", same: same, seconds: 1)) }
        record(same: true)
        #expect(hub.comparisons()["mine"]?[.choose] == Tally(same: 1, of: 1))
        record(same: false)
        #expect(hub.comparisons()["mine"]?[.choose] == Tally(same: 1, of: 2))
        try hub.remove("mine")
        try hub.add("mine")
        #expect(hub.comparisons()["mine"] == nil)
    }

    @Test func aModelThatSaysNothingIsNotWaitedForLong() async throws {
        let model = try await PretendModel.connected(to: hub)
        try hub.set(.use, for: .choose, of: "mine")
        let start = ContinuousClock.now
        #expect(await models.pick(goal, in: reading, app: "Post", hands) == nil)
        #expect(start.duration(to: .now) < .seconds(8))
        try await PretendModel.wait { model.closes == ["time_limit"] }
    }

    @Test(arguments: [(ModelHub.CloseReason.stopped, "stopped"), (.cancelled, "cancelled")])
    func stopAndANewerRequestCloseTheSessionAtOnce(reason: ModelHub.CloseReason, says: String) async throws {
        let model = try await PretendModel.connected(to: hub)
        try hub.set(.use, for: .choose, of: "mine")
        let asked = Task { await models.pick(goal, in: reading, app: "Post", hands) }
        try await PretendModel.wait { !model.messages("observe").isEmpty }
        let start = ContinuousClock.now
        models.halt(reason)
        #expect(await asked.value == nil)
        #expect(start.duration(to: .now) < .seconds(1))
        try await PretendModel.wait { model.closes == [says] }
    }

    @Test func comparingNeitherWaitsNorActs() async throws {
        let model = try await PretendModel.connected(to: hub) { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return ["pick": "e2"]
        }
        let start = ContinuousClock.now
        models.compare(goal, in: reading, app: "Post", ruled: "e2", hands)
        #expect(start.duration(to: .now) < .milliseconds(100) && compared.isEmpty)
        // The request is done long before the model is.
        models.done()
        try await PretendModel.wait { self.hub.comparisons()["mine"]?[.choose] == Tally(same: 1, of: 1) }
        models.compare(goal, in: reading, app: "Post", ruled: "e1", hands)
        try await PretendModel.wait { self.hub.comparisons()["mine"]?[.choose] == Tally(same: 1, of: 2) }
        // One that is stopped is not counted against it.
        models.compare(goal, in: reading, app: "Post", ruled: "e1", hands)
        try await PretendModel.wait { model.messages("observe").count == 3 }
        models.halt(.stopped)
        try await PretendModel.wait { model.closes.last == "stopped" }
        try await Task.sleep(for: .milliseconds(400))
        #expect(hub.comparisons()["mine"]?[.choose]?.of == 2)
        nothingFromTheScreen()
    }

    private func nothingFromTheScreen() {
        for word in ["Walrus", "Zebra", "giraffe", "Post", "e1", "e2", "hunter2", "otter"] { #expect(!compared.contains(word), "\(word)") }
        let mode = try? FileManager.default.attributesOfItem(atPath: folder.appending(path: "models/compared.jsonl").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aPlanIsOnlyComparedWithClaude() async throws {
        let model = try await PretendModel.connected(to: hub, jobs: ["plan"]) { _ in ["propose": ["press": "e2"]] }
        #expect(throws: ModelError.notOffered) { try hub.set(.use, for: .plan, of: "mine") }
        #expect(hub.model(using: .plan) == nil)
        // Outside a request nothing is sent.
        models.saw(reading, app: "Post", hands)
        #expect(model.messages("open").isEmpty)
        models.began(goal)
        for (screen, step) in [Step.press(id: "e2"), .press(id: "e1"), .type("otter words", id: "e1", replacing: false)].enumerated() {
            models.saw(reading, app: "Post", hands)
            try await PretendModel.wait { model.messages("observe").count == screen + 1 }
            try await Task.sleep(for: .milliseconds(100))
            models.claude(step)
        }
        try await PretendModel.wait { self.hub.comparisons()["mine"]?[.plan] == Tally(same: 1, of: 3) }
        #expect(model.messages("open").count == 1 && model.messages("open")[0]["goal"] as? String == goal)
        #expect(model.messages("observe").allSatisfy { $0["options"] == nil })
        // Each step that it proposed was not made, and it hears so.
        #expect(model.messages("observe").dropFirst().allSatisfy { (($0["results"] as? [[String: Any]])?.first?["result"] as? String) == "skipped" })
        models.done()
        try await PretendModel.wait { model.closes == ["finished"] }
        nothingFromTheScreen()
    }

    /// Through the agent, as Stop, a newer request and the end of one reach it.
    @Test func theAgentEndsPlanSessions() async throws {
        let stage = try Stage(models: hub)
        let models = try #require(stage.agent.models)
        let model = try await PretendModel.connected(to: hub, jobs: ["plan"])
        func look(_ request: String) async throws {
            _ = try await stage.ask(request, speaking: false)
            let count = model.messages("open").count
            models.saw(reading, app: "Post", stage.agent.hands)
            try await stage.until { model.messages("open").count == count + 1 }
        }
        try await look("Sort my mail")
        try await look("Sort my other mail")
        try await stage.until { model.closes == ["cancelled"] }
        stage.agent.stop()
        try await stage.until { model.closes == ["cancelled", "stopped"] }
        try await look("Sort the rest")
        stage.brain.finish("Done.")
        try await stage.until { model.closes == ["cancelled", "stopped", "finished"] }
    }

    @Test func aModelThatMayHaveHeardOfTheHistoryIsJudgedSo() async throws {
        _ = try await PretendModel.connected(to: hub) { _ in ["pick": "e2"] }
        try hub.set(.use, for: .choose, of: "mine")
        _ = await models.pick(goal, in: reading, app: "Post", hands)
        #expect(!hands.knowsHistory)
        // Read while its session is open.
        models.began(goal)
        models.saw(reading, app: "Post", hands)
        models.historyWasRead()
        #expect(models.hasSeenHistory("mine"))
        hands.knowsHistory = false
        _ = await models.pick(goal, in: reading, app: "Post", hands)
        #expect(hands.knowsHistory)
    }

    @Test func comparingSaysWhetherTheStepsAreAlike() {
        let window = CGRect(x: 100, y: 100, width: 1000, height: 800)
        #expect(Models.compared(.click(CGPoint(x: 600, y: 500)), .click(x: 0.5, y: 0.5), window: window) == ("click", true))
        #expect(Models.compared(.click(CGPoint(x: 100, y: 100)), .click(x: 0.5, y: 0.5), window: window) == ("click", false))
        #expect(Models.compared(.keys(["cmd", "T"]), .keys(["cmd", "t"]), window: window) == ("keys", true))
        #expect(Models.compared(.press(id: "e1"), .done("there"), window: window) == ("press", false))
    }

    /// A press by Accessibility and a click that a program made do not agree.
    @Test func agreeingNeedsARealClick() async throws {
        var agreed = 0
        let info = ModelHub.Info(
            id: "mine", state: .wantsIn, card: ModelCard(id: "mine", jobs: [.choose], senses: [.elements]), settings: [:], file: URL(filePath: "/tmp/mine.json"))
        let page = ModelsPage(models: [info], agree: { _, _ in agreed += 1 })
        let host = NSHostingView(rootView: page.frame(width: 760, height: 900))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Past the moment in which no click counts yet.
        try await Task.sleep(for: .milliseconds(800))
        func find(_ view: NSView) -> RealButtonView? { view as? RealButtonView ?? view.subviews.lazy.compactMap(find).first }
        let button = try #require(find(host))
        #expect(!button.accessibilityPerformPress())
        let middle = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: middle, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            type == .leftMouseDown ? button.mouseDown(with: event) : button.mouseUp(with: event)
        }
        #expect(agreed == 0)
    }

    @Test func theCommandQuotesThePathAndHoldsNoKey() throws {
        let file = try hub.add("mine")
        #expect(ModelsPage.command(URL(filePath: "/a/it's here/mine.json")).hasPrefix("SKYMAC_MODEL='/a/it'\\''s here/mine.json' "))
        let key = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["key"] as? String)
        #expect(!ModelsPage.command(file).contains(key) && !"\(hub.models())".contains(key))
    }

    @Test func resetAllStopsUsingThemAndDeleteAllDataRemovesThem() async throws {
        _ = try await PretendModel.connected(to: hub) { _ in ["pick": "e2"] }
        try hub.set(.use, for: .choose, of: "mine")
        hub.stopUsing()
        #expect(hub.model(using: .choose) == nil && hub.models(comparing: .choose) == ["mine"])
        models.compare(goal, in: reading, app: "Post", ruled: "e2", hands)
        try await PretendModel.wait { !self.compared.isEmpty }
        hub.deleteEverything()
        #expect(hub.models().isEmpty)
        for name in ["models", "models.sock"] { #expect(!FileManager.default.fileExists(atPath: folder.appending(path: name).path)) }
    }
}
