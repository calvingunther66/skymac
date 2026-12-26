import Foundation
import CoreGraphics
import RecorderShared

struct CaptureAppSnapshot: Sendable {
    let name: String?
    let bundleID: String?
    let pid: pid_t

    var logDescription: String {
        "\(Self.debugField(name)) [\(Self.debugField(bundleID))] pid=\(pid)"
    }

    func matches(bundleID otherBundleID: String?, appName otherAppName: String?) -> Bool {
        if let bundleID = Self.normalized(bundleID),
           let otherBundleID = Self.normalized(otherBundleID) {
            return bundleID == otherBundleID
        }

        if let name = Self.normalized(name),
           let otherAppName = Self.normalized(otherAppName) {
            return name == otherAppName
        }

        return false
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func debugField(_ value: String?) -> String {
        normalized(value) ?? "nil"
    }
}

enum WindowChangeEventSource: String, Sendable {
    case appActivation = "app_activation"
    case axActivation = "ax_activation"
}

struct WindowChangeEvent: Sendable {
    let id: UInt64
    let source: WindowChangeEventSource
    let observedAt: Date
    let activatedApp: CaptureAppSnapshot?
    let workspaceFrontmostApp: CaptureAppSnapshot?
    /// The window in front, if all that macOS reported is a new title.
    var titleWindow: TitledWindow? = nil
}

struct WindowChangeSignature: Sendable, Equatable {
    let normalizedTitle: String?
    let normalizedBundleID: String?

    init(metadata: FrameMetadata) {
        self.normalizedTitle = Self.normalized(metadata.windowName)
        self.normalizedBundleID = Self.normalized(metadata.appBundleID)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }
}

protocol ScreenCaptureBackend: Actor {
    func startCapture(config: CaptureConfig, displayID: CGDirectDisplayID?) async throws
    func stopCapture() async throws
    func updateConfig(_ config: CaptureConfig) async throws
    func captureFrame(displayID: CGDirectDisplayID) async -> CapturedFrame?
    /// The same in two steps, so that a duplicate need not be converted.
    func captureScreen(displayID: CGDirectDisplayID) async -> CapturedScreen?
    func convert(_ screen: CapturedScreen) async -> CapturedFrame?
}

extension ScreenCaptureBackend {
    func captureScreen(displayID: CGDirectDisplayID) async -> CapturedScreen? {
        await captureFrame(displayID: displayID).map { CapturedScreen(frame: $0, image: nil) }
    }

    /// For a backend that gives finished frames. A frame without pixels must never pass for one.
    func convert(_ screen: CapturedScreen) async -> CapturedFrame? { screen.image == nil ? screen.frame : nil }
}

protocol CaptureDisplayMonitoring: Actor {
    func getAvailableDisplays() async throws -> [DisplayInfo]
    func getFocusedDisplay() async throws -> DisplayInfo?
    func getActiveDisplayID() -> UInt32
    func getActiveDisplayIDWithPermissionStatus() -> (UInt32, Bool)
}

protocol CaptureDisplaySwitchMonitoring: Actor {
    func setOnDisplaySwitch(_ callback: (@Sendable (UInt32, UInt32) async -> Void)?)
    func setOnAccessibilityPermissionDenied(_ callback: (@Sendable () async -> Void)?)
    func setOnWindowChange(_ callback: (@Sendable (WindowChangeEvent) async -> Void)?)
    func startMonitoring(initialDisplayID: UInt32)
    func stopMonitoring() async
}

protocol CaptureMouseClickMonitoring: Actor {
    func setOnLeftMouseUp(_ callback: (@Sendable () async -> Void)?)
    func startMonitoring() async -> Bool
    func stopMonitoring() async
}

/// Input-event logging as seen by `CaptureManager` (an actor so tests can substitute a fake).
protocol CaptureInputEventMonitoring: Actor {
    func setHandlers(
        onMouseDown: (@Sendable (InputMouseDown) async -> Void)?,
        onActionCompleted: (@Sendable (InputEventDraft) async -> Void)?,
        onEvent: (@Sendable (InputEvent) async -> Void)?
    )
    func updatePrivacyPolicy(_ policy: InputPrivacyPolicy)
    func drainStats() -> InputEventStats
    func startMonitoring() async -> Bool
    func stopMonitoring() async
}

/// What happened to the capture forced on mouse-down.
public enum InputPreCaptureOutcome: String, Sendable {
    /// Captured and kept; `keptFrameTimestampMs` identifies the stored frame exactly.
    case captured
    /// Captured but identical to the last kept frame, so no new frame row exists.
    case deduped
    /// Another capture was already executing, or the request was replaced.
    case dropped
    /// The capture backend returned no frame (blocked state, error).
    case failed
}

public struct InputPreCaptureResult: Sendable {
    /// The mouse-down `tsMs` that requested the capture (matches `InputEvent.tsMs` of the click).
    public let requestMs: Int64
    public let outcome: InputPreCaptureOutcome
    /// `frame.createdAt` of the stored frame, same clock/truncation as the database. Only for `.captured`.
    public let keptFrameTimestampMs: Int64?

    public init(requestMs: Int64, outcome: InputPreCaptureOutcome, keptFrameTimestampMs: Int64?) {
        self.requestMs = requestMs
        self.outcome = outcome
        self.keptFrameTimestampMs = keptFrameTimestampMs
    }
}

protocol CaptureAppInfoProviding: Sendable {
    func getFrontmostAppInfo(
        includeBrowserURL: Bool,
        preferredDisplayID: CGDirectDisplayID?
    ) async -> FrameMetadata
}

struct CaptureSchedulingConfiguration: Sendable {
    let minimumInterCaptureInterval: TimeInterval
    let mouseClickSettleDelay: TimeInterval
    let windowChangeSettleDelay: TimeInterval
    let startWithImmediateIntervalCapture: Bool

    static let production = CaptureSchedulingConfiguration(
        minimumInterCaptureInterval: 0.3,
        mouseClickSettleDelay: 0.15,
        windowChangeSettleDelay: 0.15,
        startWithImmediateIntervalCapture: true
    )
}

public enum MouseClickCaptureOutcome: String, Sendable {
    case captured
    case debounced
    case superseded
    case monitorUnavailable = "monitor_unavailable"
    case deduped
}

/// Main coordinator for screen capture
/// Implements CaptureProtocol from Shared/Protocols
public actor CaptureManager: CaptureProtocol {
    private static let automaticTriggerConfigurationErrorReason =
        "At least one automatic capture trigger must be enabled."
    private static let activationAgreementTimeout: TimeInterval = 0.15

    private enum CaptureTrigger: Sendable, Equatable {
        /// Forced on mouse-down while input logging is on: the "pressed" frame.
        case inputPre
        /// Settled capture after a logged action (click, scroll, shortcut, typing burst).
        case inputPost
        case mouseClick
        case windowChange
        case interval

        var priority: Int {
            switch self {
            case .inputPre: return 4
            case .inputPost: return 3
            case .mouseClick: return 3
            case .windowChange: return 2
            case .interval: return 1
            }
        }

        func settleDelay(using configuration: CaptureSchedulingConfiguration) -> TimeInterval {
            switch self {
            case .inputPre:
                return 0
            case .inputPost:
                return configuration.mouseClickSettleDelay
            case .mouseClick:
                return configuration.mouseClickSettleDelay
            case .windowChange:
                return configuration.windowChangeSettleDelay
            case .interval:
                return 0
            }
        }

    }

    private struct PendingCapture: Sendable {
        let trigger: CaptureTrigger
        let fireTime: Date
        let windowChangeEvent: WindowChangeEvent?
        let windowChangeSignature: WindowChangeSignature?
        /// For `.inputPre`: the mouse-down `tsMs` this capture answers.
        var inputRequestMs: Int64? = nil
    }

    private let cgWindowListCapture: any ScreenCaptureBackend
    private let displayMonitor: any CaptureDisplayMonitoring
    private let displaySwitchMonitor: any CaptureDisplaySwitchMonitoring
    private let mouseClickMonitor: any CaptureMouseClickMonitoring
    private let inputEventMonitor: any CaptureInputEventMonitoring
    private let deduplicator: FrameDeduplicator
    private let appInfoProvider: any CaptureAppInfoProviding
    private let schedulingConfiguration: CaptureSchedulingConfiguration
    private let now: @Sendable () -> Date

    private var currentConfig: CaptureConfig
    private var lastKeptFrame: FrameSamples?
    /// The same frame before its conversion.
    private let lastKeptScreen = RawScreenSamples()
    private var lastKeptMousePosition: CGPoint?
    private var _isCapturing = false

    private var dedupedFrameContinuation: AsyncStream<CapturedFrame>.Continuation?
    private var _frameStream: AsyncStream<CapturedFrame>?

    private var stats = CaptureStatistics(
        totalFramesCaptured: 0,
        framesDeduped: 0,
        averageFrameSizeBytes: 0,
        captureStartTime: nil,
        lastFrameTime: nil
    )
    private var totalCapturedBytes: Int64 = 0

    private var hasShownAccessibilityWarning = false
    private var hasReportedMouseMonitorUnavailable = false
    private var mouseClickMonitoringNeedsRetry = false
    private var inputEventMonitoringNeedsRetry = false

    private var lastAcceptedWindowChangeSignature: WindowChangeSignature?
    private var isWindowChangeEvaluationInFlight = false
    private var latestWindowChangeEvent: WindowChangeEvent?
    private var evaluatedWindowChangeEvent: WindowChangeEvent?
    private var titleLimit = TitleChangeLimit()
    private var waitingTitleTask: Task<Void, Never>?
    private var deferredDisplaySyncTask: Task<Void, Never>?
    private var scheduledCaptureTask: Task<Void, Never>?
    private var pendingCapture: PendingCapture?
    private var lastActualCaptureTime: Date?
    /// Time of the last capture that counts toward the refractory window. Identical to
    /// `lastActualCaptureTime` except that forced mouse-down (`.inputPre`) captures do not move it,
    /// so a pre-click frame cannot swallow the settled post-click capture 230ms later.
    private var lastRefractoryAnchorTime: Date?
    private var currentCaptureDisplayID: UInt32?
    private var isCaptureExecutionInFlight = false
    private static let dedupedFrameBufferLimit = 8
    private static let memoryLedgerCurrentFrameTag = "capture.stream.currentFrame"
    private static let memoryLedgerLastKeptFrameTag = "capture.dedup.lastKeptFrame"
    private static let memoryLedgerSummaryIntervalSeconds: TimeInterval = 5

    nonisolated(unsafe) public var onAccessibilityPermissionWarning: (() -> Void)?
    nonisolated(unsafe) public var onCaptureStopped: (@Sendable () async -> Void)?
    nonisolated(unsafe) public var onCaptureObserved: (@Sendable (Date, String) async -> Void)?
    nonisolated(unsafe) public var onMouseClickCaptureOutcome: (@Sendable (MouseClickCaptureOutcome, Date) async -> Void)?
    /// A user action (click, scroll, shortcut, typing burst) that passed the privacy checks.
    nonisolated(unsafe) public var onInputEvent: (@Sendable (InputEvent) async -> Void)?
    /// Result of the capture forced on a mouse-down, including the stored frame's exact timestamp.
    nonisolated(unsafe) public var onInputPreCaptureOutcome: (@Sendable (InputPreCaptureResult) async -> Void)?

    public init(config: CaptureConfig = .default) {
        let displayMonitor = DisplayMonitor()
        self.currentConfig = config
        self.cgWindowListCapture = CGWindowListCapture()
        self.displayMonitor = displayMonitor
        self.displaySwitchMonitor = DisplaySwitchMonitor(displayMonitor: displayMonitor)
        self.mouseClickMonitor = MouseClickMonitor()
        self.inputEventMonitor = InputEventMonitor(
            contextProvider: LiveInputContextProvider(),
            policy: InputPrivacyPolicy(config: config)
        )
        self.deduplicator = FrameDeduplicator()
        self.appInfoProvider = AppInfoProvider()
        self.schedulingConfiguration = .production
        self.now = { Date() }
    }

    init(
        config: CaptureConfig,
        cgWindowListCapture: any ScreenCaptureBackend,
        displayMonitor: any CaptureDisplayMonitoring,
        displaySwitchMonitor: any CaptureDisplaySwitchMonitoring,
        mouseClickMonitor: any CaptureMouseClickMonitoring,
        inputEventMonitor: (any CaptureInputEventMonitoring)? = nil,
        deduplicator: FrameDeduplicator = FrameDeduplicator(),
        appInfoProvider: any CaptureAppInfoProviding = AppInfoProvider(),
        schedulingConfiguration: CaptureSchedulingConfiguration = .production,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.currentConfig = config
        self.cgWindowListCapture = cgWindowListCapture
        self.displayMonitor = displayMonitor
        self.displaySwitchMonitor = displaySwitchMonitor
        self.mouseClickMonitor = mouseClickMonitor
        self.inputEventMonitor = inputEventMonitor ?? InputEventMonitor(
            contextProvider: LiveInputContextProvider(),
            policy: InputPrivacyPolicy(config: config)
        )
        self.deduplicator = deduplicator
        self.appInfoProvider = appInfoProvider
        self.schedulingConfiguration = schedulingConfiguration
        self.now = now
    }

    public func hasPermission() async -> Bool {
        await PermissionChecker.hasScreenRecordingPermission()
    }

    public func requestPermission() async -> Bool {
        await PermissionChecker.requestPermission()
    }

    public func startCapture(config: CaptureConfig) async throws {
        guard !_isCapturing else { return }
        try validateCaptureConfiguration(config)

        guard await hasPermission() else {
            throw CaptureError.permissionDenied
        }

        self.currentConfig = config

        let (dedupedStream, dedupedContinuation) = AsyncStream<CapturedFrame>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.dedupedFrameBufferLimit)
        )
        self.dedupedFrameContinuation = dedupedContinuation
        self._frameStream = dedupedStream

        let activeDisplayID = await displayMonitor.getActiveDisplayID()
        currentCaptureDisplayID = activeDisplayID

        try await cgWindowListCapture.startCapture(
            config: config,
            displayID: activeDisplayID
        )

        _isCapturing = true
        resetCaptureState()

        await startDisplaySwitchMonitoring(initialDisplayID: activeDisplayID)
        await configureMouseClickMonitoring(enabled: config.captureOnMouseClick)
        await configureInputEventMonitoring(enabled: config.inputEventLoggingEnabled)

        if intervalCaptureEnabled(), schedulingConfiguration.startWithImmediateIntervalCapture {
            enqueueCapture(trigger: .interval, requestedAt: now())
        } else if intervalCaptureEnabled() {
            scheduleNextIntervalCapture(from: now())
        }
    }

    public func stopCapture() async throws {
        guard _isCapturing else { return }

        _isCapturing = false

        scheduledCaptureTask?.cancel()
        scheduledCaptureTask = nil
        isWindowChangeEvaluationInFlight = false
        latestWindowChangeEvent = nil
        deferredDisplaySyncTask?.cancel()
        deferredDisplaySyncTask = nil
        pendingCapture = nil
        forgetTitleChanges()

        await displaySwitchMonitor.stopMonitoring()
        await mouseClickMonitor.stopMonitoring()
        // Stop first: it flushes any open scroll/typing burst through the still-installed handlers.
        await inputEventMonitor.stopMonitoring()
        await inputEventMonitor.setHandlers(onMouseDown: nil, onActionCompleted: nil, onEvent: nil)
        try await cgWindowListCapture.stopCapture()

        dedupedFrameContinuation?.finish()
        dedupedFrameContinuation = nil
        _frameStream = nil

        lastKeptScreen.forget()
        lastKeptFrame = nil
        lastKeptMousePosition = nil
        lastAcceptedWindowChangeSignature = nil
        updateCaptureMemoryLedger(currentFrameBytes: 0)
        currentCaptureDisplayID = nil
        lastActualCaptureTime = nil
        lastRefractoryAnchorTime = nil
        totalCapturedBytes = 0
        hasShownAccessibilityWarning = false
        hasReportedMouseMonitorUnavailable = false
        isCaptureExecutionInFlight = false
    }

    public var isCapturing: Bool {
        _isCapturing
    }

    public var frameStream: AsyncStream<CapturedFrame> {
        if let stream = _frameStream {
            return stream
        }

        let (stream, continuation) = AsyncStream<CapturedFrame>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.dedupedFrameBufferLimit)
        )
        self.dedupedFrameContinuation = continuation
        self._frameStream = stream
        return stream
    }

    public func updateConfig(_ config: CaptureConfig) async throws {
        try await applyConfigUpdate(config)
    }

    public func updateConfig(
        _ transform: @Sendable (CaptureConfig) -> CaptureConfig
    ) async throws {
        try await applyConfigUpdate(transform(currentConfig))
    }

    private func applyConfigUpdate(_ config: CaptureConfig) async throws {
        try validateCaptureConfiguration(config)
        currentConfig = config

        if _isCapturing {
            try await cgWindowListCapture.updateConfig(config)
            await configureMouseClickMonitoring(enabled: config.captureOnMouseClick)
            await inputEventMonitor.updatePrivacyPolicy(InputPrivacyPolicy(config: config))
            await configureInputEventMonitoring(enabled: config.inputEventLoggingEnabled)
            cancelDisabledPendingRequestIfNeeded()
            scheduleNextIntervalCapture(from: lastActualCaptureTime ?? now())
        }
    }

    public func getConfig() async -> CaptureConfig { currentConfig }

    public func getAvailableDisplays() async throws -> [DisplayInfo] {
        try await displayMonitor.getAvailableDisplays()
    }

    public func getFocusedDisplay() async throws -> DisplayInfo? {
        try await displayMonitor.getFocusedDisplay()
    }

    public func getStatistics() -> CaptureStatistics {
        stats
    }

    private func validateCaptureConfiguration(_ config: CaptureConfig) throws {
        guard config.captureIntervalSeconds > 0 || config.captureOnWindowChange || config.captureOnMouseClick else {
            throw CaptureError.invalidConfiguration(
                reason: Self.automaticTriggerConfigurationErrorReason
            )
        }
    }

    private func resetCaptureState() {
        scheduledCaptureTask?.cancel()
        scheduledCaptureTask = nil
        pendingCapture = nil
        isWindowChangeEvaluationInFlight = false
        latestWindowChangeEvent = nil
        deferredDisplaySyncTask?.cancel()
        deferredDisplaySyncTask = nil
        forgetTitleChanges()
        lastKeptScreen.forget()
        lastKeptFrame = nil
        lastKeptMousePosition = nil
        lastAcceptedWindowChangeSignature = nil
        updateCaptureMemoryLedger(currentFrameBytes: 0)
        totalCapturedBytes = 0
        lastActualCaptureTime = nil
        lastRefractoryAnchorTime = nil
        hasShownAccessibilityWarning = false
        hasReportedMouseMonitorUnavailable = false
        mouseClickMonitoringNeedsRetry = false
        inputEventMonitoringNeedsRetry = false
        isCaptureExecutionInFlight = false
        stats = CaptureStatistics(
            totalFramesCaptured: 0,
            framesDeduped: 0,
            averageFrameSizeBytes: 0,
            captureStartTime: now(),
            lastFrameTime: nil
        )
    }

    private func startDisplaySwitchMonitoring(initialDisplayID: UInt32) async {
        await displaySwitchMonitor.setOnDisplaySwitch { [weak self] oldDisplayID, newDisplayID in
            await self?.handleDisplaySwitch(from: oldDisplayID, to: newDisplayID)
        }
        await displaySwitchMonitor.setOnAccessibilityPermissionDenied { [weak self] in
            await self?.handleAccessibilityPermissionDenied()
        }
        await displaySwitchMonitor.setOnWindowChange { [weak self] event in
            await self?.handleWindowChange(event)
        }
        await displaySwitchMonitor.startMonitoring(initialDisplayID: initialDisplayID)
    }

    private func configureMouseClickMonitoring(enabled: Bool) async {
        if enabled && _isCapturing {
            await mouseClickMonitor.setOnLeftMouseUp { [weak self] in
                await self?.handleMouseClick()
            }
            let hasFullCoverage = await mouseClickMonitor.startMonitoring()
            if hasFullCoverage {
                hasReportedMouseMonitorUnavailable = false
                mouseClickMonitoringNeedsRetry = false
            } else if !hasReportedMouseMonitorUnavailable {
                mouseClickMonitoringNeedsRetry = true
                hasReportedMouseMonitorUnavailable = true
                reportMouseClickOutcome(.monitorUnavailable)
            } else {
                mouseClickMonitoringNeedsRetry = true
            }
        } else {
            await mouseClickMonitor.setOnLeftMouseUp(nil)
            await mouseClickMonitor.stopMonitoring()
            hasReportedMouseMonitorUnavailable = false
            mouseClickMonitoringNeedsRetry = false
        }
    }

    public func retryMouseClickMonitoringIfNeeded() async {
        guard _isCapturing else { return }
        guard currentConfig.captureOnMouseClick else { return }
        guard mouseClickMonitoringNeedsRetry else { return }

        await configureMouseClickMonitoring(enabled: true)
    }

    public func suspendMouseClickMonitoringForPermissionLoss() async {
        guard _isCapturing else { return }
        guard currentConfig.captureOnMouseClick else { return }

        mouseClickMonitoringNeedsRetry = true
        await mouseClickMonitor.stopMonitoring()
    }

    private func configureInputEventMonitoring(enabled: Bool) async {
        if enabled && _isCapturing {
            await inputEventMonitor.updatePrivacyPolicy(InputPrivacyPolicy(config: currentConfig))
            await inputEventMonitor.setHandlers(
                onMouseDown: { [weak self] down in
                    await self?.handleInputMouseDown(down)
                },
                onActionCompleted: { [weak self] draft in
                    await self?.handleInputActionCompleted(draft)
                },
                onEvent: { [weak self] event in
                    await self?.forwardInputEvent(event)
                }
            )
            let started = await inputEventMonitor.startMonitoring()
            inputEventMonitoringNeedsRetry = !started
        } else {
            await inputEventMonitor.stopMonitoring()
            await inputEventMonitor.setHandlers(onMouseDown: nil, onActionCompleted: nil, onEvent: nil)
            inputEventMonitoringNeedsRetry = false
        }
    }

    public func retryInputEventMonitoringIfNeeded() async {
        guard _isCapturing else { return }
        guard currentConfig.inputEventLoggingEnabled else { return }
        guard inputEventMonitoringNeedsRetry else { return }

        await configureInputEventMonitoring(enabled: true)
    }

    public func suspendInputEventMonitoringForPermissionLoss() async {
        guard _isCapturing else { return }
        guard currentConfig.inputEventLoggingEnabled else { return }

        inputEventMonitoringNeedsRetry = true
        await inputEventMonitor.stopMonitoring()
    }

    /// Counters accumulated since the last drain (feeds the `inputEventLogged` metric).
    public func drainInputEventStats() async -> InputEventStats {
        await inputEventMonitor.drainStats()
    }

    /// Mouse-down: grab the frame as the user saw it, bypassing the refractory window.
    private func handleInputMouseDown(_ down: InputMouseDown) async {
        guard _isCapturing else { return }
        guard currentConfig.inputEventLoggingEnabled else { return }

        enqueueCapture(PendingCapture(
            trigger: .inputPre,
            fireTime: now(),
            windowChangeEvent: nil,
            windowChangeSignature: nil,
            inputRequestMs: down.tsMs
        ))
    }

    /// An action finished: request a settled capture so the event has a "post" frame, unless the
    /// existing click-capture path already will.
    private func handleInputActionCompleted(_ draft: InputEventDraft) async {
        guard _isCapturing else { return }
        guard currentConfig.inputEventLoggingEnabled else { return }

        if draft.kind == .click, draft.button == .left, currentConfig.captureOnMouseClick {
            return
        }

        let endedAt = Date(timeIntervalSince1970: Double(draft.endTsMs) / 1000)
        enqueueCapture(trigger: .inputPost, requestedAt: max(endedAt, now().addingTimeInterval(-1)))
    }

    private func forwardInputEvent(_ event: InputEvent) async {
        guard currentConfig.inputEventLoggingEnabled else { return }
        await onInputEvent?(event)
    }

    private func reportInputPreOutcome(
        requestMs: Int64?,
        _ outcome: InputPreCaptureOutcome,
        keptFrameTimestampMs: Int64? = nil
    ) {
        guard let requestMs, let onInputPreCaptureOutcome else { return }
        let result = InputPreCaptureResult(
            requestMs: requestMs,
            outcome: outcome,
            keptFrameTimestampMs: keptFrameTimestampMs
        )
        Task {
            await onInputPreCaptureOutcome(result)
        }
    }

    private func handleMouseClick() async {
        guard _isCapturing else { return }
        guard currentConfig.captureOnMouseClick else { return }

        enqueueCapture(trigger: .mouseClick, requestedAt: now())
    }

    private func handleWindowChange(_ event: WindowChangeEvent) async {
        guard _isCapturing else { return }
        guard currentConfig.captureOnWindowChange else { return }

        // A new title must not take the place of a switch that was not dealt with yet.
        var event = event
        if let replaced = latestWindowChangeEvent ?? evaluatedWindowChangeEvent, replaced.titleWindow == nil {
            event.titleWindow = nil
        }
        latestWindowChangeEvent = event

        guard !isWindowChangeEvaluationInFlight else {
            return
        }

        isWindowChangeEvaluationInFlight = true
        defer {
            isWindowChangeEvaluationInFlight = false
        }

        while let eventToEvaluate = latestWindowChangeEvent {
            latestWindowChangeEvent = nil
            evaluatedWindowChangeEvent = eventToEvaluate
            await evaluateWindowChange(eventToEvaluate)
            evaluatedWindowChangeEvent = nil
        }
    }

    private func evaluateWindowChange(_ event: WindowChangeEvent) async {
        guard _isCapturing else { return }
        guard currentConfig.captureOnWindowChange else { return }

        await syncCaptureDisplayIfNeeded()
        guard !hasQueuedNewerWindowChangeEvent(overriding: event) else { return }

        let currentMetadata = await appInfoProvider.getFrontmostAppInfo(
            includeBrowserURL: false,
            preferredDisplayID: nil
        )
        guard _isCapturing else { return }
        guard !hasQueuedNewerWindowChangeEvent(overriding: event) else { return }

        let decisionMetadata: FrameMetadata
        switch event.source {
        case .appActivation:
            let expectedApp = event.activatedApp ?? event.workspaceFrontmostApp
            let matchesExpected = expectedApp.map {
                $0.matches(bundleID: currentMetadata.appBundleID, appName: currentMetadata.appName)
            } ?? true

            if let expectedApp, !matchesExpected {
                let maxWaitSeconds = Self.activationAgreementTimeout
                let deadline = now().addingTimeInterval(maxWaitSeconds)
                let pollInterval = max(0.01, min(0.05, maxWaitSeconds / 6))
                guard let agreedMetadata = await waitForExpectedAppMatch(
                    expectedApp,
                    pollInterval: pollInterval,
                    deadline: deadline,
                    supersededBy: event
                ) else {
                    return
                }
                guard _isCapturing else { return }
                guard !hasQueuedNewerWindowChangeEvent(overriding: event) else { return }
                decisionMetadata = agreedMetadata
            } else {
                decisionMetadata = currentMetadata
            }
        case .axActivation:
            decisionMetadata = currentMetadata
        }

        let decisionSignature = WindowChangeSignature(metadata: decisionMetadata)
        titleLimit.saw(decisionSignature, at: now())
        guard !shouldSuppressWindowChangeCapture(for: decisionSignature) else {
            return
        }
        guard !hasQueuedNewerWindowChangeEvent(overriding: event) else { return }

        if event.source == .appActivation {
            enqueueCapture(
                trigger: .windowChange,
                fireTime: now(),
                windowChangeEvent: event,
                windowChangeSignature: decisionSignature
            )
        } else if let dueAt = titleLimit.hold(event, now: now(), interval: currentConfig.captureIntervalSeconds) {
            // Each change can be due at another time than the one before it.
            waitingTitleTask?.cancel()
            waitingTitleTask = nil
            captureWaitingTitle(at: dueAt)
        } else {
            let accepted = enqueueCapture(
                trigger: .windowChange,
                requestedAt: now(),
                windowChangeEvent: event,
                windowChangeSignature: decisionSignature
            )
            if accepted, let window = event.titleWindow { titleLimit.asked(for: window, at: now()) }
        }
    }

    /// Asks for the picture of the last title change when it is due. Memory pressure and heat do not stretch this one.
    private func captureWaitingTitle(at dueAt: Date) {
        guard waitingTitleTask == nil else { return }
        waitingTitleTask = Task { [weak self] in
            guard let self else { return }
            let delay = dueAt.timeIntervalSince(self.now())
            if delay > 0 { try? await Task.sleep(for: Self.sleepDuration(seconds: delay), clock: .continuous) }
            guard !Task.isCancelled else { return }
            await self.captureWaitingTitleNow()
        }
    }

    private func captureWaitingTitleNow() {
        waitingTitleTask = nil
        guard _isCapturing, currentConfig.captureOnWindowChange, let waiting = titleLimit.waiting else { return }
        // Another change came just as this one was due.
        guard now() >= waiting.due else { return captureWaitingTitle(at: waiting.due) }
        let settled = lastRefractoryAnchorTime?.addingTimeInterval(schedulingConfiguration.minimumInterCaptureInterval) ?? .distantPast
        // Another picture is being taken or was just taken. It may show the title, and otherwise this one comes next.
        guard !isCaptureExecutionInFlight, now() >= settled else {
            captureWaitingTitle(at: max(settled, now().addingTimeInterval(max(schedulingConfiguration.minimumInterCaptureInterval, 0.01))))
            return
        }
        if let window = waiting.event.titleWindow { titleLimit.asked(for: window, at: now()) }
        // Without a signature: by now the window may show another title than the one that waited.
        enqueueCapture(trigger: .windowChange, fireTime: now(), windowChangeEvent: waiting.event)
        // It waits until a picture shows it.
        captureWaitingTitle(at: now().addingTimeInterval(max(currentConfig.captureIntervalSeconds, 0.3)))
    }

    private func forgetTitleChanges() {
        waitingTitleTask?.cancel()
        waitingTitleTask = nil
        titleLimit = TitleChangeLimit()
        evaluatedWindowChangeEvent = nil
    }

    @discardableResult
    private func enqueueCapture(
        trigger: CaptureTrigger,
        requestedAt: Date,
        windowChangeEvent: WindowChangeEvent? = nil,
        windowChangeSignature: WindowChangeSignature? = nil
    ) -> Bool {
        let fireTime = requestedAt.addingTimeInterval(
            trigger.settleDelay(using: schedulingConfiguration)
        )
        return enqueueCapture(
            trigger: trigger,
            fireTime: fireTime,
            windowChangeEvent: windowChangeEvent,
            windowChangeSignature: windowChangeSignature
        )
    }

    @discardableResult
    private func enqueueCapture(
        trigger: CaptureTrigger,
        fireTime: Date,
        windowChangeEvent: WindowChangeEvent? = nil,
        windowChangeSignature: WindowChangeSignature? = nil
    ) -> Bool {
        let capture = PendingCapture(
            trigger: trigger,
            fireTime: fireTime,
            windowChangeEvent: windowChangeEvent,
            windowChangeSignature: windowChangeSignature
        )
        return enqueueCapture(capture)
    }

    /// False if the request was dropped.
    @discardableResult
    private func enqueueCapture(
        _ capture: PendingCapture,
        bypassRefractoryDrop: Bool = false
    ) -> Bool {
        guard _isCapturing else { return false }
        guard !shouldDropRequestDuringRefractory(
            capture,
            bypassRefractoryDrop: bypassRefractoryDrop
        ) else {
            if capture.trigger == .mouseClick {
                reportMouseClickOutcome(.debounced)
            }
            if capture.trigger == .inputPre {
                reportInputPreOutcome(requestMs: capture.inputRequestMs, .dropped)
            }
            return false
        }

        if let existing = pendingCapture {
            guard shouldReplacePendingCapture(existing: existing, with: capture) else {
                if capture.trigger == .inputPre {
                    reportInputPreOutcome(requestMs: capture.inputRequestMs, .dropped)
                }
                return false
            }

            if existing.trigger == .mouseClick {
                reportMouseClickOutcome(.superseded)
            }
            if existing.trigger == .inputPre {
                reportInputPreOutcome(requestMs: existing.inputRequestMs, .dropped)
            }
        }

        pendingCapture = capture
        reschedulePendingCaptureTask()
        return true
    }

    private func shouldReplacePendingCapture(
        existing: PendingCapture,
        with incoming: PendingCapture
    ) -> Bool {
        if incoming.trigger.priority > existing.trigger.priority {
            return true
        }
        if incoming.trigger.priority < existing.trigger.priority {
            return false
        }
        return incoming.fireTime >= existing.fireTime
    }

    private func reschedulePendingCaptureTask() {
        scheduledCaptureTask?.cancel()
        scheduledCaptureTask = nil

        guard let capture = pendingCapture else { return }

        scheduledCaptureTask = Task { [weak self] in
            guard let self else { return }

            let delay = capture.fireTime.timeIntervalSince(self.now())
            if delay > 0 {
                try? await Task.sleep(for: Self.sleepDuration(seconds: delay), clock: .continuous)
            }
            guard !Task.isCancelled else { return }
            await self.executePendingCapture()
        }
    }

    private func executePendingCapture() async {
        guard let capture = pendingCapture else { return }
        guard !isCaptureExecutionInFlight else { return }

        pendingCapture = nil
        scheduledCaptureTask = nil
        isCaptureExecutionInFlight = true
        defer {
            isCaptureExecutionInFlight = false
            if _isCapturing {
                reschedulePendingCaptureTask()
            }
        }

        if capture.trigger == .windowChange {
            await syncCaptureDisplayIfNeeded()
        }

        let captureAttemptStartedAt = now()
        let displayID = await displayIDForCapture(trigger: capture.trigger)
        currentCaptureDisplayID = displayID

        var screen = await cgWindowListCapture.captureScreen(displayID: displayID)
        let captureAttemptCompletedAt = now()
        let before = (lastActualCaptureTime, lastRefractoryAnchorTime, lastAcceptedWindowChangeSignature)
        var captured = false
        if screen != nil {
            lastActualCaptureTime = captureAttemptCompletedAt
            if capture.trigger != .inputPre {
                lastRefractoryAnchorTime = captureAttemptCompletedAt
            }
            if let windowChangeEvent = capture.windowChangeEvent {
                let shouldDropFrame = shouldDropWindowChangeCapture(
                    event: windowChangeEvent,
                    capturedMetadata: screen!.frame.metadata
                )
                if shouldDropFrame {
                    scheduleNextIntervalCapture(from: captureAttemptCompletedAt)
                    if capture.trigger == .windowChange {
                        await syncCaptureDisplayIfNeeded()
                        scheduleDisplaySyncCheck()
                    }
                    return
                }
            }
            if let windowChangeSignature = capture.windowChangeSignature {
                lastAcceptedWindowChangeSignature = windowChangeSignature
            }
            captured = await handleCapturedScreen(&screen!, trigger: capture.trigger, inputRequestMs: capture.inputRequestMs)
            // A picture that could not be converted is no picture.
            if !captured { (lastActualCaptureTime, lastRefractoryAnchorTime, lastAcceptedWindowChangeSignature) = before }
        }
        if captured {
            let shown = titleLimit.captured(
                from: captureAttemptStartedAt, settle: schedulingConfiguration.windowChangeSettleDelay, for: capture.windowChangeEvent)
            if capture.windowChangeSignature == nil, let shown { lastAcceptedWindowChangeSignature = shown }
            scheduleNextIntervalCapture(from: captureAttemptCompletedAt)
        } else {
            if capture.windowChangeEvent?.titleWindow != nil { titleLimit.failed() }
            if capture.trigger == .inputPre {
                reportInputPreOutcome(requestMs: capture.inputRequestMs, .failed)
            }
            scheduleNextIntervalCapture(from: max(captureAttemptStartedAt, captureAttemptCompletedAt))
        }

        if capture.trigger == .windowChange {
            await syncCaptureDisplayIfNeeded()
            scheduleDisplaySyncCheck()
        }
    }

    private func displayIDForCapture(trigger: CaptureTrigger) async -> UInt32 {
        switch trigger {
        case .inputPre, .inputPost, .mouseClick:
            let (activeDisplayID, hasPermission) = await displayMonitor.getActiveDisplayIDWithPermissionStatus()
            if hasPermission {
                return activeDisplayID
            }
            if let currentCaptureDisplayID {
                return currentCaptureDisplayID
            }
            return activeDisplayID
        case .windowChange, .interval:
            if let currentCaptureDisplayID {
                return currentCaptureDisplayID
            }
            return await displayMonitor.getActiveDisplayID()
        }
    }

    private func scheduleNextIntervalCapture(from referenceTime: Date) {
        guard _isCapturing else { return }
        guard intervalCaptureEnabled() else { return }

        // Scale capture interval based on system resource pressure
        var interval = currentConfig.captureIntervalSeconds
        let pressureLevel = ResourcePressureMonitor.shared.currentLevel
        switch pressureLevel {
        case .critical:
            interval *= 5.0 // e.g. 2s → 10s under critical pressure
        case .elevated:
            interval *= 2.5 // e.g. 2s → 5s under elevated pressure
        case .nominal:
            break
        }

        let capture = PendingCapture(
            trigger: .interval,
            fireTime: referenceTime.addingTimeInterval(interval),
            windowChangeEvent: nil,
            windowChangeSignature: nil
        )
        enqueueCapture(capture, bypassRefractoryDrop: true)
    }

    private func waitForExpectedAppMatch(
        _ expectedApp: CaptureAppSnapshot,
        pollInterval: TimeInterval,
        deadline: Date,
        supersededBy event: WindowChangeEvent
    ) async -> FrameMetadata? {
        while now() < deadline {
            if hasQueuedNewerWindowChangeEvent(overriding: event) {
                return nil
            }
            if Task.isCancelled { return nil }
            let metadata = await appInfoProvider.getFrontmostAppInfo(
                includeBrowserURL: false,
                preferredDisplayID: nil
            )
            if hasQueuedNewerWindowChangeEvent(overriding: event) {
                return nil
            }
            if expectedApp.matches(bundleID: metadata.appBundleID, appName: metadata.appName) {
                return metadata
            }
            let remaining = deadline.timeIntervalSince(now())
            let sleepSeconds = min(pollInterval, max(remaining, 0))
            if sleepSeconds > 0 {
                try? await Task.sleep(for: Self.sleepDuration(seconds: sleepSeconds), clock: .continuous)
            }
        }
        return nil
    }

    private func shouldDropRequestDuringRefractory(
        _ capture: PendingCapture,
        bypassRefractoryDrop: Bool = false
    ) -> Bool {
        guard bypassRefractoryDrop || !isCaptureExecutionInFlight else {
            return true
        }
        // The mouse-down capture exists to grab the screen *now*; it still yields to a capture that
        // is already executing (above) but not to the refractory window.
        if capture.trigger == .inputPre {
            return false
        }
        guard let lastRefractoryAnchorTime else {
            return false
        }

        let refractoryEndsAt = lastRefractoryAnchorTime.addingTimeInterval(
            schedulingConfiguration.minimumInterCaptureInterval
        )
        return capture.fireTime < refractoryEndsAt
    }

    private func cancelDisabledPendingRequestIfNeeded() {
        guard let pendingCapture else { return }

        let shouldCancel: Bool
        switch pendingCapture.trigger {
        case .inputPre, .inputPost:
            shouldCancel = !currentConfig.inputEventLoggingEnabled
        case .mouseClick:
            shouldCancel = !currentConfig.captureOnMouseClick
        case .windowChange:
            shouldCancel = !currentConfig.captureOnWindowChange
        case .interval:
            shouldCancel = !intervalCaptureEnabled()
        }

        guard shouldCancel else { return }
        self.pendingCapture = nil
        reschedulePendingCaptureTask()
    }

    private func intervalCaptureEnabled() -> Bool {
        currentConfig.captureIntervalSeconds > 0
    }

    private func handleDisplaySwitch(from oldDisplayID: UInt32, to newDisplayID: UInt32) async {
        await MainActor.run {
            NotificationCenter.default.post(
                name: .activeDisplayDidChange,
                object: nil,
                userInfo: ["displayID": newDisplayID]
            )
        }

        guard _isCapturing else { return }
        guard oldDisplayID != newDisplayID else {
            currentCaptureDisplayID = newDisplayID
            return
        }

        currentCaptureDisplayID = newDisplayID
    }

    private func handleAccessibilityPermissionDenied() async {
        guard !hasShownAccessibilityWarning else { return }
        hasShownAccessibilityWarning = true
        onAccessibilityPermissionWarning?()
    }

    /// False if the picture could not be converted.
    private func handleCapturedScreen(
        _ screen: inout CapturedScreen,
        trigger: CaptureTrigger,
        inputRequestMs: Int64? = nil
    ) async -> Bool {
        let currentMousePosition = currentConfig.keepFramesOnMouseMovement
            ? Self.mousePositionWithinCapturedFrame(screen.frame)
            : nil
        let keepByMouseMovement = Self.shouldKeepFrameForMouseMovement(
            enabled: currentConfig.keepFramesOnMouseMovement,
            previousMousePosition: lastKeptMousePosition,
            currentMousePosition: currentMousePosition
        )
        // Set only for a certain duplicate, which is then not converted.
        let rawSimilarity = currentConfig.adaptiveCaptureEnabled && !keepByMouseMovement && lastKeptFrame != nil
            ? lastKeptScreen.similarity(of: screen, above: currentConfig.deduplicationThreshold)
            : nil
        var frame = screen.frame
        if rawSimilarity == nil {
            guard let converted = await cgWindowListCapture.convert(screen) else { return false }
            frame = converted
        }
        let frameBytes = Int64(frame.bytesPerRow * frame.height)

        updateCaptureMemoryLedger(currentFrameBytes: Int64(frame.imageData.count))
        defer {
            updateCaptureMemoryLedger(currentFrameBytes: 0)
        }

        let triggerDescription = Self.triggerLogDescription(for: trigger)
        reportCaptureObserved(trigger: trigger, timestamp: frame.timestamp)
        totalCapturedBytes += frameBytes
        let totalFrames = stats.totalFramesCaptured + 1

        if currentConfig.adaptiveCaptureEnabled {
            // Derive the keep/drop decision directly from `similarity` instead of also
            // calling `shouldKeepFrame` (which would recompute the same expensive
            // full-frame pixel comparison a second time on every capture tick).
            // `computeSimilarity` already returns 0.0 for size-mismatched frames, so
            // this is equivalent to `shouldKeepFrame`'s own early-return branches.
            let samples = rawSimilarity == nil ? FrameSamples(frame) : nil
            let similarity = rawSimilarity ?? lastKeptFrame.flatMap { last in samples.map { deduplicator.computeSimilarity($0, last) } }
            let keepBySimilarity = similarity.map { $0 <= currentConfig.deduplicationThreshold } ?? true
            let shouldKeep = keepBySimilarity || keepByMouseMovement

            if shouldKeep {
                lastKeptFrame = samples
                lastKeptScreen.remember(screen)
                // 27 MB that need not wait for the lookup of an address.
                screen.image = nil
                lastKeptMousePosition = currentMousePosition
                let enrichedFrame = await enrichFrameMetadata(frame, trigger: trigger)
                dedupedFrameContinuation?.yield(enrichedFrame)

                stats = CaptureStatistics(
                    totalFramesCaptured: totalFrames,
                    framesDeduped: stats.framesDeduped,
                    averageFrameSizeBytes: Int(totalCapturedBytes / Int64(max(totalFrames, 1))),
                    captureStartTime: stats.captureStartTime,
                    lastFrameTime: enrichedFrame.timestamp
                )

                if trigger == .mouseClick {
                    reportMouseClickOutcome(.captured)
                }
                if trigger == .inputPre {
                    reportInputPreOutcome(
                        requestMs: inputRequestMs,
                        .captured,
                        keptFrameTimestampMs: InputEvent.epochMilliseconds(enrichedFrame.timestamp)
                    )
                }

                Log.info(
                    Self.deduplicationAnalysisLogMessage(
                        triggerDescription: triggerDescription,
                        similarity: similarity,
                        threshold: currentConfig.deduplicationThreshold,
                        keepBySimilarity: keepBySimilarity,
                        keepByMouseMovement: keepByMouseMovement,
                        outcome: "kept"
                    ),
                    category: .capture
                )
            } else {
                stats = CaptureStatistics(
                    totalFramesCaptured: totalFrames,
                    framesDeduped: stats.framesDeduped + 1,
                    averageFrameSizeBytes: Int(totalCapturedBytes / Int64(max(totalFrames, 1))),
                    captureStartTime: stats.captureStartTime,
                    lastFrameTime: stats.lastFrameTime
                )

                if trigger == .mouseClick {
                    reportMouseClickOutcome(.deduped)
                }
                if trigger == .inputPre {
                    reportInputPreOutcome(requestMs: inputRequestMs, .deduped)
                }

                // Most captures end here, so this stays out of the log file.
                Log.verbose(
                    Self.deduplicationAnalysisLogMessage(
                        triggerDescription: triggerDescription,
                        similarity: similarity,
                        threshold: currentConfig.deduplicationThreshold,
                        keepBySimilarity: keepBySimilarity,
                        keepByMouseMovement: keepByMouseMovement,
                        outcome: "deduplicated"
                    ),
                    category: .capture
                )
            }
        } else {
            lastKeptScreen.remember(screen)
            screen.image = nil
            let enrichedFrame = await enrichFrameMetadata(frame, trigger: trigger)
            dedupedFrameContinuation?.yield(enrichedFrame)

            stats = CaptureStatistics(
                totalFramesCaptured: totalFrames,
                framesDeduped: 0,
                averageFrameSizeBytes: Int(totalCapturedBytes / Int64(max(totalFrames, 1))),
                captureStartTime: stats.captureStartTime,
                lastFrameTime: enrichedFrame.timestamp
            )
            lastKeptFrame = FrameSamples(frame)
            lastKeptMousePosition = currentMousePosition

            if trigger == .mouseClick {
                reportMouseClickOutcome(.captured)
            }
            if trigger == .inputPre {
                reportInputPreOutcome(
                    requestMs: inputRequestMs,
                    .captured,
                    keptFrameTimestampMs: InputEvent.epochMilliseconds(enrichedFrame.timestamp)
                )
            }

            Log.info(
                Self.deduplicationAnalysisLogMessage(
                    triggerDescription: triggerDescription,
                    similarity: nil,
                    threshold: nil,
                    keepBySimilarity: nil,
                    keepByMouseMovement: false,
                    outcome: "kept"
                ),
                category: .capture
            )
        }
        return true
    }

    private func reportMouseClickOutcome(_ outcome: MouseClickCaptureOutcome) {
        guard let onMouseClickCaptureOutcome else { return }
        let timestamp = now()
        Task {
            await onMouseClickCaptureOutcome(outcome, timestamp)
        }
    }

    private func reportCaptureObserved(trigger: CaptureTrigger, timestamp: Date) {
        guard let onCaptureObserved else { return }
        let triggerDescription = Self.triggerLogDescription(for: trigger)
        Task {
            await onCaptureObserved(timestamp, triggerDescription)
        }
    }

    private func updateCaptureMemoryLedger(currentFrameBytes: Int64) {
        let normalizedCurrentFrameBytes = max(0, currentFrameBytes)
        let lastKeptFrameBytes = Int64(lastKeptFrame?.byteCount ?? 0)

        MemoryLedger.set(
            tag: Self.memoryLedgerCurrentFrameTag,
            bytes: normalizedCurrentFrameBytes,
            count: normalizedCurrentFrameBytes > 0 ? 1 : 0,
            unit: "frames",
            function: "capture.stream",
            kind: "current-frame"
        )
        MemoryLedger.set(
            tag: Self.memoryLedgerLastKeptFrameTag,
            bytes: lastKeptFrameBytes,
            count: lastKeptFrame == nil ? 0 : 1,
            unit: "frames",
            function: "capture.deduplication",
            kind: "reference-frame",
            note: "estimated"
        )
        MemoryLedger.emitSummary(
            reason: "capture.stream.memory",
            category: .capture,
            minIntervalSeconds: Self.memoryLedgerSummaryIntervalSeconds
        )
    }

    static func shouldKeepFrameForMouseMovement(
        enabled: Bool,
        previousMousePosition: CGPoint?,
        currentMousePosition: CGPoint?,
        minimumMovementPoints: CGFloat = 1.0
    ) -> Bool {
        guard enabled else { return false }

        switch (previousMousePosition, currentMousePosition) {
        case (nil, nil):
            return false
        case (.some, nil), (nil, .some):
            return true
        case let (.some(previous), .some(current)):
            let distance = hypot(current.x - previous.x, current.y - previous.y)
            return distance >= minimumMovementPoints
        }
    }

    static func deduplicationAnalysisLogMessage(
        triggerDescription: String,
        similarity: Double?,
        threshold: Double?,
        keepBySimilarity: Bool?,
        keepByMouseMovement: Bool,
        outcome: String
    ) -> String {
        let similarityDescription = similarity.map(Self.percentageLogDescription(for:)) ?? "n/a"
        let thresholdDescription = threshold.map(Self.percentageLogDescription(for:)) ?? "disabled"
        let keepBySimilarityDescription = keepBySimilarity.map(String.init(describing:)) ?? "n/a"

        return "Deduplication analysis (trigger: \(triggerDescription), similarity: \(similarityDescription), threshold: \(thresholdDescription), keepBySimilarity: \(keepBySimilarityDescription), keepByMouseMovement: \(keepByMouseMovement), outcome: \(outcome))"
    }

    private static func triggerLogDescription(for trigger: CaptureTrigger) -> String {
        switch trigger {
        case .inputPre:
            return "input_pre"
        case .inputPost:
            return "input_post"
        case .mouseClick:
            return "mouse_click"
        case .windowChange:
            return "window_change"
        case .interval:
            return "interval"
        }
    }

    private static func percentageLogDescription(for value: Double) -> String {
        String(format: "%.2f%%", value * 100)
    }

    private static func mousePositionWithinCapturedFrame(_ frame: CapturedFrame) -> CGPoint? {
        guard frame.width > 0, frame.height > 0 else { return nil }
        guard let event = CGEvent(source: nil) else { return nil }

        let location = event.location
        let displayBounds = CGDisplayBounds(CGDirectDisplayID(frame.metadata.displayID))
        guard displayBounds.width > 0,
              displayBounds.height > 0,
              displayBounds.contains(location) else {
            return nil
        }

        let relativeX = location.x - displayBounds.origin.x
        let relativeY = location.y - displayBounds.origin.y
        let scaleX = CGFloat(frame.width) / displayBounds.width
        let scaleY = CGFloat(frame.height) / displayBounds.height

        let x = relativeX * scaleX
        let y = relativeY * scaleY

        return CGPoint(
            x: min(max(x, 0), CGFloat(frame.width - 1)),
            y: min(max(y, 0), CGFloat(frame.height - 1))
        )
    }

    private func enrichFrameMetadata(
        _ frame: CapturedFrame,
        trigger: CaptureTrigger
    ) async -> CapturedFrame {
        let preferredDisplayID = frame.metadata.displayID == 0 ? nil : frame.metadata.displayID
        let shouldLookupBrowserURL: Bool = {
            guard frame.metadata.redactionReason == nil else { return false }
            guard let capturedBundleID = frame.metadata.appBundleID else { return true }
            return BrowserURLExtractor.isBrowser(capturedBundleID) || capturedBundleID == "com.apple.finder"
        }()
        let lookupMetadata = await appInfoProvider.getFrontmostAppInfo(
            includeBrowserURL: shouldLookupBrowserURL,
            preferredDisplayID: preferredDisplayID
        )
        // The user can switch apps between the capture and this lookup. Leave missing fields empty
        // rather than borrowing another app's title or URL.
        let frontmostMetadata = frame.metadata.appBundleID == nil ||
            frame.metadata.appBundleID == lookupMetadata.appBundleID
            ? lookupMetadata
            : FrameMetadata(displayID: frame.metadata.displayID)
        let redactionReason = frame.metadata.redactionReason
        let preservedDisplayID = frame.metadata.displayID != 0 ? frame.metadata.displayID : frontmostMetadata.displayID
        let captureTrigger = frame.metadata.captureTrigger ?? Self.storedCaptureTrigger(for: trigger)

        let enrichedMetadata: FrameMetadata
        if redactionReason == nil {
            enrichedMetadata = FrameMetadata(
                appBundleID: frame.metadata.appBundleID ?? frontmostMetadata.appBundleID,
                appName: frame.metadata.appName ?? frontmostMetadata.appName,
                windowName: frame.metadata.windowName ?? frontmostMetadata.windowName,
                browserURL: frame.metadata.browserURL ?? frontmostMetadata.browserURL,
                redactionReason: redactionReason,
                captureTrigger: captureTrigger,
                displayID: preservedDisplayID
            )
        } else {
            enrichedMetadata = FrameMetadata(
                appBundleID: frame.metadata.appBundleID ?? frontmostMetadata.appBundleID,
                appName: frame.metadata.appName ?? frontmostMetadata.appName,
                windowName: nil,
                browserURL: nil,
                redactionReason: redactionReason,
                captureTrigger: captureTrigger,
                displayID: preservedDisplayID
            )
        }

        return CapturedFrame(
            timestamp: frame.timestamp,
            imageData: frame.imageData,
            width: frame.width,
            height: frame.height,
            bytesPerRow: frame.bytesPerRow,
            metadata: enrichedMetadata
        )
    }

    private static func storedCaptureTrigger(for trigger: CaptureTrigger) -> FrameCaptureTrigger {
        switch trigger {
        case .mouseClick, .inputPre, .inputPost:
            return .mouse
        case .windowChange:
            return .window
        case .interval:
            return .interval
        }
    }

    private func syncCaptureDisplayIfNeeded() async {
        guard _isCapturing else { return }

        let (activeDisplayID, hasAXPermission) = await displayMonitor.getActiveDisplayIDWithPermissionStatus()
        guard hasAXPermission else { return }

        guard let captureDisplayID = currentCaptureDisplayID else {
            currentCaptureDisplayID = activeDisplayID
            return
        }

        guard activeDisplayID != captureDisplayID else { return }
        await handleDisplaySwitch(from: captureDisplayID, to: activeDisplayID)
    }

    private func scheduleDisplaySyncCheck(delayMilliseconds: UInt64 = 300) {
        deferredDisplaySyncTask?.cancel()
        deferredDisplaySyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delayMilliseconds)), clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.syncCaptureDisplayIfNeeded()
        }
    }

    private static func sleepDuration(seconds: TimeInterval) -> Duration {
        let nanoseconds = max(Int64((seconds * 1_000_000_000).rounded()), 0)
        return .nanoseconds(nanoseconds)
    }

    private func shouldDropWindowChangeCapture(
        event: WindowChangeEvent,
        capturedMetadata: FrameMetadata
    ) -> Bool {
        guard let activatedApp = event.activatedApp else {
            return false
        }
        guard !activatedApp.matches(
            bundleID: capturedMetadata.appBundleID,
            appName: capturedMetadata.appName
        ) else {
            return false
        }
        return true
    }

    private func hasQueuedNewerWindowChangeEvent(overriding event: WindowChangeEvent) -> Bool {
        guard let newerEvent = latestWindowChangeEvent else { return false }
        return newerEvent.id != event.id
    }

    private func shouldSuppressWindowChangeCapture(for signature: WindowChangeSignature) -> Bool {
        guard let previousSignature = lastAcceptedWindowChangeSignature,
              let previousBundleID = previousSignature.normalizedBundleID,
              let bundleID = signature.normalizedBundleID,
              previousBundleID == bundleID,
              let previousTitle = previousSignature.normalizedTitle,
              let title = signature.normalizedTitle,
              !previousTitle.isEmpty,
              !title.isEmpty else {
            return false
        }

        return previousTitle.contains(title) || title.contains(previousTitle)
    }
}

extension CGWindowListCapture: ScreenCaptureBackend {}

extension DisplayMonitor: CaptureDisplayMonitoring {}

extension DisplaySwitchMonitor: CaptureDisplaySwitchMonitoring {
    func setOnDisplaySwitch(_ callback: (@Sendable (UInt32, UInt32) async -> Void)?) {
        onDisplaySwitch = callback
    }

    func setOnAccessibilityPermissionDenied(_ callback: (@Sendable () async -> Void)?) {
        onAccessibilityPermissionDenied = callback
    }

    func setOnWindowChange(_ callback: (@Sendable (WindowChangeEvent) async -> Void)?) {
        onWindowChange = callback
    }
}

extension AppInfoProvider: CaptureAppInfoProviding {}

extension MouseClickMonitor: CaptureMouseClickMonitoring {}

public extension Notification.Name {
    static let activeDisplayDidChange = Notification.Name("activeDisplayDidChange")
}
