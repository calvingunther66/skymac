import CoreGraphics
import Foundation
import IOKit.ps

/// What the Mac is doing, as far as work that can wait is concerned.
public struct WorkConditions: Sendable, Equatable {
    public var onPower: Bool
    /// Since the person last touched the keyboard, mouse or trackpad.
    public var idleSeconds: Double
    public var lowPowerMode, hot, memoryPressure: Bool
    /// 0 to 1. Nil without a battery.
    public var battery: Double?

    public init(onPower: Bool, idleSeconds: Double, lowPowerMode: Bool = false, hot: Bool = false, memoryPressure: Bool = false, battery: Double? = nil) {
        (self.onPower, self.idleSeconds, self.lowPowerMode, self.hot) = (onPower, idleSeconds, lowPowerMode, hot)
        (self.memoryPressure, self.battery) = (memoryPressure, battery)
    }
}

/// When work that can wait (old screens, labels) may be done: on power, or when nobody is there.
/// New screens are read at once and do not ask here.
public enum BackgroundWork {
    public static let idleAfter: Double = 300
    public static let lowBattery = 0.2

    public enum Hold: String, Sendable {
        case lowPowerMode, hot, memory, lowBattery, inUse
    }

    /// Nil means go.
    public static func hold(_ now: WorkConditions) -> Hold? {
        if now.lowPowerMode { return .lowPowerMode }
        if now.hot { return .hot }
        if now.memoryPressure { return .memory }
        if now.onPower { return nil }
        if let battery = now.battery, battery < lowBattery { return .lowBattery }
        return now.idleSeconds >= idleAfter ? nil : .inUse
    }

    /// Why old screens wait, or nil when none does. `unread` counts all that are left to read, `held` the old ones kept back.
    /// With "only when plugged in" on battery an idle Mac does not get them read either, so it is power alone.
    public static func oldScreensWait(unread: Int, held: Int, onlyPluggedIn: Bool, onBattery: Bool, hold: Hold?) -> Hold? {
        if onlyPluggedIn, onBattery { return unread > 0 ? .lowBattery : nil }
        return held > 0 ? hold : nil
    }

    public static func current() -> WorkConditions {
        let process = ProcessInfo.processInfo
        // 1 is normal, 2 a warning, 4 critical.
        var pressure: Int32 = 1, size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
        // kCGAnyInputEventType. Asking needs no permission.
        let idle = CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0
        return WorkConditions(
            onPower: PowerStateMonitor.shared.getCurrentPowerSource() == .ac, idleSeconds: idle,
            lowPowerMode: process.isLowPowerModeEnabled,
            hot: process.thermalState == .serious || process.thermalState == .critical,
            memoryPressure: pressure > 1 || ResourcePressureMonitor.shared.currentLevel != .nominal,
            battery: batteryLevel())
    }

    private static func batteryLevel() -> Double? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            if let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                let now = info[kIOPSCurrentCapacityKey] as? Int, let most = info[kIOPSMaxCapacityKey] as? Int, most > 0 {
                return Double(now) / Double(most)
            }
        }
        return nil
    }
}
