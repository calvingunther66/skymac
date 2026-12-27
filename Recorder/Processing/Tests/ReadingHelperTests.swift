import CoreGraphics
import CoreText
import Foundation
import RecorderRead
import RecorderShared
import XCTest

@testable import RecorderProcessing

/// The helper's client against fake helpers, and the real helper against reading in this process.
final class ReadingHelperTests: XCTestCase {
    private let request = ReadRequest(
        width: 4, height: 4, bytesPerRow: 16, languages: ["en-US"], fast: true, correction: false, background: true,
        region: CGRect(x: 0, y: 0, width: 1, height: 1), minimumConfidence: 0.5)

    /// An empty list of lines, framed as the helper frames it.
    private static let good = #"printf '\000\000\000\014{"lines":[]}'"#

    private func fake(_ script: String, frame: TimeInterval = 0.5) -> ReadingHelper {
        var limits = ReadingHelper.Limits()
        (limits.frame, limits.first, limits.later, limits.pause) = (frame, frame, frame, 0.3)
        return ReadingHelper(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], limits: limits)
    }

    private func failure(_ helper: ReadingHelper) async -> ReadFailure? {
        do {
            _ = try await helper.read(request, pixels: Data(count: 64))
            return nil
        } catch {
            return error as? ReadFailure
        }
    }

    private func assertFails(_ script: String, _ why: String, file: StaticString = #filePath, line: UInt = #line) async {
        let helper = fake(script)
        let started = Date()
        guard case .failed(let reason) = await failure(helper) else { return XCTFail("did not fail", file: file, line: line) }
        XCTAssertEqual(reason, why, file: file, line: line)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, file: file, line: line)
        XCTAssertNil(helper.processID, "ended and reaped", file: file, line: line)
    }

    func testHangingCrashingNonsenseAndLateHelpersAreEnded() async {
        await assertFails("exec sleep 30", "no answer in time")
        await assertFails("exit 3", "ended")
        await assertFails("echo hello there; exec sleep 30", "answered nonsense")
        await assertFails("sleep 2; \(Self.good)", "no answer in time")
    }

    func testAHelperThatKeepsFailingIsLeftAloneLongerAndLongerButTriedAgain() async throws {
        let helper = fake("exit 1")
        _ = await failure(helper)
        XCTAssertNil(helper.pausedUntil, "the first failure starts again at once")
        _ = await failure(helper)
        let first = try XCTUnwrap(helper.pausedUntil).timeIntervalSinceNow
        guard case .paused = await failure(helper) else { return XCTFail("not paused") }
        try await Task.sleep(for: .seconds(first + 0.05))
        guard case .failed = await failure(helper) else { return XCTFail("not tried again") }
        XCTAssertGreaterThan(try XCTUnwrap(helper.pausedUntil).timeIntervalSinceNow, first * 1.5)
    }

    /// The long limit is for the first helper only.
    func testAReplacementOfAHelperThatHasWorkedIsNotGivenTheFirstLimit() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("worked-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        var limits = ReadingHelper.Limits()
        (limits.frame, limits.first, limits.later, limits.pause) = (0.5, 20, 0.5, 0.1)
        let script = "if [ -e '\(marker.path)' ]; then exec sleep 30; fi; touch '\(marker.path)'; \(Self.good); exec sleep 30"
        let helper = ReadingHelper(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], limits: limits)
        let lines = try await helper.read(request, pixels: Data(count: 64))
        XCTAssertEqual(lines, [])
        let started = Date()
        _ = await failure(helper)
        _ = await failure(helper)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        helper.stop()
    }

    func testALateAnswerNeverReachesTheNextRead() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("late-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let late = #"printf '\000\000\000\007{"a":1}'"#
        let helper = fake("if [ -e '\(marker.path)' ]; then \(Self.good); exec sleep 30; fi; touch '\(marker.path)'; sleep 1; \(late)")
        _ = await failure(helper)
        let lines = try await helper.read(request, pixels: Data(count: 64))
        XCTAssertEqual(lines, [])
        helper.stop()
    }

    func testStoppingEndsAReadThatIsUnderWay() async throws {
        let helper = fake("exec sleep 30", frame: 20)
        async let result = failure(helper)
        for _ in 0..<100 where helper.processID == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(helper.isBusy)
        helper.stop()
        guard case .stopped = await result else { return XCTFail("not stopped") }
        XCTAssertNil(helper.pausedUntil)
    }

    // MARK: - The real helper

    private var built: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("skymac-read")
    }

    func testTheHelperEndsWhenTheAppsEndOfThePipeClosesOrWhenIdle() throws {
        func start(_ idle: String) throws -> (Process, Pipe) {
            let process = Process(), input = Pipe()
            process.executableURL = built
            process.arguments = [idle]
            process.standardInput = input
            process.standardOutput = Pipe()
            try process.run()
            return (process, input)
        }
        func ends(_ process: Process, within seconds: Double) -> Bool {
            let end = Date() + seconds
            while process.isRunning && Date() < end { usleep(20_000) }
            return !process.isRunning
        }
        let (app, input) = try start("60")
        XCTAssertFalse(ends(app, within: 0.5))
        try input.fileHandleForWriting.close()
        XCTAssertTrue(ends(app, within: 3))
        // By itself. A crash ends it too.
        XCTAssertEqual(app.terminationReason, .exit)

        let (idle, open) = try start("1")
        XCTAssertTrue(ends(idle, within: 5))
        XCTAssertEqual(idle.terminationReason, .exit)
        try open.fileHandleForWriting.close()
    }

    /// Words drawn on white, moved down by `shift` in the second half to make a changed region.
    static func picture(width: Int = 1600, height: Int = 1000, changed: Bool = false) -> CapturedFrame {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: ReadImage.colorSpace, bitmapInfo: ReadImage.bitmapInfo.rawValue)!
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let font = CTFontCreateWithName("Helvetica" as CFString, 30, nil)
            var lines = [
                "Quarterly garden plan for the north beds", "Water the beans on Tuesday and Friday",
                "Ordered seeds: carrot, leek, radish 1234", "The greenhouse door needs a new hinge",
            ]
            if changed { lines[3] = "Compost heap turned on Sunday morning" }
            for (n, text) in lines.enumerated() {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
                ]))
                context.textPosition = CGPoint(x: 80, y: height - 120 - n * 220)
                CTLineDraw(line, context)
            }
        }
        return CapturedFrame(
            timestamp: Date(), imageData: data, width: width, height: height, bytesPerRow: width * 4,
            metadata: FrameMetadata(appBundleID: "com.example.garden", displayID: 1))
    }

    private func read(_ ocr: VisionOCR, width: Int, height: Int) async throws -> [[String]] {
        let cache = FullFrameOCRCache()
        let first = Self.picture(width: width, height: height), second = Self.picture(width: width, height: height, changed: true)
        var results: [[String]] = []
        for (frame, previous) in [(first, nil), (second, first)] as [(CapturedFrame, CapturedFrame?)] {
            let found = try await ocr.recognizeTextRegionBased(frame: frame, previousFrame: previous, cache: cache, config: .default)
            results.append(found.regions.map {
                "\($0.text) \(String(format: "%.1f %.1f %.1f %.1f %.2f", $0.bounds.minX, $0.bounds.minY, $0.bounds.width, $0.bounds.height, $0.confidence ?? 0))"
            })
        }
        return results
    }

    /// Full frames, changed regions and a frame large enough to be scaled down.
    func testTheHelperReadsExactlyWhatThisProcessReads() async throws {
        let helper = ReadingHelper(executable: built)
        defer { helper.stop() }
        let remote = VisionOCR()
        remote.reader = helper
        for (width, height) in [(1600, 1000), (3200, 2000)] {
            let here = try await read(VisionOCR(), width: width, height: height)
            let there = try await read(remote, width: width, height: height)
            XCTAssertEqual(here, there)
            XCTAssertTrue(here[0].joined().contains("garden"))
            XCTAssertTrue(here[1].joined().contains("Compost"))
        }
        XCTAssertNotNil(helper.processID)
    }

    /// SKYMAC_READ_COST=here or =helper, one per run: what a frame costs and what memory it holds.
    func testWhatAFrameCosts() async throws {
        guard let mode = ProcessInfo.processInfo.environment["SKYMAC_READ_COST"] else { throw XCTSkip("A measurement") }
        func megabytes(_ pid: pid_t) -> Int {
            var info = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            return Int(info.ri_phys_footprint / 1_048_576)
        }
        func processorSeconds(_ pid: pid_t) -> Double {
            var info = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            var base = mach_timebase_info_data_t()
            mach_timebase_info(&base)
            return Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9
        }
        let helper = ReadingHelper(executable: built)
        let ocr = VisionOCR()
        if mode == "helper" { ocr.reader = helper }
        let pictures = [Self.picture(width: 2560, height: 1600), Self.picture(width: 2560, height: 1600, changed: true)]
        let started = megabytes(getpid())
        func one(_ n: Int) async throws {
            let frame = pictures[n % 2]
            _ = try await ocr.recognizeText(
                imageData: frame.imageData, width: frame.width, height: frame.height, bytesPerRow: frame.bytesPerRow, config: .default)
        }
        var began = Date()
        try await one(0)
        let first = Date().timeIntervalSince(began)
        let before = processorSeconds(getpid()) + (helper.processID.map(processorSeconds) ?? 0)
        began = Date()
        for n in 0..<20 { try await one(n) }
        let each = Date().timeIntervalSince(began) / 20
        let processor = (processorSeconds(getpid()) + (helper.processID.map(processorSeconds) ?? 0) - before) / 20
        print("COST \(mode): first \(String(format: "%.2f", first))s, then \(String(format: "%.3f", each))s and \(String(format: "%.3f", processor))s of processor a frame")
        print("COST \(mode): app \(started) MB before, \(megabytes(getpid())) MB after reading, helper \(helper.processID.map(megabytes) ?? 0) MB")
        try await Task.sleep(for: .seconds(75))
        let alive = helper.processID.map { kill($0, 0) == 0 && megabytes($0) > 0 } ?? false
        print("COST \(mode): 75 s later app \(megabytes(getpid())) MB, helper \(alive ? "still running" : "gone")")
        helper.stop()
    }
}
