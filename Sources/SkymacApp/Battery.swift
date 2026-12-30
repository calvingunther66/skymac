import Foundation
import IOKit
import RecorderShared

/// The battery's health and what flows into it, from the registry entry AppleSmartBattery. Its keys are not documented,
/// so what is missing or cannot be right is left out, and nothing is guessed.
struct BatteryHealth: Equatable {
    /// Of the capacity it was made with, in percent.
    var health: Int?
    var cycles: Int?
    /// Into the battery.
    var watts: Int?

    init() {}

    init(_ entry: [String: Any]?) {
        func number(_ key: String) -> Double? { (entry?[key] as? NSNumber).map { Double($0.int64Value) } }
        func plausible(_ value: Double?, _ range: ClosedRange<Double>) -> Int? {
            value.flatMap { range.contains($0.rounded()) ? Int($0.rounded()) : nil }
        }
        if let full = number("NominalChargeCapacity"), let design = number("DesignCapacity"), design > 0 { health = plausible(full / design * 100, 1...110) }
        cycles = plausible(number("CycleCount"), 0...5000)
        // Milliamperes and millivolts. A current out of the battery is below zero.
        if let current = number("Amperage"), let voltage = number("Voltage"), current >= 0, voltage > 0 { watts = plausible(current * voltage / 1_000_000, 0...250) }
    }

    var healthLine: String? {
        let parts = [health.map { "Health \($0)%" }, cycles.map { "\($0) cycle\($0 == 1 ? "" : "s")" }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    var wattsLine: String? { watts.map { "\($0) W into the battery" } }

    static func registry() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }
}

/// What the first tab says beside the power: the battery's health, and why old screens wait.
struct PowerMore: Equatable {
    var battery = BatteryHealth()
    var oldScreens: String?

    /// The reason as the recorder has it.
    static func waiting(_ hold: BackgroundWork.Hold) -> String {
        switch hold {
        case .lowPowerMode: "Old screens wait until Low Power Mode is off."
        case .hot: "Old screens wait until the Mac cools down."
        case .memory: "Old screens wait until there is more free memory."
        case .lowBattery: "Old screens wait for power."
        case .inUse: "Old screens wait for power or an idle Mac."
        }
    }
}

/// Reads them only while the first tab is open: at once, and then every few seconds.
@MainActor
final class BatteryWatch {
    static let every = Duration.seconds(5)

    private(set) var more = PowerMore()
    var onChange: () -> Void = {}
    private let read: () -> [String: Any]?
    private let hold: () async -> BackgroundWork.Hold?
    private let every: Duration
    private var timer: Task<Void, Never>?
    private var asking: Task<Void, Never>?

    init(read: @escaping () -> [String: Any]? = { nil }, hold: @escaping () async -> BackgroundWork.Hold? = { nil }, every: Duration = BatteryWatch.every) {
        (self.read, self.hold, self.every) = (read, hold, every)
    }

    isolated deinit {
        timer?.cancel()
        asking?.cancel()
    }

    var isWatched = false {
        didSet {
            guard isWatched != oldValue else { return }
            timer?.cancel()
            asking?.cancel()
            (timer, asking) = (nil, nil)
            more = PowerMore()
            guard isWatched else { return }
            more.battery = BatteryHealth(read())
            askWhatWaits()
            timer = Task { [weak self, every] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: every)
                    guard !Task.isCancelled, let self else { return }
                    let battery = BatteryHealth(read())
                    guard battery != more.battery else { continue }
                    more.battery = battery
                    onChange()
                }
            }
        }
    }

    /// The power changed, which is when the wait may have too.
    func powerChanged() {
        if isWatched { askWhatWaits() }
    }

    /// The history answers in its own time. An answer to an older question, or to a tab that has shut, is dropped.
    private func askWhatWaits() {
        asking?.cancel()
        asking = Task { [weak self, hold] in
            let line = await hold().map(PowerMore.waiting)
            guard !Task.isCancelled, let self, line != more.oldScreens else { return }
            more.oldScreens = line
            onChange()
        }
    }

    var isArmed: Bool { timer != nil }
}
