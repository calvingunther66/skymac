import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

/// skymac's own test app, started behind the other windows. It ends with its last reference.
@MainActor
final class TestApp {
    let app: NSRunningApplication
    private let process = Process()
    private let output = Pipe()

    static var built: URL {
        get throws {
            let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
            return URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound)))
                .deletingLastPathComponent().appending(path: "SkymacFixture")
        }
    }

    init(_ arguments: [String] = [], at program: URL? = nil) async throws {
        process.executableURL = try program ?? Self.built
        process.arguments = arguments
        process.standardOutput = output
        // `swift test` waits for all who hold its own.
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Away from the main thread, which other tests need meanwhile.
        let ready = output.fileHandleForReading
        await Task.detached { _ = ready.availableData }.value
        try await Task.sleep(for: .milliseconds(400))
        app = try #require(NSRunningApplication(processIdentifier: process.processIdentifier))
    }

    deinit { process.terminate() }

    /// Ends it, and returns all that it printed since it was ready.
    func finish() -> String {
        process.terminate()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}

/// What a person would notice if a program got in their way.
struct Surroundings: Equatable, CustomStringConvertible {
    let pointer: CGPoint
    let front: pid_t?
    /// The window of the app in front that has the focus.
    let focused: AXUIElement?
    /// The number of the first ordinary window, which no other one covers.
    let top: Int?
    /// Whose window that is.
    let owner: String?

    init() {
        pointer = CGEvent(source: nil)?.location ?? .zero
        front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        focused = front.flatMap { AXNode.application(pid: $0).attr(kAXFocusedWindowAttribute) }.map { $0 as! AXUIElement }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let first = windows.first { $0[kCGWindowLayer as String] as? Int == 0 }
        (top, owner) = (first?[kCGWindowNumber as String] as? Int, first?[kCGWindowOwnerName as String] as? String)
    }

    static func == (a: Self, b: Self) -> Bool {
        let isSameFocus = if let one = a.focused, let two = b.focused { CFEqual(one, two) } else { a.focused == nil && b.focused == nil }
        return isSameFocus && a.pointer == b.pointer && a.front == b.front && a.top == b.top
    }

    var description: String { "pointer \(pointer), front \(front ?? 0), focused window \(focused.map { "\(CFHash($0))" } ?? "none"), top window \(top ?? 0) of \(owner ?? "none")" }

    /// How often the person has used a mouse, trackpad or keyboard. Only what comes from hardware counts here.
    static var touches: UInt32 {
        let kinds: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown,
            .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
        ]
        return kinds.reduce(0) { $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1) }
    }
}

/// Counts skymac's own input among what all apps get. It has to go to the one app only, so there must be none.
/// It looks at the mark on each event and at nothing else.
@MainActor
final class StrayInput {
    private(set) var count = 0
    private var tap: CFMachPort?

    init() throws {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .scrollWheel, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, _, event, me in
            if InjectedInput.isOurs(event), let me { MainActor.assumeIsolated { Unmanaged<StrayInput>.fromOpaque(me).takeUnretainedValue().count += 1 } }
            return Unmanaged.passUnretained(event)
        }, userInfo: me)
        let source = CFMachPortCreateRunLoopSource(nil, try #require(tap), 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    isolated deinit { if let tap { CFMachPortInvalidate(tap) } }

    func settle() { RunLoop.main.run(until: .now + 0.05) }

    /// macOS turns a tap off that answers too late. It then counts nothing, so it is turned on again and the round does not count.
    func wasListening() -> Bool {
        guard let tap, !CGEvent.tapIsEnabled(tap: tap) else { return tap != nil }
        CGEvent.tapEnable(tap: tap, enable: true)
        return false
    }
}

/// Does something and checks that the pointer, the app in front and its focused window stay as they were.
///
/// If the person used the Mac meanwhile, that round says nothing and is tried again. If they do not
/// pause at all, the test is cancelled: it has then neither passed nor failed.
/// `reset` runs before each round and is not measured. It brings back what `work` changes, or a second round would show nothing.
/// Where that is not possible, there is one round.
@MainActor
func undisturbed(
    _ what: String, rounds: Int = 8, reset: () async throws -> Void = {}, location: SourceLocation = #_sourceLocation, _ work: () async throws -> Void
) async throws {
    let stray = try StrayInput()
    for round in 1...rounds {
        try await reset()
        for _ in 0..<20 where CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) < 0.7 {
            try await Task.sleep(for: .milliseconds(250))
        }
        let (touches, before) = (Surroundings.touches, Surroundings())
        try await work()
        // What it set off may come a moment later.
        try await Task.sleep(for: .milliseconds(250))
        stray.settle()
        let after = Surroundings()
        #expect(stray.count == 0, "\(what): skymac's input went to all apps", sourceLocation: location)
        // The pointer can be ahead of the count. What skymac moves is never counted, so this hides nothing of it.
        try await Task.sleep(for: .milliseconds(150))
        let wasListening = stray.wasListening()
        guard touches == Surroundings.touches, wasListening else {
            print("\(what), round \(round): not usable, \(wasListening ? "the person used the Mac" : "macOS turned off the count of stray input").")
            continue
        }
        print("\(what): \(before == after ? "nothing moved" : "it was \(before)"). Now \(after).")
        #expect(before == after, "\(what)", sourceLocation: location)
        return
    }
    try Test.cancel("\(what): no round was usable, so nothing can be said.", sourceLocation: location)
}
