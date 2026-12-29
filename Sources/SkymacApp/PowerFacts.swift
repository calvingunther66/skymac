import Foundation
import IOKit.ps

/// What the notch says about power, from the public power source dictionaries. No timer and no registry keys.
struct PowerFacts: Equatable {
    /// Nil on a Mac without a battery.
    var percent: Int?
    var isOnAC = true, isCharging = false, isCharged = false
    /// Minutes until full or empty. -1 while macOS is working it out, nil when it says nothing.
    var minutes: Int?
    /// The charger's rating, not what flows.
    var watts: Int?
    var isLowPower = false, isHot = false

    init() {}

    init(source: [String: Any]?, adapter: [String: Any]?, lowPower: Bool = false, thermal: ProcessInfo.ThermalState = .nominal) {
        (isLowPower, isHot) = (lowPower, thermal == .serious || thermal == .critical)
        guard let source, let current = source[kIOPSCurrentCapacityKey] as? Int, let most = source[kIOPSMaxCapacityKey] as? Int, most > 0 else { return }
        percent = min(max(Int((Double(current) / Double(most) * 100).rounded()), 0), 100)
        isOnAC = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        isCharging = source[kIOPSIsChargingKey] as? Bool ?? false
        isCharged = source[kIOPSIsChargedKey] as? Bool ?? false || isOnAC && !isCharging && percent == 100
        if isCharging { minutes = source[kIOPSTimeToFullChargeKey] as? Int } else if !isOnAC { minutes = source[kIOPSTimeToEmptyKey] as? Int }
        if isOnAC { watts = adapter?[kIOPSPowerAdapterWattsKey] as? Int }
    }

    var headline: String {
        guard let percent else { return "This Mac has no battery." }
        let state = isCharged ? "Charged" : isCharging ? "Charging" : isOnAC ? "Plugged in, not charging" : "On battery"
        return "\(percent)% · \(state)"
    }

    /// The lines below the headline. A line is left out when it is not known.
    var lines: [String] {
        var lines: [String] = []
        if let minutes, !isCharged {
            let time = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
            if minutes < 0 { lines.append("Working out the time.") } else if minutes > 0 { lines.append(isCharging ? "\(time) until full" : "\(time) left") }
        }
        if let watts { lines.append("Charger: \(watts) W") }
        if let percent, percent <= 20, !isOnAC { lines.append("Low battery.") }
        if isLowPower { lines.append("Low Power Mode is on.") }
        if isHot { lines.append("The Mac is running hot.") }
        return lines
    }

    /// For VoiceOver on the closed notch.
    var spoken: String? {
        percent.map { "Battery \($0) percent" + (isCharging ? ", charging" : isOnAC ? ", plugged in" : "") }
    }

    static func read() -> PowerFacts {
        let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let sources = blob.flatMap { blob in
            (IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef])?.compactMap {
                IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any]
            }
        }
        return PowerFacts(
            source: sources?.first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType },
            adapter: IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, thermal: ProcessInfo.processInfo.thermalState)
    }
}

/// Reads the power when macOS says that it changed, while the notch is on.
@MainActor
final class PowerFeed {
    private(set) var facts = PowerFacts()
    var onChange: () -> Void = {}
    private(set) var isRunning = false
    private var source: CFRunLoopSource?
    private var observers: [any NSObjectProtocol] = []
    private let read: () -> PowerFacts

    init(read: @escaping () -> PowerFacts = PowerFacts.read) { self.read = read }

    isolated deinit { stop() }

    func start() {
        guard !isRunning else { return }
        (isRunning, facts) = (true, read())
        source = IOPSNotificationCreateRunLoopSource({ context in
            let feed = Unmanaged<PowerFeed>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { feed.update() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        observers = [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    func update() {
        let new = read()
        guard isRunning, new != facts else { return }
        facts = new
        onChange()
    }
}
