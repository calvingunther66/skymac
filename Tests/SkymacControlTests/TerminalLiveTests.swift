import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

/// Only with SKYMAC_TERMINAL_TEST, from a Claude Code that runs in Terminal, with that window in front. It only reads, and asks for nothing.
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
}
