import AppKit
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

/// Apps that are worked in without ever being shown, against the pretended Mac. No app is started.
@MainActor
@Suite final class NeverShownTests {
    private let mac = PretendScreens()
    private let hidden: HiddenDisplay
    private let suite = "skymac-never-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let folder = FileManager.default.temporaryDirectory.appending(path: "never-\(UUID().uuidString)")
    private var changes: [String] = []
    private static let id = "com.apple.Dictionary"

    init() {
        defaults = UserDefaults(suiteName: suite)!
        hidden = HiddenDisplay(system: mac)
        hidden.isAllowed = { true }
        hidden.settle = .zero
        hidden.defaults = defaults
        hidden.noteURL = folder.appending(path: "hidden.json")
        hidden.onChange = { [weak self] work, why in self?.changes.append(work?.app ?? why ?? "") }
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// An app that is only its Info.plist.
    private func bundle(_ id: String, version: String = "1", uses: String? = nil, inside: String = "Contents") throws -> URL {
        let url = folder.appending(path: "\(id).app")
        try FileManager.default.createDirectory(at: url.appending(path: inside), withIntermediateDirectories: true)
        var info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": "7"]
        if let uses { info[uses] = "to see" }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "\(inside)/Info.plist"))
        return url
    }

    private func start(_ id: String = id, version: String = "1") async throws {
        _ = try await hidden.start(name: "Dictionary", app: try bundle(id, version: version), bundleID: id, goesOn: { true })
    }

    private func refusal(_ id: String = id, version: String = "1") async -> String? {
        do {
            try await start(id, version: version)
            return nil
        } catch { return (error as? HiddenRefusal)?.why }
    }

    private var list: String { defaults.string(forKey: HiddenDisplay.cameIntoSightKey) ?? "" }

    /// As the app is after skymac started it and ended: running, hidden, with nothing shown.
    private func again() {
        mac.running = [Self.id]
        (mac.done, mac.sheet, mac.isAppHidden, mac.personTurned, mac.frontmost) = ([], nil, true, false, nil)
    }

    @Test func itIsStartedHiddenAndNeverShown() async throws {
        try await start()
        #expect(mac.done == ["unseen", "open"])
        #expect(hidden.work?.app == "Dictionary" && hidden.work?.display == nil && hidden.work?.bounds == nil)
        #expect(hidden.serial == nil && hidden.isUp && hidden.isNeverShown && !mac.isDisplayHeld)
        // It gets its main window while it is hidden, and there is nothing to bring home after a crash.
        #expect(mac.mainsHidden == [mac.pid] && mac.mains.isEmpty && !FileManager.default.fileExists(atPath: hidden.noteURL!.path))
    }

    /// Screens that changed or are mirrored do not matter, and the pointer is left alone.
    @Test func screensAndThePointerDoNotMatter() async throws {
        mac.real[0].isMirrored = true
        try await start()
        mac.mainDisplay = 9
        mac.real.append(HiddenScreen(id: 2, bounds: CGRect(x: -900, y: 0, width: 900, height: 900)))
        mac.pointer = CGPoint(x: 1600, y: 1000)
        mac.then?(.changed)
        mac.then?(.pointer)
        #expect(hidden.work != nil && !mac.done.contains("warp"))
    }

    @Test func oneWithoutAWindowIsAllowed() async throws {
        mac.appWindows = []
        try await start()
        #expect(hidden.work != nil && mac.done == ["unseen", "open"])
    }

    @Test func theRefusalsAtTheStart() async {
        hidden.isAllowed = { false }
        #expect(await refusal()?.contains("switched off") == true)
        hidden.isAllowed = { true }
        mac.pressure = 2
        #expect(await refusal()?.contains("memory") == true)
        mac.pressure = 1
        hidden.hasPlace = { false }
        #expect(await refusal()?.contains("no free place") == true)
        hidden.hasPlace = { true }
        mac.running = [Self.id]
        #expect(await refusal()?.contains("running already") == true)
        #expect(mac.done.isEmpty)
        mac.running = []
        mac.theirs = true
        #expect(await refusal()?.contains("a document of the person's") == true)
        #expect(!mac.done.contains("unhide") && mac.isAppHidden)
    }

    @Test func itsOwnAppIsWorkedInAgain() async throws {
        try await start()
        hidden.end()
        again()
        // What skymac left there is not taken for a document of the person's.
        mac.theirs = true
        try await start()
        #expect(hidden.work?.pid == mac.pid && !mac.done.contains("open"))
    }

    @Test func itIsNotAgainOnceItWasShownOrIsAnotherProcess() async throws {
        let changes: [(String, (PretendScreens) -> Void)] = [
            ("no longer hidden", { $0.isAppHidden = false }),
            ("something shows", { $0.sheet = CGRect(x: 5, y: 5, width: 50, height: 50) }),
            ("another process", { $0.started! += 5 }),
            ("unhidden or forward in between", { $0.showing[$0.pid]?() }),
        ]
        for (what, change) in changes {
            (mac.running, mac.sheet, mac.isAppHidden, mac.done) = ([], nil, true, [])
            try await start()
            hidden.end()
            again()
            change(mac)
            #expect(await refusal()?.contains("running already") == true, Comment(rawValue: what))
            #expect(mac.done.isEmpty, Comment(rawValue: what))
        }
    }

    @Test func everyEndingLeavesItHiddenAndRunning() async throws {
        let endings: [(String, (PretendScreens, HiddenDisplay) -> Void)] = [
            ("the request ends", { _, hidden in hidden.end() }),
            ("lock or sleep", { mac, _ in mac.then?(.gone("locked")) }),
            ("memory", { mac, hidden in
                mac.pressure = 4
                hidden.sweep()
            }),
            ("memory, heard of", { mac, _ in mac.then?(.short) }),
            ("switched off", { _, hidden in hidden.switchedOff() }),
            ("the app quit", { mac, hidden in
                mac.started = nil
                hidden.sweep()
            }),
            ("a window was minimised", { mac, hidden in
                mac.appWindows[0].isMinimized = true
                hidden.sweep()
            }),
        ]
        for (what, end) in endings {
            (mac.pressure, mac.running, mac.done, mac.isAppHidden, mac.appWindows) = (1, [], [], true, [.init(PretendScreens.first)])
            try await start()
            end(mac, hidden)
            #expect(hidden.work == nil && !hidden.isUp && mac.then == nil && mac.isAppHidden, Comment(rawValue: what))
            #expect(!mac.done.contains("unhide") && !mac.done.contains("forward") && !mac.done.contains("display gone"), Comment(rawValue: what))
            #expect(mac.appWindows[0].frame == PretendScreens.first && list.isEmpty, Comment(rawValue: what))
        }
    }

    @Test func aWindowThatShowsEndsItAndThatVersionIsNotUsedAgain() async throws {
        let ways: [(String, () -> Void)] = [
            ("at the timer", { [mac] in mac.then?(.pointer) }),
            ("at a change", { [mac] in mac.then?(.changed) }),
            ("before or after a step", { [hidden] in hidden.sweep() }),
        ]
        for (what, look) in ways {
            defaults.removeObject(forKey: HiddenDisplay.cameIntoSightKey)
            (mac.running, mac.sheet, mac.done) = ([], nil, [])
            try await start()
            mac.sheet = CGRect(x: 5, y: 5, width: 50, height: 50)
            // A click elsewhere is not turning to it.
            mac.personTurned = true
            look()
            #expect(hidden.work == nil && mac.done.contains("hide") && !mac.done.contains("unhide"), Comment(rawValue: what))
            #expect(hidden.ended[mac.pid] == "a window of Dictionary came into sight", Comment(rawValue: what))
            #expect(list == "com.apple.Dictionary 1 7", Comment(rawValue: what))
            (mac.sheet, mac.personTurned) = (nil, false)
        }
        #expect(await refusal()?.contains("came into sight") == true)
        // Another version is.
        #expect(await refusal(version: "2") == nil)
    }

    @Test func oneThatIsNoLongerHiddenEndsTheSameWay() async throws {
        try await start()
        mac.isAppHidden = false
        hidden.sweep()
        #expect(hidden.work == nil && mac.isAppHidden && !list.isEmpty)
    }

    @Test func oneThatShowsAsItStartsIsRefusedAtOnce() async {
        mac.startsHidden = false
        #expect(await refusal() == "a window of Dictionary came into sight")
        #expect(mac.isAppHidden && !mac.done.contains("unhide") && !list.isEmpty)
    }

    @Test func whenThePersonTurnsToItItIsTheirs() async throws {
        for way in ["activated", "seen at the timer"] {
            again()
            mac.running = []
            try await start()
            (mac.personTurned, mac.frontmost, mac.isAppHidden, mac.done) = (true, mac.pid, false, [])
            if way == "activated" { mac.then?(.activated(mac.pid)) } else { mac.then?(.pointer) }
            #expect(mac.done.isEmpty && !mac.isAppHidden && hidden.work == nil && list.isEmpty)
            #expect(changes.last == "the person turned to the app")
            again()
            #expect(await refusal()?.contains("running already") == true)
        }
    }

    @Test func inDoubtItIsHiddenAndNotUsedAgain() async throws {
        for turned in [false, true] {
            defaults.removeObject(forKey: HiddenDisplay.cameIntoSightKey)
            again()
            mac.running = []
            try await start()
            (mac.personTurned, mac.isAppHidden) = (turned, false)
            // With a click it was during a step of skymac's own.
            hidden.isStepping = turned
            mac.then?(.activated(mac.pid))
            #expect(mac.isAppHidden && hidden.work == nil && !list.isEmpty)
            hidden.isStepping = false
        }
    }

    @Test func anotherAppThatComesForwardByItselfEndsIt() async throws {
        hidden.settle = .seconds(60)
        try await start()
        mac.then?(.activated(77))
        #expect(hidden.work == nil && hidden.ended[mac.pid] == "another app came forward" && list.isEmpty)
        again()
        hidden.settle = .zero
        try await start()
        mac.then?(.activated(77))
        #expect(hidden.work != nil)
    }

    @Test func bringItHereAloneShowsIt() async throws {
        try await start()
        mac.done = []
        hidden.bringHere()
        #expect(mac.done == ["hide", "unhide", "forward"] && list.isEmpty)
        again()
        #expect(await refusal()?.contains("running already") == true)
    }

    // MARK: Which apps

    private func way(_ id: String, uses: String? = nil, inside: String = "Contents") throws -> String {
        do { return "\(try hidden.way(name: "X", app: try bundle(id, uses: uses, inside: inside), bundleID: id))" } catch let refused as HiddenRefusal { return refused.why }
    }

    @Test func theLists() throws {
        for id in ["com.apple.calculator", "com.apple.TextEdit"] { #expect(try way(id) == "display") }
        #expect(HiddenDisplay.neverShown.count == 21)
        // Also those of the list that could use the camera.
        for id in HiddenDisplay.neverShown { #expect(try way(id, uses: "NSCameraUsageDescription") == "neverShown", "\(id)") }
        #expect(try way("com.apple.mail").contains("has not checked"))
        defaults.set(true, forKey: HiddenDisplay.uncheckedKey)
        #expect(try way("com.apple.mail") == "neverShown")
        let never = [
            "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.apple.Passwords", "com.apple.keychainaccess", "com.apple.Terminal",
            "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.apple.shortcuts", "com.apple.Automator", "com.apple.ScriptEditor2",
            "com.apple.systempreferences", "com.apple.finder", "com.apple.DiskUtility", "com.apple.MigrateAssistant", "com.apple.ActivityMonitor",
            "com.apple.FaceTime", "com.apple.mobilephone", "com.apple.PhotoBooth", "com.apple.VoiceMemos", "com.apple.ScreenContinuity",
            "com.apple.Magnifier", "com.apple.QuickTimePlayerX", "com.apple.siri.launcher", "com.apple.ScreenSharing", "com.apple.Home",
            "com.apple.FolderActionsSetup", "com.apple.AppleScriptUtility", "com.apple.DirectoryUtility", "co.zeit.hyper", "org.tabby",
        ]
        for id in never { #expect(try way(id).contains("skymac does not work"), "\(id)") }
        #expect(try way("com.example.camera", uses: "NSCameraUsageDescription").contains("camera"))
        #expect(try way("com.example.calls", uses: "NSMicrophoneUsageDescription").contains("microphone"))
        #expect(try way("com.example.pad", uses: "NSCameraUsageDescription", inside: "Wrapper/Pad.app").contains("camera"))
    }

    // MARK: Steps

    @Test func whatIsNotDone() {
        for keys in [["cmd", "m"], ["cmd", "option", "m"], ["cmd+h"], ["command", "option", "H"], ["ctrl", "cmd", "f"], ["fn", "f"], ["cmd", "shift", "/"], ["help"], ["nonsense"]] {
            #expect(Hands.showsIt(keys: keys), "\(keys)")
        }
        for keys in [["cmd", "n"], ["cmd", "o"], ["cmd", ","], ["cmd", "f"], ["cmd", "w"], ["m"], ["h"], ["return"]] { #expect(!Hands.showsIt(keys: keys), "\(keys)") }
        func item(_ title: String = "", _ identifier: String = "", _ shortcut: String? = nil, _ modifiers: Int = 0, subrole: String = "") -> Bool {
            Hands.showsIt(subrole: subrole, identifier: identifier, title: title, shortcut: shortcut, modifiers: modifiers, app: "Dictionary")
        }
        for subrole in ["AXMinimizeButton", "AXFullScreenButton", "AXZoomButton"] { #expect(item(subrole: subrole)) }
        for title in ["Minimize", "Zoom", "Enter Full Screen", "Hide Dictionary", "Hide Others", "Show All", "Bring All to Front"] { #expect(item(title), "\(title)") }
        #expect(item("Ausblenden", "hide:") && item("x", "toggleFullScreen:") && item("x", "", "M") && item("x", "", "H", 2) && item("x", "", "F", 4))
        for title in ["New", "Open…", "Settings…", "Zoom In", "Hide Sidebar", "New Game"] { #expect(!item(title), "\(title)") }
        #expect(!item("Find", "", "F", 0) && !item("Heading", "", "H", 8))
        for url in ["http://a.example", "HTTPS://a.example", "mailto:a@example.com"] { #expect(Hands.isOutward(URL(string: url))) }
        #expect(!Hands.isOutward(URL(string: "x-dictionary:d:word")) && !Hands.isOutward(URL(filePath: "/tmp/x")) && !Hands.isOutward(nil))
        for url in ["tel:1", "facetime:a", "sms:1", "shortcuts://run-shortcut"] { #expect(Hands.isOutward(URL(string: url))) }
        // Of a link, only the kinds that are known to stay.
        #expect(Hands.isOutward(URL(string: "zoommtg://x"), isLink: true) && !Hands.isOutward(URL(string: "zoommtg://x")))
        #expect(!Hands.isOutward(URL(string: "help:anchor=a"), isLink: true))
    }

    @Test func theControlsThatAreNotPressed() {
        typealias Part = Hands.Part
        func says(_ step: Step, _ chain: [Part]) -> String? { Hands.refusedUnseen(step, on: chain, app: "Tips") }
        let link = [Part(role: "AXStaticText"), Part(role: "AXLink", url: URL(string: "https://a.example"))]
        let field = [Part(role: "AXTextField")]
        for step: Step in [.press(id: "1"), .keys(["ret"]), .keys(["spacebar"]), .keys(["shift+return"]), .keys(["enter"]), .type(" ", id: nil, replacing: false), .type("\n", id: nil, replacing: false)] {
            #expect(says(step, link) == Hands.leavesByLink, "\(step)")
        }
        #expect(says(.keys(["a"]), link) == nil && says(.type("a b", id: nil, replacing: false), field) == nil && says(.keys(["return"]), field) == nil)
        for role in ["AXPopUpButton", "AXMenuButton", "AXColorWell", "AXComboBox", "AXMenuBarItem"] {
            #expect(says(.press(id: "1"), [Part(role: role)]) == Hands.opensAMenu, "\(role)")
        }
        #expect(says(.keys(["down"]), [Part(role: "AXPopUpButton")]) == Hands.opensAMenu)
        #expect(says(.press(id: "1"), [Part(role: "AXButton"), Part(role: "AXComboBox")]) == Hands.opensAMenu)
        // In a combo box, text is written.
        #expect(says(.keys(["return"]), [Part(role: "AXComboBox")]) == nil && says(.type("a b", id: nil, replacing: false), [Part(role: "AXComboBox")]) == nil)
        #expect(says(.press(id: "1"), [Part(role: "AXMenuItem", isInHelpMenu: true)]) == Hands.showsIt)
        #expect(says(.press(id: "1"), [Part(role: "AXMenuItem", title: "Minimize")]) == Hands.showsIt)
        for keys in [["cmd", "p"], ["cmd+P"], ["command", "shift", "p"]] { #expect(says(.keys(keys), field) == Hands.printsIt, "\(keys)") }
        #expect(says(.keys(["p"]), field) == nil && says(.keys(["ctrl", "p"]), field) == nil)
        for part in [Part(role: "AXMenuItem", title: "Print…"), Part(role: "AXButton", title: "Print"), Part(role: "AXMenuItem", title: "Page Setup…"),
            Part(role: "AXMenuItem", identifier: "printDocument:", title: "Drucken"), Part(role: "AXMenuItem", title: "x", shortcut: "P")]
        {
            #expect(says(.press(id: "1"), [part]) == Hands.printsIt, "\(part)")
        }
        #expect(says(.press(id: "1"), [Part(role: "AXButton", title: "Printers and what they do")]) == nil)
        #expect(says(.press(id: "1"), [Part(role: "AXMenuItem", title: "New")]) == nil && says(.press(id: "1"), [Part(role: "AXButton")]) == nil)
    }

    @Test func onlyTheOneWindowThatMatchesHasAPicture() {
        let (a, b) = (CGRect(x: 0, y: 0, width: 500, height: 500), CGRect(x: 10, y: 10, width: 200, height: 200))
        #expect(Hands.only(b, in: [a, b]) == 1 && Hands.only(b, in: [a]) == nil && Hands.only(b, in: [b, b]) == nil)
    }

    @Test func aClickBeforeTheStepDoesNotExcuseIt() async throws {
        hidden.settle = .seconds(60)
        for way in ["another app", "its own window"] {
            again()
            mac.running = []
            try await start()
            hidden.isStepping = true
            hidden.isStepping = false
            // As the click on the card for this step: half a second before it.
            (mac.personTurned, mac.turned) = (true, 0.5)
            if way == "another app" {
                mac.frontmost = 77
                let why = await hidden.lookAfterStep(front: nil)
                #expect(why == "another app came forward")
            } else {
                (mac.frontmost, mac.isAppHidden) = (mac.pid, false)
                mac.then?(.activated(mac.pid))
                #expect(!list.isEmpty && mac.isAppHidden)
            }
            (mac.personTurned, mac.turned) = (false, 0)
        }
    }

    @Test func aClickOnItSoonAfterAStepHidesItAndDoesNotBanIt() async throws {
        hidden.settle = .seconds(60)
        try await start()
        hidden.isStepping = true
        hidden.isStepping = false
        (mac.personTurned, mac.frontmost, mac.isAppHidden) = (true, mac.pid, false)
        mac.then?(.pointer)
        #expect(hidden.work == nil && mac.isAppHidden && list.isEmpty)
        again()
        // It is theirs now.
        #expect(await refusal()?.contains("running already") == true)
    }

    @Test func whatSkymacOpenedItselfDoesNotEndIt() async throws {
        hidden.settle = .seconds(60)
        try await start()
        hidden.opened = .now
        mac.then?(.activated(77))
        #expect(hidden.work != nil)
        hidden.isStepping = true
        mac.then?(.activated(77))
        #expect(hidden.work == nil)
    }

    @Test func oneThatWasStoppedAsItStartedIsStillSkymacs() async throws {
        mac.appWindows = []
        mac.onOpen = { [hidden] in hidden.end() }
        #expect(await refusal() != nil)
        mac.onOpen = {}
        again()
        try await start()
        #expect(hidden.work != nil && !mac.done.contains("open"))
        hidden.end()
        // It was not looked at for documents before the stop, so it is now.
        mac.running = []
        mac.onOpen = { [hidden] in hidden.end() }
        (mac.done, mac.started) = ([], nil)
        #expect(await refusal() != nil)
        mac.onOpen = {}
        again()
        mac.theirs = true
        #expect(await refusal()?.contains("a document of the person's") == true)
    }

    @Test func whatEndsOrIsRefusedIsNoted() async throws {
        var notes: [String] = []
        hidden.note = { notes.append("\($0): \($1)") }
        try await start()
        mac.sheet = CGRect(x: 5, y: 5, width: 50, height: 50)
        hidden.sweep()
        #expect(notes == ["Dictionary: a window came into sight, so this version is not used again", "Dictionary: a window of Dictionary came into sight"])
    }

    /// Through Hands. Finder stands for the app, since it is surely running: the steps are pretended, and nothing is done to it.
    @Test func stepsInOne() async throws {
        let hands = Hands(log: ActionLog(nil)) { _ in .yes }
        hands.startTap = { false }
        hands.hidden = hidden
        hands.trusted = { true }
        hands.describe = { _ in AppContext(name: "Dictionary", bundleID: Self.id) }
        hands.isFirstCopy = { _ in true }
        hands.isInUse = { _ in false }
        hands.onStep = { _, _, _ in }
        var performed: [Step] = []
        var onStep: () -> Void = {}
        hands.resolving = { step, _, _, _ in
            Hands.Resolved(action: .keys(["cmd", "n"]), target: nil, says: "a step") {
                performed.append(step)
                onStep()
                return .init(ok: true, via: "test")
            }
        }
        let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        mac.pid = app.processIdentifier
        let request = hands.begin()
        #expect(await hands.run(.openHidden("Dictionary"), in: nil, for: request) == .done("open Dictionary out of sight"))
        for step in [Step.click(CGPoint(x: 5, y: 5)), .scroll(id: nil, down: 1, right: 0)] {
            let result = await hands.run(step, in: app, for: request)
            #expect(result == .failed(Hands.needsScreen), "\(result)")
        }
        #expect(await hands.run(.keys(["cmd", "h"]), in: app, for: request) == .failed(Hands.showsIt))
        #expect(await hands.run(.keys(["cmd", "p"]), in: app, for: request) == .failed(Hands.printsIt))
        #expect(performed.isEmpty)
        // New and Settings are steps like any other.
        for keys in [["cmd", "n"], ["cmd", ","]] {
            guard case .done = await hands.run(.keys(keys), in: app, for: request) else { return #expect(Bool(false), "\(keys)") }
        }
        #expect(performed.count == 2 && mac.done == ["unseen", "open"])
        // Another window of it may be made the main one, without waiting for the person. That shows nothing.
        var (made, front) = ([UInt32](), UInt32(1))
        hands.isInUse = { _ in true }
        hands.focusedPane = { _ in Pane(number: front, title: "") }
        hands.raise = { made.append($0.number); front = $0.number }
        #expect(try await hands.bringForward(Pane(number: 2, title: ""), in: app, away: true, for: request) == nil && made == [2])
        hands.isInUse = { _ in false }
        onStep = { [mac] in mac.frontmost = 77 }
        guard case .failed(let why) = await hands.run(.keys(["a"]), in: app, for: request) else { return #expect(Bool(false)) }
        #expect(why.contains("another app came forward") && hidden.work == nil && mac.isAppHidden)
        guard case .failed(let after) = await hands.run(.keys(["a"]), in: app, for: request) else { return #expect(Bool(false)) }
        #expect(after.contains("has ended") && performed.count == 3)
    }

    /// By the names that people use. Nothing is opened.
    @Test func appsAreFoundByName() {
        let hands = Hands(log: ActionLog(nil)) { _ in .no }
        #expect(hands.appURL("Music")?.lastPathComponent == "Music.app" && hands.appURL("dictionary.app")?.lastPathComponent == "Dictionary.app")
        #expect(hands.appURL("") == nil && hands.appURL("Downloads") == nil && hands.appURL("/System") == nil)
        if let numbers = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Numbers") { #expect(hands.appURL("Numbers") == numbers) }
    }

    /// Only the check is asked, so nothing is opened whatever it says.
    @Test func aLinkThatTheWorkedAppHandlesIsNotOpened() async throws {
        let hands = Hands(log: ActionLog(nil)) { _ in .yes }
        hands.startTap = { false }
        hands.hidden = hidden
        hands.trusted = { true }
        hands.onStep = { _, _, _ in }
        let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let finder = try #require(app.bundleURL)
        mac.pid = app.processIdentifier
        let request = hands.begin()
        hands.handler = { _ in finder }
        #expect(hands.refusedShowing("https://a.example") == nil)
        #expect(await hands.run(.openHidden("Dictionary"), in: nil, for: request) == .done("open Dictionary out of sight"))
        #expect(hands.refusedShowing("https://a.example")?.contains("out of sight") == true)
        #expect(hands.refusedShowing("mailto:a@example.com")?.contains("out of sight") == true)
        // One that another app handles is not held back.
        hands.handler = { _ in nil }
        #expect(hands.refusedShowing("https://a.example") == nil)
    }

    @Test func aCardShowsTheWindowOfTheStep() async throws {
        let hands = Hands(log: ActionLog(nil)) { _ in .no }
        hands.startTap = { false }
        hands.hidden = hidden
        var shows: [String] = []
        hands.photograph = { _, spot, _ in
            if case .window = spot { shows.append("that of the control") } else { shows.append("another") }
            throw PictureError.neverOnScreen
        }
        mac.pid = NSRunningApplication.current.processIdentifier
        let request = hands.begin()
        try await start()
        let control = Spot.control(AXNode.application(pid: mac.pid), .zero)
        _ = try await hands.permit(.open("~/Downloads/x"), nil, AppContext(name: "x", bundleID: nil), says: "open", outOfSight: .current, spot: control, for: request)
        #expect(shows == ["that of the control"])
    }

    @Test func aPictureThatIsAllOneColourIsNone() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        #expect(Hands.isBlank(try #require(context.makeImage())))
        context.setFillColor(.black)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        #expect(!Hands.isBlank(try #require(context.makeImage())))
        #expect(PictureError.neverOnScreen.errorDescription == "There is no picture, since this window has never been on a screen. Use the list of controls.")
    }

    @Test func aCardSaysThatThereIsNoPicture() async throws {
        var questions: [Question] = []
        let hands = Hands(log: ActionLog(nil)) {
            questions.append($0)
            return .no
        }
        hands.startTap = { false }
        hands.hidden = hidden
        var why = PictureError.neverOnScreen
        hands.photograph = { _, _, _ in throw why }
        mac.pid = NSRunningApplication.current.processIdentifier
        let request = hands.begin()
        try await start()
        _ = try await hands.permit(.open("~/Downloads/x"), nil, AppContext(name: "x", bundleID: nil), says: "open", outOfSight: .current, for: request)
        #expect(questions.first?.isOutOfSight == true && questions.first?.isNeverShown == true && questions.first?.picture == nil)
        #expect(questions.first?.noPicture == .neverOnScreen)
        why = .mayShowPassword
        _ = try await hands.permit(.open("~/Downloads/x"), nil, AppContext(name: "x", bundleID: nil), says: "open", outOfSight: .current, for: request)
        #expect(questions.last?.noPicture == .mayShowPassword)
    }
}
