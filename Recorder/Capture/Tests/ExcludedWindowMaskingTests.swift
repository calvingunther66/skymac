import CoreGraphics
import RecorderShared
import XCTest
@testable import RecorderCapture

/// Drives the real capture path (rule matching, masking, blur, BGRA conversion) with known windows and
/// pixels. The display is 100x50 points at 2x, showing 1 px black/white columns that any leak preserves.
final class ExcludedWindowMaskingTests: XCTestCase {
    /// No real process has this ID, so the app lookup finds nothing on any machine.
    private static let foregroundPID: pid_t = 999_999
    private static let displayBounds = CGRect(x: 0, y: 0, width: 100, height: 50)

    func testExcludedWindowIsHiddenUpToItsEdgesAndNothingElseChanges() async throws {
        let secret = CGRect(x: 10, y: 5, width: 40, height: 30)
        let captured = try await captureFrame(windows: [
            window(2, "Secret plans", secret),
            window(1, "Editor", Self.displayBounds)
        ])

        let frame = try XCTUnwrap(captured)
        try assertHidden([secret], in: frame)
        XCTAssertNotNil(frame.metadata.redactionReason)
        XCTAssertNil(frame.metadata.windowName)
    }

    func testStripTooThinForABorderIsStillHidden() async throws {
        // The editor leaves one point of the excluded window showing on the right.
        let captured = try await captureFrame(windows: [
            window(1, "Editor", CGRect(x: 0, y: 0, width: 50, height: 50)),
            window(2, "Secret plans", CGRect(x: 0, y: 0, width: 51, height: 50))
        ])

        try assertHidden([CGRect(x: 50, y: 0, width: 1, height: 50)], in: XCTUnwrap(captured))
    }

    func testOnlyOpaqueWindowsCountAsCoveringAnExcludedWindow() async throws {
        let secret = CGRect(x: 10, y: 5, width: 40, height: 30)

        for alpha in [0.0, 0.5] {
            let captured = try await captureFrame(windows: [
                window(1, "Overlay", Self.displayBounds, alpha: alpha),
                window(2, "Secret plans", secret)
            ])
            let frame = try XCTUnwrap(captured)
            try assertHidden([secret], in: frame)
            XCTAssertNotNil(frame.metadata.redactionReason)
        }

        let captured = try await captureFrame(windows: [
            window(1, "Editor", Self.displayBounds),
            window(2, "Secret plans", secret)
        ])
        let frame = try XCTUnwrap(captured)
        try assertHidden([], in: frame)
        XCTAssertNil(frame.metadata.redactionReason)
        XCTAssertEqual(frame.metadata.windowName, "Editor")
    }

    func testUnavailableWindowListDropsFramesOnlyWhileRulesApplyAndThenRecovers() async throws {
        let windows = [window(1, "Editor", Self.displayBounds)]
        let capture = try await startedCapture(readings: [nil, windows])
        let dropped = await capture.captureFrame(displayID: 1)
        XCTAssertNil(dropped)
        let recovered = await capture.captureFrame(displayID: 1)
        XCTAssertNotNil(recovered)

        let withoutRules = try await startedCapture(readings: [nil], titlePatterns: [])
        let unprotected = await withoutRules.captureFrame(displayID: 1)
        XCTAssertNotNil(unprotected)
    }

    func testFrameIsDroppedWhenGeometryIsLostBeforeMasking() async throws {
        let classified = [window(2, "Secret plans", CGRect(x: 10, y: 5, width: 40, height: 30))]
        var unreadable = classified
        unreadable[0].removeValue(forKey: kCGWindowBounds as String)

        let maskingReads: [[[String: Any]]?] = [nil, [], unreadable]
        for maskingRead in maskingReads {
            let capture = try await startedCapture(readings: [classified, maskingRead])
            let frame = await capture.captureFrame(displayID: 1)
            XCTAssertNil(frame)
        }
    }

    func testExcludedWindowCoveredBeforeMaskingDoesNotLendItsTitle() async throws {
        let secret = window(2, "Secret plans", CGRect(x: 10, y: 5, width: 40, height: 30))
        let editor = window(1, "Editor", Self.displayBounds)
        let capture = try await startedCapture(readings: [[secret, editor], [editor, secret]])

        let captured = await capture.captureFrame(displayID: 1)
        let frame = try XCTUnwrap(captured)
        try assertHidden([], in: frame)
        XCTAssertNil(frame.metadata.windowName)
    }

    // MARK: - skymac's own private window (the details of Activity)

    /// Made-up windows only. This process stands for skymac, and there is no rule of the person's.
    func testOwnWindowThatIsNotSharedIsMasked() async throws {
        let details = CGRect(x: 10, y: 5, width: 40, height: 30)
        let capture = try await startedCapture(
            readings: [[window(2, "skymac", details, own: true, sharing: 0), window(1, "Editor", Self.displayBounds)]], titlePatterns: [])

        let captured = await capture.captureFrame(displayID: 1)
        let frame = try XCTUnwrap(captured)
        try assertHidden([details], in: frame)
        XCTAssertEqual(frame.metadata.redactionReason, "Private details in skymac")
        XCTAssertNil(frame.metadata.windowName)
    }

    func testOnlyOwnWindowsThatAreNotSharedAreMasked() async throws {
        let bounds = CGRect(x: 10, y: 5, width: 40, height: 30)
        for other in [window(2, "skymac", bounds, own: true, sharing: 1), window(2, "Another app", bounds, sharing: 0)] {
            let capture = try await startedCapture(readings: [[other, window(1, "Editor", Self.displayBounds)]], titlePatterns: [])
            let captured = await capture.captureFrame(displayID: 1)
            let frame = try XCTUnwrap(captured)
            try assertHidden([], in: frame)
            XCTAssertNil(frame.metadata.redactionReason)
        }
    }

    func testFrameIsDroppedWhenThePrivateWindowAppearsWhileThePictureIsTaken() async throws {
        let editor = window(1, "Editor", Self.displayBounds)
        let details = window(2, "skymac", CGRect(x: 10, y: 5, width: 40, height: 30), own: true, sharing: 0)
        let capture = try await startedCapture(readings: [[editor], [details, editor]], titlePatterns: [])

        let frame = await capture.captureFrame(displayID: 1)
        XCTAssertNil(frame)
    }

    func testUnreadableWindowListDropsFramesWhileAPrivateWindowShows() async throws {
        PrivateWindow.isShowing = true
        defer { PrivateWindow.isShowing = false }
        let capture = try await startedCapture(readings: [nil], titlePatterns: [])

        let frame = await capture.captureFrame(displayID: 1)
        XCTAssertNil(frame)
    }

    // MARK: - Windows with words, at any level (the notch, the pill, the voice panel)

    private static let notch = CGRect(x: 30, y: 0, width: 40, height: 10)

    func testRegisteredWindowAboveTheOrdinaryLevelIsPaintedAndTheFrameKeepsItsName() async throws {
        PrivateWindow.setOverlay(2, Self.notch)
        defer { PrivateWindow.setOverlay(2, nil) }
        let windows = [window(2, "skymac status", Self.notch, own: true, sharing: 0, layer: 25), window(1, "Editor", Self.displayBounds)]
        let capture = try await startedCapture(readings: [windows], titlePatterns: [])

        let captured = await capture.captureFrame(displayID: 1)
        let frame = try XCTUnwrap(captured)
        try assertHidden([Self.notch], in: frame)
        XCTAssertNil(frame.metadata.redactionReason)
        XCTAssertEqual(frame.metadata.windowName, "Editor")
        // Solid: #100D26, as BGRA.
        let pixel = [UInt8](frame.imageData[(5 * frame.bytesPerRow + 100 * 4)..<(5 * frame.bytesPerRow + 100 * 4 + 3)])
        for (value, wanted) in zip(pixel, [0x26, 0x0D, 0x10]) { XCTAssertEqual(Double(value), Double(wanted), accuracy: 3) }
    }

    func testUnregisteredWindowAboveTheOrdinaryLevelIsUntouched() async throws {
        let windows = [window(2, "skymac status", Self.notch, own: true, sharing: 0, layer: 25), window(1, "Editor", Self.displayBounds)]
        let captured = try await startedCapture(readings: [windows], titlePatterns: []).captureFrame(displayID: 1)
        try assertHidden([], in: XCTUnwrap(captured))
    }

    func testRegisteredWindowIsPaintedAlsoWithAnExcludedApp() async throws {
        PrivateWindow.setOverlay(3, Self.notch)
        defer { PrivateWindow.setOverlay(3, nil) }
        let secret = CGRect(x: 10, y: 20, width: 20, height: 20)
        let windows = [window(3, "skymac status", Self.notch, layer: 25), window(2, "Secret plans", secret), window(1, "Editor", Self.displayBounds)]
        let captured = try await captureFrame(windows: windows)
        let frame = try XCTUnwrap(captured)
        try assertHidden([Self.notch, secret], in: frame)
        XCTAssertNotNil(frame.metadata.redactionReason)
    }

    func testWindowThatShrankOrWentWhileThePictureWasTakenIsPaintedAtItsOldSize() async throws {
        let large = CGRect(x: 30, y: 0, width: 40, height: 30)
        let editor = window(1, "Editor", Self.displayBounds)
        PrivateWindow.setOverlay(2, Self.notch)
        defer { PrivateWindow.setOverlay(2, nil) }
        // Read for the rules, just before the picture, and just after it.
        for after in [[window(2, "skymac status", Self.notch, layer: 25), editor], [editor]] {
            let before = [window(2, "skymac status", large, layer: 25), editor]
            let captured = try await startedCapture(readings: [before, before, after], titlePatterns: []).captureFrame(displayID: 1)
            try assertHidden([large], in: XCTUnwrap(captured))
        }
    }

    func testTheRegisteredFrameIsPaintedThoughTheListShowsLess() async throws {
        let large = CGRect(x: 30, y: 0, width: 40, height: 30)
        PrivateWindow.setOverlay(2, large)
        defer { PrivateWindow.setOverlay(2, nil) }
        let windows = [window(2, "skymac status", Self.notch, layer: 25), window(1, "Editor", Self.displayBounds)]
        let captured = try await startedCapture(readings: [windows], titlePatterns: []).captureFrame(displayID: 1)
        try assertHidden([large], in: XCTUnwrap(captured))
    }

    func testFrameIsDroppedWhenARegisteredWindowAppearsWhileThePictureIsTaken() async throws {
        let editor = window(1, "Editor", Self.displayBounds)
        let notch = window(2, "skymac status", Self.notch, layer: 25)
        let source = WindowListReadings([[editor], [notch, editor]])
        let screenshot = try makeScreenshot()
        let capture = CGWindowListCapture(windowServer: WindowServerAccess(
            onScreenWindows: { source.next() },
            // It is registered while the picture is taken.
            displayImage: { _ in
                PrivateWindow.setOverlay(2, CGRect(x: 30, y: 0, width: 40, height: 10))
                return screenshot
            },
            displayBounds: { _ in Self.displayBounds },
            foregroundPID: { Self.foregroundPID }
        ))
        defer { PrivateWindow.setOverlay(2, nil) }
        try await capture.startCapture(config: CaptureConfig(excludePrivateWindows: false), displayID: 1)

        let frame = await capture.captureFrame(displayID: 1)
        XCTAssertNil(frame)
    }

    func testUnreadableListOrBoundsDropFramesWhileAWindowIsRegistered() async throws {
        PrivateWindow.setOverlay(2, Self.notch)
        defer { PrivateWindow.setOverlay(2, nil) }
        var unreadable = window(2, "skymac status", Self.notch, layer: 25)
        unreadable.removeValue(forKey: kCGWindowBounds as String)
        let windows = [window(1, "Editor", Self.displayBounds)]
        let readings: [[[[String: Any]]?]] = [[nil], [windows, nil, windows], [windows, windows, nil], [[unreadable] + windows]]
        for reading in readings {
            let frame = try await startedCapture(readings: reading, titlePatterns: []).captureFrame(displayID: 1)
            XCTAssertNil(frame)
        }
    }

    func testPaintReturnsNoImageWhenAStepFails() throws {
        let image = try makeScreenshot()
        let regions = [CGRect(x: 0, y: 0, width: 40, height: 40)]

        XCTAssertNil(ExcludedWindowMasker.paint(image, regions: regions, contextFactory: { _ in nil }))
        XCTAssertNil(ExcludedWindowMasker.paint(image, regions: regions, imageFactory: { _ in nil }))
        XCTAssertNil(ExcludedWindowMasker.paint(image, regions: [.null]))
    }

    func testMaskerReturnsNoImageWhenAnyStepFails() throws {
        let image = try makeScreenshot()
        let regions = [CGRect(x: 0, y: 0, width: 40, height: 40)]

        XCTAssertNil(ExcludedWindowMasker.mask(image, regions: regions, blur: { _ in nil }))
        XCTAssertNil(ExcludedWindowMasker.mask(image, regions: regions, blur: { $0 }, contextFactory: { _ in nil }))
        XCTAssertNil(ExcludedWindowMasker.mask(image, regions: regions, blur: { $0 }, imageFactory: { _ in nil }))
        XCTAssertNil(ExcludedWindowMasker.mask(image, regions: [.null], blur: { $0 }))
    }

    // MARK: - Helpers

    private func captureFrame(windows: [[String: Any]]) async throws -> CapturedFrame? {
        try await startedCapture(readings: [windows]).captureFrame(displayID: 1)
    }

    /// Each window-list read returns the next reading; the last one repeats.
    private func startedCapture(
        readings: [[[String: Any]]?],
        titlePatterns: [String] = ["secret"]
    ) async throws -> CGWindowListCapture {
        let screenshot = try makeScreenshot()
        let source = WindowListReadings(readings)
        let capture = CGWindowListCapture(windowServer: WindowServerAccess(
            onScreenWindows: { source.next() },
            displayImage: { _ in screenshot },
            displayBounds: { _ in Self.displayBounds },
            foregroundPID: { Self.foregroundPID }
        ))
        try await capture.startCapture(
            config: CaptureConfig(excludePrivateWindows: false, redactWindowTitlePatterns: titlePatterns),
            displayID: 1
        )
        return capture
    }

    private func window(
        _ id: CGWindowID,
        _ title: String,
        _ bounds: CGRect,
        alpha: Double = 1,
        own: Bool = false,
        sharing: Int = 1,
        layer: Int = 0
    ) -> [String: Any] {
        [
            kCGWindowSharingState as String: sharing,
            kCGWindowNumber as String: id,
            kCGWindowName as String: title,
            kCGWindowOwnerName as String: "Test App",
            kCGWindowOwnerPID as String: own ? ProcessInfo.processInfo.processIdentifier : Self.foregroundPID,
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
            kCGWindowIsOnscreen as String: true
        ]
    }

    private func makeScreenshot() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 200,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 800,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        for x in stride(from: 1, to: 200, by: 2) {
            context.fill(CGRect(x: x, y: 0, width: 1, height: 100))
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// Every pixel inside `regions` (display points) must have lost its original value; all others must keep it.
    private func assertHidden(
        _ regions: [CGRect],
        in frame: CapturedFrame,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let original = [UInt8](try BGRAImageUtilities.makeData(from: makeScreenshot()))
        let captured = [UInt8](frame.imageData)
        XCTAssertEqual(captured.count, original.count, file: file, line: line)
        guard captured.count == original.count else { return }

        var leakedPixels = 0
        var alteredPixels = 0
        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let offset = y * frame.bytesPerRow + x * 4
                let difference = abs(Int(captured[offset]) - Int(original[offset]))
                let point = CGPoint(x: (CGFloat(x) + 0.5) / 2, y: (CGFloat(y) + 0.5) / 2)
                if regions.contains(where: { $0.contains(point) }) {
                    if difference < 10 { leakedPixels += 1 }
                } else if difference != 0 {
                    alteredPixels += 1
                }
            }
        }
        XCTAssertEqual(leakedPixels, 0, "excluded pixels still visible", file: file, line: line)
        XCTAssertEqual(alteredPixels, 0, "pixels outside the excluded area changed", file: file, line: line)
    }
}

private final class WindowListReadings: @unchecked Sendable {
    private let lock = NSLock()
    private var readings: [[[String: Any]]?]

    init(_ readings: [[[String: Any]]?]) {
        self.readings = readings
    }

    func next() -> [[String: Any]]? {
        lock.lock()
        defer { lock.unlock() }
        return readings.count > 1 ? readings.removeFirst() : readings[0]
    }
}
