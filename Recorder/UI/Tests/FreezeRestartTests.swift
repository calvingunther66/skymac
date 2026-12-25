import XCTest
@testable import Recorder
@testable import RecorderRestart
@testable import RecorderShared

final class FreezeRestartTests: XCTestCase {
    func testNothingHappensInTheFirstMinute() {
        var rule = FreezeRestartRule()
        for seconds in stride(from: 0.5, to: 60, by: 0.5) {
            XCTAssertFalse(rule.shouldRestart(blockedFor: seconds) { XCTFail("Asked too early"); return false })
        }
    }

    func testAFrozenAppIsRestartedOnceItMissedEnoughQuestions() {
        var rule = FreezeRestartRule()
        let answers = (0..<5).map { rule.shouldRestart(blockedFor: 60 + Double($0)) { false } }
        XCTAssertEqual(answers, [false, false, false, false, true])
    }

    /// After sleep the heartbeat can look old although nothing is wrong.
    func testOneAnswerStartsTheCountAgain() {
        var rule = FreezeRestartRule()
        for _ in 0..<4 { XCTAssertFalse(rule.shouldRestart(blockedFor: 70) { false }) }
        XCTAssertFalse(rule.shouldRestart(blockedFor: 71) { true })
        for _ in 0..<4 { XCTAssertFalse(rule.shouldRestart(blockedFor: 72) { false }) }
        XCTAssertTrue(rule.shouldRestart(blockedFor: 73) { false })
    }

    func testItAsksAgainLaterIfTheAppIsStillThere() {
        var rule = FreezeRestartRule()
        for _ in 0..<4 { _ = rule.shouldRestart(blockedFor: 60) { false } }
        XCTAssertTrue(rule.shouldRestart(blockedFor: 64) { false })
        XCTAssertFalse(rule.shouldRestart(blockedFor: 80) { false })
        XCTAssertTrue(rule.shouldRestart(blockedFor: 94) { false })
    }

    /// The real script, on a program that ignores a polite request to end.
    func testTheScriptEndsTheProcessBeforeItOpensTheApp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let frozen = Process()
        frozen.executableURL = URL(fileURLWithPath: "/bin/bash")
        frozen.arguments = ["-c", "trap '' TERM; while :; do sleep 0.1; done"]
        try frozen.run()
        defer { if frozen.isRunning { kill(frozen.processIdentifier, SIGKILL) } }

        let app = folder.appendingPathComponent("it's skymac"), note = folder.appendingPathComponent("note")
        try """
            #!/bin/bash
            kill -0 \(frozen.processIdentifier) 2>/dev/null && echo "still running" > '\(note.path)' || echo "$@" > '\(note.path)'
            """.write(to: app, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)

        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/bin/bash")
        restart.arguments = ["-c", AppRelaunch.freezeRestartScript(processIdentifier: frozen.processIdentifier, path: app.path)]
        try restart.run()
        restart.waitUntilExit()

        XCTAssertFalse(frozen.isRunning)
        let arguments = try String(contentsOf: note, encoding: .utf8).split(whereSeparator: \.isWhitespace).map(String.init)
        XCTAssertEqual(CrashRecoverySupport.crashRecoveryLaunchSource(arguments: arguments), .watchdogAutoQuit)
        XCTAssertTrue(CrashRecoverySupport.launchedFromCrashRecovery(arguments: arguments))
    }
}
