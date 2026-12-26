import Foundation
import SkymacCore
import Testing

@testable import SkymacControl

/// Finding what the person named. Nothing here acts or needs a permission.
@MainActor
@Suite struct NamedTests {
    private func control(_ id: String, _ role: String, _ names: String..., isEnabled: Bool = true) -> Reading.Control {
        Reading.Control(id: id, line: 0, role: role, isActionable: role != "AXStaticText", names: names, value: nil, frame: .zero, isEnabled: isEnabled)
    }

    @Test func onlyOneEnabledControlWithTheWholeName() {
        let reply = control("e1", "AXButton", "Reply"), all = control("e2", "AXButton", "Reply All"), text = control("e3", "AXStaticText", "Reply")
        #expect(Hands.only("reply", nil, among: [reply, all, text]) == "e1")
        #expect(Hands.only("Reply  all", nil, among: [reply, all]) == "e2")
        #expect(Hands.only("Repl", nil, among: [reply, all]) == nil && Hands.only("All", nil, among: [reply, all]) == nil)
        #expect(Hands.only("Reply", nil, among: []) == nil && Hands.only("Reply", nil, among: [text]) == nil)
        // Two, of which one may be switched off.
        #expect(Hands.only("Reply", nil, among: [reply, control("e4", "AXButton", "Reply")]) == nil)
        #expect(Hands.only("Reply", nil, among: [reply, control("e4", "AXButton", "Reply", isEnabled: false)]) == "e1")
        #expect(Hands.only("Reply", nil, among: [control("e4", "AXButton", "Reply", isEnabled: false)]) == nil)
        // Another that is only called so in its help.
        #expect(Hands.only("Reply", nil, among: [reply, control("e4", "AXButton", "Go", "Reply")]) == nil)
        // The same one, found twice.
        #expect(Hands.only("Reply", nil, among: [reply, reply]) == "e1")
        #expect(Hands.only("Save As", nil, among: [control("e5", "AXMenuItem", "Save As…")]) == "e5")
    }

    /// A second one could be in the part that was not read.
    @Test func aWindowThatWasNotReadToItsEndNamesNothing() {
        var whole = Reading(lines: [])
        whole.controls = [control("e1", "AXButton", "Reply")]
        #expect(Hands.only("Reply", nil, in: whole) == "e1")
        for part in [\Reading.isCut, \.isLate, \.isPageMissing, \.hasUnread] {
            var reading = whole
            reading[keyPath: part] = true
            #expect(Hands.only("Reply", nil, in: reading) == nil, "\(part)")
        }
    }

    @Test func aRowOrAFieldCouldBeMeantToo() {
        let button = control("e1", "AXButton", "Drafts"), row = control("e2", "AXRow", "Drafts"), link = control("e3", "AXLink", "Drafts")
        #expect(Hands.only("Drafts", nil, among: [button, row]) == nil && Hands.only("Drafts", nil, among: [row]) == nil)
        #expect(Hands.only("Search", nil, among: [control("e4", "AXSearchField", "Search")]) == nil)
        // They said what it is.
        #expect(Hands.only("Drafts", .button, among: [button, row, link]) == "e1" && Hands.only("Drafts", .link, among: [button, row, link]) == "e3")
        #expect(Hands.only("Drafts", .link, among: [button, row]) == nil)
    }

    @Test func aPersonHearsNoAdviceForABrain() {
        #expect(StepResult.done("press “Reply”").forPerson == nil)
        for (why, says) in [
            ("the person did not approve: press “Send”. Do not try another way. Tell them what is left.", "You did not approve: press “Send”."),
            ("not allowed: password managers are off limits. Do not try another way.", "Not allowed: password managers are off limits."),
            ("the person is using that app. Wait a little, then look again.", "You are using that app."),
            ("it did not work (open_failed). Look again, or try another control.", "It did not work."), ("that control is disabled.", "That control is disabled."),
        ] { #expect(StepResult.failed(why).forPerson == says) }
        for error in [HandsError.needsAccessibility, .gone, .noFocus, .notAField, .offScreen, .unknown("e1"), .offLimits("System Settings is for the person")] {
            let text = StepResult.failed(error.localizedDescription).forPerson ?? ""
            #expect(text.hasSuffix(".") && !text.contains("Look again") && !text.contains("Ask the person"), "\(text)")
        }
    }

    // MARK: Installed apps

    /// Bundles with nothing in them but a name, in folders of their own.
    @Test func readsTheNamesOfApps() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        func make(_ path: String, _ id: String, _ name: String? = nil) throws {
            let contents = folder.appending(path: path + "/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var about = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            about["CFBundleDisplayName"] = name
            try PropertyListSerialization.data(fromPropertyList: about, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        }
        try make("a/Tents.app", "test.tents")
        try make("a/VoiceNotes.app", "test.voice", "Voice Notes Pro")
        try make("b/tents.app", "test.other")
        try make("b/Vault.app", "com.1password.1password")
        try make("b/Folder", "test.folder")
        let apps = InstalledApps.read(["a", "b", "nowhere"].map { folder.appending(path: $0).path })
        #expect(apps.map(\.file).sorted() == ["Finder", "Tents.app", "VoiceNotes.app"])
        #expect(QuickRules.read("Open Tents", apps: apps) == .open(try #require(apps.first { $0.file == "Tents.app" }), isSwitch: false))
        for said in ["Open Voice Notes Pro", "Open voice notes"] { #expect(QuickRules.read(said, apps: apps) == .open(try #require(apps.first { $0.file == "VoiceNotes.app" }), isSwitch: false)) }
        #expect(QuickRules.read("Open Vault", apps: apps) == nil)
    }

    /// Nothing is opened. The name that a rule passes on has to mean that app, and not a folder such as Music.
    @Test func theirNamesMeanTheSameToHands() {
        let start = ContinuousClock.now
        let apps = InstalledApps.read()
        print("\(apps.count) installed apps read in \(start.duration(to: .now))")
        let hands = Hands(log: ActionLog(nil)) { _ in false }
        #expect(apps.count > 20)
        for app in apps { #expect(hands.place(app.file) == app.file.replacing(/\.app$/, with: "")) }
        #expect(QuickRules.read("Open Finder", apps: apps) == .open(AppName(file: "Finder"), isSwitch: false))
        #expect(!apps.contains { $0.file == "System Settings.app" || $0.file == "Passwords.app" })
    }
}
