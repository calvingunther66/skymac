import CoreAudio
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// Whether anybody is at the Mac. A request to Apple shows on the screen, so it waits until nobody is.
public struct Presence: Sendable, Equatable {
    /// Since the last key, click or pointer movement.
    public var idleSeconds: Double
    public var locked: Bool
    /// Another app keeps the display awake while sound plays, as a film or a call does. Without the sound it would
    /// be true all day where a tool like Amphetamine runs.
    public var keptAwake: Bool

    public init(idleSeconds: Double, locked: Bool = false, keptAwake: Bool = false) {
        (self.idleSeconds, self.locked, self.keptAwake) = (idleSeconds, locked, keptAwake)
    }

    public var isAway: Bool { locked || (idleSeconds >= BackgroundWork.idleAfter && !keptAwake) }

    public static func current() -> Presence {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let idle = BackgroundWork.current().idleSeconds, own = ProcessInfo.processInfo.processIdentifier
        let locked = session?["CGSSessionScreenIsLocked"] as? Bool == true || session?[kCGSessionOnConsoleKey as String] as? Bool == false
        // The rest takes a moment to ask and only matters then.
        guard !locked, idle >= BackgroundWork.idleAfter else { return Presence(idleSeconds: idle, locked: locked) }
        var assertions: Unmanaged<CFDictionary>?
        var held: [Int: [[String: Any]]] = [:]
        if IOPMCopyAssertionsByProcess(&assertions) == kIOReturnSuccess,
           let byProcess = assertions?.takeRetainedValue() as? [NSNumber: [[String: Any]]] {
            for (process, list) in byProcess { held[process.intValue] = list }
        }
        return Presence(idleSeconds: idle, keptAwake: keepsDisplayAwake(held, besides: Int(own)) && soundPlays(besides: own))
    }

    /// Whether another program plays sound. macOS tells this without a permission, and nothing is heard or recorded.
    static func soundPlays(besides own: pid_t) -> Bool {
        numbers(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).contains {
            numbers($0, kAudioProcessPropertyIsRunningOutput).first == 1 && numbers($0, kAudioProcessPropertyPID).first != UInt32(bitPattern: own)
        }
    }

    private static func numbers(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [UInt32] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &bytes) == noErr, bytes >= 4 else { return [] }
        var values = [UInt32](repeating: 0, count: Int(bytes) / 4)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, &values) == noErr else { return [] }
        return Array(values.prefix(Int(bytes) / 4))
    }

    static func keepsDisplayAwake(_ assertions: [Int: [[String: Any]]], besides own: Int) -> Bool {
        assertions.contains { process, list in
            process != own && list.contains {
                ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains($0["AssertType"] as? String ?? "")
                    && ($0["AssertLevel"] as? Int ?? 255) != 0
            }
        }
    }
}

/// Why a request to Apple waits, if it does.
public enum AppleWait: Sendable, Equatable {
    case present
    /// What background work waits for anyway.
    case mac(BackgroundWork.Hold)

    public static func reason(_ work: WorkConditions, _ presence: Presence, onlyWhileAway: Bool) -> AppleWait? {
        // Who is there is judged by `presence`: a locked screen is away, however short ago the last key was.
        var work = work
        work.idleSeconds = .infinity
        if let hold = BackgroundWork.hold(work) { return .mac(hold) }
        return onlyWhileAway && !presence.isAway ? .present : nil
    }

    public var message: String {
        switch self {
        case .present, .mac(.inUse): "Waits until you are away from the Mac."
        case .mac(.lowPowerMode): "Waits while Low Power Mode is on."
        case .mac(.hot): "Waits until the Mac has cooled down."
        case .mac(.memory): "Waits until the Mac has memory to spare."
        case .mac(.lowBattery): "Waits until the battery has more charge."
        }
    }
}

/// Apple's own limit for the day, which the Family Sharing group shares. Kept until midnight or a Test that works:
/// neither another service nor another shortcut lifts it.
public struct AppleDailyLimit: Codable, Sendable, Equatable {
    public static let defaultsKey = "semanticAppleCloudLimit"
    public static let message = "Apple’s limit for today is reached. It goes on after midnight."
    public var untilMs: Int64
    /// Waits of three hours so far, after midnight did not help.
    public var retries: Int

    public init(untilMs: Int64, retries: Int) { (self.untilMs, self.retries) = (untilMs, retries) }

    public func holds(nowMs: Int64) -> Bool { nowMs < untilMs }

    /// What to wait for after Apple said no at `nowMs`.
    public static func met(after previous: AppleDailyLimit?, nowMs: Int64, calendar: Calendar = .current) -> AppleDailyLimit {
        if let previous {
            if previous.holds(nowMs: nowMs) { return previous }
            // Only soon after that wait: a record from days ago says nothing about today.
            if previous.retries < 2, nowMs - previous.untilMs < 12 * 3_600_000 { return AppleDailyLimit(untilMs: nowMs + 3 * 3_600_000, retries: previous.retries + 1) }
        }
        let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        // A quarter of an hour more: Apple says "around midnight".
        return AppleDailyLimit(untilMs: Int64(calendar.startOfDay(for: tomorrow).timeIntervalSince1970 * 1000) + 900_000, retries: 0)
    }

    public static func stored(in settings: UserDefaults) -> AppleDailyLimit? {
        settings.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(AppleDailyLimit.self, from: $0) }
    }

    public static func store(_ limit: AppleDailyLimit?, in settings: UserDefaults) {
        if let limit { settings.set(try? JSONEncoder().encode(limit), forKey: defaultsKey) } else { settings.removeObject(forKey: defaultsKey) }
    }
}
