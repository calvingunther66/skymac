import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

/// Only with SKYMAC_TERMINAL_TEST, from a Claude Code that runs in Terminal, with that window in front. The first only reads.
/// The second opens two plain windows of its own, types an empty command into the one behind and closes both. It answers
/// its own questions and types nowhere else. Neither asks macOS for anything.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_TERMINAL_TEST"] != nil))
struct TerminalLiveTests {
    @Test func theWindowWhereClaudeRunsIsToldAndNotClear() throws {
        let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first)
        var devices: Set<dev_t> = []
        for window in AXNode.application(pid: app.processIdentifier).windows {
            let number = try #require(Terminals.number(of: window))
            let device = try #require(Terminals.device(of: number, in: app.processIdentifier))
            let programs = try #require(Terminals.programs(on: device))
            print("window \(number), device \(device), \(programs.map { ($0.isInFront ? "*" : "") + $0.name }), clear \(Terminals.isClear(programs, beside: []))")
            devices.insert(device)
        }
        let window = try #require(Terminals.focusedWindow(of: app))
        let start = ContinuousClock.now
        #expect(!Terminals.isClear(app, window))
        print("took \(start.duration(to: .now)), \(devices.count) terminals")
        #expect(!Terminals.areClear())
    }

    /// Keep your hands off the keyboard while it runs: no window is changed while somebody types.
    @Test func aWindowBehindIsBroughtForwardAndTypedInto() async throws {
        let folders = (1...2).map { _ in FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))") }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let open = try Process.run(URL(filePath: "/usr/bin/open"), arguments: ["-g", "-a", "Terminal", folder.path])
            open.waitUntilExit()
            try await Task.sleep(for: .seconds(2))
        }
        let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first)
        /// The one of the two, by the folder that its title shows.
        func window(_ folder: URL) -> AXNode? { AXNode.application(pid: app.processIdentifier).windows.first { $0.title.contains(folder.lastPathComponent) } }
        defer {
            for folder in folders {
                if let close = window(folder)?.attr(kAXCloseButtonAttribute) { AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) }
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let behind = try #require(window(folders[0]))
        let number = try #require(Terminals.number(of: behind))
        #expect(Terminals.focusedWindow(of: app).flatMap(Terminals.number) != number)

        let hands = Hands(log: ActionLog(nil)) { _ in true }
        let request = hands.begin(session: "live")
        defer { hands.end() }
        let reading = try await hands.look(at: app, limit: 400, for: request)
        let field = try #require(reading.controls.first { control in
            control.role == "AXTextArea" && hands.reader.element(control.id).flatMap { hands.paneAround(.control($0.node, .null)) }?.number == number
        })
        let result = await hands.run(.type("true\n", id: field.id, replacing: false), in: app, for: request)
        print("\(result)")
        #expect(Terminals.focusedWindow(of: app).flatMap(Terminals.number) == number)
        guard case .done = result else { return #expect(Bool(false), "\(result)") }
    }
}
