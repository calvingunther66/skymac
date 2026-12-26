import ApplicationServices
import RecorderShared
import XCTest
@testable import RecorderCapture

/// Captures with made-up windows and screens. No screenshot is taken.
final class TitleChangeTests: XCTestCase {
    private let window = TitledWindow(element: AXUIElementCreateApplication(71))
    private let otherWindow = TitledWindow(element: AXUIElementCreateApplication(72))

    func testATitleThatKeepsChangingIsCapturedOncePerInterval() async throws {
        let limited = try await capturesWhileTheTitleSpins(in: window)
        // Without a window the change counts as any other, as before.
        let unlimited = try await capturesWhileTheTitleSpins(in: nil)
        print("made-up spinner, 1.2 s at an interval of 0.3 s: \(limited) captures, without the limit \(unlimited)")
        XCTAssertGreaterThanOrEqual(limited, 3)
        XCTAssertLessThanOrEqual(limited, 6)
        XCTAssertGreaterThan(unlimited, limited * 2)
    }

    func testTheLastChangeIsCapturedWhenTheIntervalEnds() async throws {
        let screen = Rig(interval: 0.4)
        try await screen.start()
        await screen.changeTitle("one", in: window)
        try await pause(0.1)
        await screen.changeTitle("two", in: window)
        await screen.changeTitle("three", in: window)
        try await pause(0.1)
        let before = await screen.backend.count
        XCTAssertEqual(before, 1)
        try await pause(0.3)
        let frames = await screen.backend.count
        XCTAssertEqual(frames, 2)
        try await screen.stop()
    }

    /// A page that is opened soon after another one, and looked at for a moment.
    func testATitleThatStandsStillDoesNotWaitForTheInterval() async throws {
        let screen = Rig(interval: 20)
        try await screen.start()
        await screen.changeTitle("one", in: window)
        try await pause(0.1)
        await screen.changeTitle("two", in: window)
        try await pause(1)
        await screen.changeTitle("three", in: window)
        try await pause(1.5)
        let whileNew = await screen.backend.count
        XCTAssertEqual(whileNew, 1)
        try await pause(0.9)
        let afterwards = await screen.backend.count
        XCTAssertEqual(afterwards, 2)
        try await screen.stop()
    }

    /// Each change starts the 2 s anew, so only the interval ends this.
    func testASpinnerWaitsForTheInterval() {
        var limit = TitleChangeLimit()
        let start = Date(timeIntervalSince1970: 1000)
        limit.asked(for: window, at: start)
        let due = (1...4).map { limit.hold(event(window), now: start.addingTimeInterval(Double($0)), interval: 5)?.timeIntervalSince(start) }
        XCTAssertEqual(due, [3, 4, 5, 5])
        XCTAssertNil(limit.hold(event(window), now: start.addingTimeInterval(5), interval: 5))
    }

    func testAnotherWindowASwitchAndAClickDoNotWait() async throws {
        let screen = Rig(interval: 20)
        try await screen.start()
        await screen.changeTitle("one", in: window)
        try await pause(0.1)
        await screen.changeTitle("two", in: window)
        try await pause(0.1)
        await screen.changeTitle("three", in: otherWindow)
        try await pause(0.1)
        let afterOtherWindow = await screen.backend.count
        XCTAssertEqual(afterOtherWindow, 2)
        await screen.changeTitle("four", in: nil)
        try await pause(0.1)
        let afterFocus = await screen.backend.count
        XCTAssertEqual(afterFocus, 3)
        await screen.click()
        try await pause(0.1)
        let afterClick = await screen.backend.count
        XCTAssertEqual(afterClick, 4)
        try await screen.stop()
    }

    /// The switch is still being looked at when the new window changes its title.
    func testATitleDoesNotHoldUpASwitch() async throws {
        let screen = Rig(interval: 20, lookup: 0.05)
        try await screen.start()
        await screen.changeTitle("one", in: window)
        try await pause(0.15)
        async let focus: Void = screen.changeTitle("two", in: nil)
        try await pause(0.02)
        await screen.changeTitle("three", in: window)
        await focus
        try await pause(0.2)
        let count = await screen.backend.count
        XCTAssertEqual(count, 2)
        try await screen.stop()
    }

    func testAPictureTakenForAnotherReasonShowsTheTitle() {
        var limit = TitleChangeLimit()
        let start = Date(timeIntervalSince1970: 1000)
        func change(_ second: Double) -> Date? {
            limit.saw(signature("title \(second)"), at: start.addingTimeInterval(second))
            return limit.hold(event(window), now: start.addingTimeInterval(second), interval: 5)
        }
        XCTAssertNil(change(0))
        limit.asked(for: window, at: start)
        XCTAssertEqual(change(1), start.addingTimeInterval(3))
        XCTAssertEqual(change(2), start.addingTimeInterval(4))
        // Too early for the window to have drawn it.
        XCTAssertNil(limit.captured(from: start.addingTimeInterval(2.1), settle: 0.15))
        XCTAssertEqual(limit.captured(from: start.addingTimeInterval(2.2), settle: 0.15)?.normalizedTitle, "title 2.0")
        XCTAssertNil(limit.waiting)
        XCTAssertNil(change(5))
        // No interval, no limit.
        limit.asked(for: window, at: start)
        XCTAssertNil(limit.hold(event(window), now: start.addingTimeInterval(1), interval: 0))
        // After a failed picture the next change does not wait.
        limit.failed()
        XCTAssertNil(change(1))
    }

    /// The window went back to the first title while the other one waited, so the picture shows the first one.
    func testATitleThatWentBackIsNotTakenForTheOneThatWaited() async throws {
        for takesAClick in [false, true] {
            let screen = Rig(interval: takesAClick ? 20 : 0.5)
            try await screen.start()
            await screen.changeTitle("page A", in: window)
            try await pause(0.1)
            await screen.changeTitle("page B", in: window)
            await screen.changeTitle("page A", in: window)
            try await pause(0.05)
            if takesAClick { await screen.click() }
            try await pause(takesAClick ? 0.1 : 0.45)
            let before = await screen.backend.count
            XCTAssertEqual(before, 2)
            await screen.changeTitle("page B", in: nil)
            try await pause(0.1)
            let after = await screen.backend.count
            XCTAssertEqual(after, 3, takesAClick ? "after a click" : "when the interval has ended")
            try await screen.stop()
        }
    }

    /// The app changes before the window had time to draw the title that waits.
    func testAWaitingTitleDoesNotOutliveASwitch() async throws {
        let screen = Rig(interval: 0.5)
        try await screen.start()
        await screen.changeTitle("page A", in: window)
        try await pause(0.1)
        await screen.changeTitle("page B", in: window)
        await screen.switchTo("other.app", title: "letter")
        try await pause(0.1)
        let afterSwitch = await screen.backend.count
        XCTAssertEqual(afterSwitch, 2)
        // Past the end of the interval of the title, and of the one after the switch.
        try await pause(0.55)
        let before = await screen.backend.count
        await screen.switchTo("test.app", title: "page B")
        try await pause(0.1)
        let after = await screen.backend.count
        XCTAssertEqual(after, before + 1)
        try await screen.stop()
    }

    func testALaterSwitchTakesThePlaceOfAWaitingTitle() {
        var limit = TitleChangeLimit()
        let start = Date(timeIntervalSince1970: 1000)
        limit.asked(for: window, at: start)
        limit.saw(signature("B"), at: start.addingTimeInterval(1))
        XCTAssertNotNil(limit.hold(event(window, id: 5), now: start.addingTimeInterval(1), interval: 5))
        XCTAssertNil(limit.captured(from: start.addingTimeInterval(1.05), settle: 0.15, for: event(nil, id: 4)))
        XCTAssertNotNil(limit.waiting)
        XCTAssertNil(limit.captured(from: start.addingTimeInterval(1.05), settle: 0.15, for: event(nil, id: 6)))
        XCTAssertNil(limit.waiting)
    }

    // MARK: - What macOS reports

    /// The window is looked up anew for each notification, so the limit rests on this.
    func testTheSameWindowLookedUpTwiceIsTheSame() {
        XCTAssertEqual(TitledWindow(element: AXUIElementCreateApplication(71)), window)
        XCTAssertNotEqual(otherWindow, window)
    }

    func testOnlyATitleNotificationCarriesItsWindow() async throws {
        let monitor = DisplaySwitchMonitor(
            displayMonitor: DisplayMonitor(),
            lookup: .init(
                hasPermission: { true }, frontApp: { CaptureAppSnapshot(name: "Test", bundleID: "test.app", pid: 71) },
                focusedWindow: { AXUIElementCreateApplication($0) }))
        let token = DisplaySwitchAXRegistry.shared.register(monitor)
        defer { DisplaySwitchAXRegistry.shared.unregister(token) }
        await monitor.listen(as: token)
        let (events, arrived) = AsyncStream<WindowChangeEvent>.makeStream()
        monitor.onWindowChange = { arrived.yield($0) }
        var next = events.makeAsyncIterator()
        for (name, expected) in [(kAXTitleChangedNotification, window), (kAXFocusedWindowChangedNotification, nil), (kAXMovedNotification, nil)] {
            DisplaySwitchAXRegistry.dispatch(refcon: UnsafeMutableRawPointer(bitPattern: token), notification: name)
            let event = await next.next()
            XCTAssertNotNil(event)
            XCTAssertEqual(event?.titleWindow, expected, name)
        }
    }

    // MARK: - Duplicates

    func testADuplicateIsNotConvertedAndCountsAsBefore() async throws {
        let screen = Rig(interval: 20)
        try await screen.start()
        for shade: UInt8 in [40, 40, 40, 200, 200] {
            await screen.backend.show(shade)
            try await screen.clickAndWait()
        }
        let (count, converted) = await (screen.backend.count, screen.backend.converted)
        let stats = await screen.manager.getStatistics()
        XCTAssertEqual(count, 5)
        XCTAssertEqual(converted, 2)
        XCTAssertEqual(stats.totalFramesCaptured, 5)
        XCTAssertEqual(stats.framesDeduped, 3)
        try await screen.stop()
    }

    func testEveryFrameIsConvertedWhenDuplicatesAreKept() async throws {
        let screen = Rig(interval: 20, adaptive: false)
        try await screen.start()
        for _ in 0..<3 { try await screen.clickAndWait() }
        let converted = await screen.backend.converted
        let stats = await screen.manager.getStatistics()
        XCTAssertEqual(converted, 3)
        XCTAssertEqual(stats.framesDeduped, 0)
        try await screen.stop()
    }

    /// A picture that could not be converted must not count as the last kept one, nor as one that was just taken.
    func testAFailedConversionLosesNothing() async throws {
        let screen = Rig(interval: 20, apart: 0.5)
        try await screen.start()
        try await screen.clickAndWait()
        try await pause(0.6)
        await screen.backend.show(40)
        await screen.backend.fail(true)
        try await screen.clickAndWait()
        await screen.backend.fail(false)
        // The same screen, and sooner than two pictures may follow each other.
        try await screen.clickAndWait()
        let (count, converted) = await (screen.backend.count, screen.backend.converted)
        let stats = await screen.manager.getStatistics()
        XCTAssertEqual(count, 3)
        XCTAssertEqual(converted, 2)
        XCTAssertEqual(stats.totalFramesCaptured, 2)
        XCTAssertEqual(stats.framesDeduped, 0)
        try await screen.stop()
    }

    // MARK: - Help

    private func capturesWhileTheTitleSpins(in window: TitledWindow?) async throws -> Int {
        let screen = Rig(interval: 0.3)
        try await screen.start()
        for step in 0..<24 {
            await screen.changeTitle("spinner \(step) \(step % 2 == 0 ? "a" : "b")", in: window)
            try await pause(0.05)
        }
        let count = await screen.backend.count
        try await screen.stop()
        return count
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds), clock: .continuous) }

    private func event(_ window: TitledWindow?, id: UInt64 = 1) -> WindowChangeEvent {
        WindowChangeEvent(id: id, source: .axActivation, observedAt: Date(), activatedApp: nil, workspaceFrontmostApp: nil, titleWindow: window)
    }

    private func signature(_ title: String) -> WindowChangeSignature {
        WindowChangeSignature(metadata: FrameMetadata(appBundleID: "test.app", windowName: title, displayID: 1))
    }
}

private extension DisplaySwitchMonitor {
    /// As if an observer had been installed.
    func listen(as token: UInt) { axToken = token }
}

/// A capture manager in a world without a screen.
private final class Rig: Sendable {
    let backend = Backend()
    let manager: CaptureManager
    private let switches = Switches()
    private let clicks = Clicks()
    private let titles: Titles
    private let config: CaptureConfig

    init(interval: Double, adaptive: Bool = true, lookup: Double = 0, apart: Double = 0.02) {
        titles = Titles(delay: lookup)
        config = CaptureConfig(
            captureIntervalSeconds: interval, adaptiveCaptureEnabled: adaptive, deduplicationThreshold: 0.9885, keepFramesOnMouseMovement: false,
            maxResolution: .hd1080, excludedAppBundleIDs: [], excludePrivateWindows: false, showCursor: true, captureOnWindowChange: true,
            captureOnMouseClick: true)
        manager = CaptureManager(
            config: config, cgWindowListCapture: backend, displayMonitor: Displays(), displaySwitchMonitor: switches, mouseClickMonitor: clicks,
            appInfoProvider: titles,
            schedulingConfiguration: CaptureSchedulingConfiguration(
                minimumInterCaptureInterval: apart, mouseClickSettleDelay: 0.005, windowChangeSettleDelay: 0.01, startWithImmediateIntervalCapture: false))
    }

    func start() async throws { try await manager.startCapture(config: config) }
    func stop() async throws { try await manager.stopCapture() }
    func click() async { await clicks.callback?() }

    /// Until the picture is taken, and a moment more, so that the next one is not too soon.
    func clickAndWait() async throws {
        let before = await backend.count
        await click()
        for _ in 0..<200 where await backend.count == before { try await Task.sleep(for: .milliseconds(10), clock: .continuous) }
        try await Task.sleep(for: .milliseconds(60), clock: .continuous)
    }

    func changeTitle(_ title: String, in window: TitledWindow?) async {
        await titles.set(title)
        await switches.send(window)
    }

    func switchTo(_ app: String, title: String) async {
        await titles.set(title, app: app)
        await backend.show(app: app)
        await switches.send(nil, activated: CaptureAppSnapshot(name: nil, bundleID: app, pid: 71))
    }
}

private actor Backend: ScreenCaptureBackend {
    private(set) var count = 0
    private(set) var converted = 0
    private var shade: UInt8 = 10
    private var app = "test.app"
    private var fails = false

    func show(_ shade: UInt8) { self.shade = shade }
    func show(app: String) { self.app = app }
    func fail(_ fails: Bool) { self.fails = fails }
    func startCapture(config: CaptureConfig, displayID: CGDirectDisplayID?) async throws {}
    func stopCapture() async throws {}
    func updateConfig(_ config: CaptureConfig) async throws {}
    func captureFrame(displayID: CGDirectDisplayID) async -> CapturedFrame? { nil }

    func captureScreen(displayID: CGDirectDisplayID) async -> CapturedScreen? {
        count += 1
        let data = Data(repeating: shade, count: 160 * 100 * 4)
        let image = CGImage(
            width: 160, height: 100, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        return CapturedScreen(
            frame: CapturedFrame(imageData: Data(), width: 160, height: 100, bytesPerRow: 640, metadata: FrameMetadata(appBundleID: app, displayID: displayID)),
            image: image)
    }

    func convert(_ screen: CapturedScreen) async -> CapturedFrame? {
        guard !fails else { return nil }
        converted += 1
        return CapturedFrame(
            timestamp: screen.frame.timestamp, imageData: Data(repeating: shade, count: 160 * 100 * 4), width: 160, height: 100, bytesPerRow: 640,
            metadata: screen.frame.metadata)
    }
}

private actor Displays: CaptureDisplayMonitoring {
    func getAvailableDisplays() async throws -> [DisplayInfo] { [] }
    func getFocusedDisplay() async throws -> DisplayInfo? { nil }
    func getActiveDisplayID() -> UInt32 { 1 }
    func getActiveDisplayIDWithPermissionStatus() -> (UInt32, Bool) { (1, true) }
}

private actor Switches: CaptureDisplaySwitchMonitoring {
    private var callback: (@Sendable (WindowChangeEvent) async -> Void)?
    private var last: UInt64 = 0

    func setOnDisplaySwitch(_ callback: (@Sendable (UInt32, UInt32) async -> Void)?) {}
    func setOnAccessibilityPermissionDenied(_ callback: (@Sendable () async -> Void)?) {}
    func setOnWindowChange(_ callback: (@Sendable (WindowChangeEvent) async -> Void)?) { self.callback = callback }
    func startMonitoring(initialDisplayID: UInt32) {}
    func stopMonitoring() async {}

    func send(_ window: TitledWindow?, activated app: CaptureAppSnapshot? = nil) async {
        last += 1
        await callback?(WindowChangeEvent(
            id: last, source: app == nil ? .axActivation : .appActivation, observedAt: Date(), activatedApp: app, workspaceFrontmostApp: app,
            titleWindow: window))
    }
}

private actor Clicks: CaptureMouseClickMonitoring {
    private(set) var callback: (@Sendable () async -> Void)?
    func setOnLeftMouseUp(_ callback: (@Sendable () async -> Void)?) { self.callback = callback }
    func startMonitoring() async -> Bool { true }
    func stopMonitoring() async {}
}

private actor Titles: CaptureAppInfoProviding {
    private var title = ""
    private var app = "test.app"
    private let delay: Double
    init(delay: Double) { self.delay = delay }
    func set(_ title: String, app: String? = nil) {
        self.title = title
        if let app { self.app = app }
    }

    func getFrontmostAppInfo(includeBrowserURL: Bool, preferredDisplayID: CGDirectDisplayID?) async -> FrameMetadata {
        if delay > 0 { try? await Task.sleep(for: .seconds(delay), clock: .continuous) }
        return FrameMetadata(appBundleID: app, windowName: title, displayID: 1)
    }
}
