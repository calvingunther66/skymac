import Foundation
import Testing

/// Reads the source: acting on the Mac must stay in Hands.swift, behind the gate.
@Suite struct OneWayInTests {
    @Test func onlyHandsCanAct() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.path.contains("SkymacFixture") }
        #expect(files.count > 15)
        // DryRun's executor is in a mode that cannot send events.
        let acts = ["Executor(mode: .background", "Executor(mode: .drive", "CGEventPoster", "AXUIElementPerformAction", "AXUIElementSetAttributeValue", ".postToPid", "CGEvent(keyboard", "CGEvent(mouse", ".perform(kAX", "InjectedInput.shared"]
        for file in files where file.lastPathComponent != "Hands.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for act in acts { #expect(!text.contains(act), "\(file.lastPathComponent) uses \(act)") }
        }
        let hands = try String(contentsOf: try #require(files.first { $0.lastPathComponent == "Hands.swift" }), encoding: .utf8)
        #expect(hands.contains("private let executor = Executor(mode: .background)"))
        // Commands: only `Fence` starts one, and only `Hands` uses it. Claude Code itself is started by `ClaudeCode`.
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let name = file.lastPathComponent
            if name != "Fence.swift" {
                #expect(!text.contains("sandbox-exec"), "\(name) names the fence's program")
                if name != "ClaudeCode.swift" { #expect(!text.contains("skymac_spawn(") && !text.contains("posix_spawn("), "\(name) spawns") }
            }
            if name != "Hands.swift" { #expect(!text.contains("Fence.run(") && !text.contains("Fence.check("), "\(name) runs a command") }
        }
    }
}
