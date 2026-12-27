import Foundation
import Network
import SkymacModel

/// When Apple's model may say which control is meant, as set in Settings → Models.
@MainActor
final class AppleModel {
    enum Use: String, CaseIterable { case off, offline, use }

    let chooser: AppleChooser
    private let defaults: UserDefaults
    /// A test's answer in place of the network's.
    private let pretended: (() -> Bool)?
    private var monitor: NWPathMonitor?
    /// False until the network is known.
    private var isGone = false
    private static let key = "appleModel"

    init(defaults: UserDefaults = .standard, chooser: AppleChooser = AppleChooser(), isOffline: (() -> Bool)? = nil) {
        (self.defaults, self.chooser, pretended) = (defaults, chooser, isOffline)
        watch()
    }

    var use: Use {
        get { defaults.string(forKey: Self.key).flatMap(Use.init) ?? .offline }
        set {
            defaults.set(newValue.rawValue, forKey: Self.key)
            watch()
        }
    }

    var isWanted: Bool { use == .use || use == .offline && pretended?() ?? isGone }

    /// The network is only watched for "Only without internet". Also for after Reset All.
    func watch() {
        guard use == .offline, pretended == nil else {
            monitor?.cancel()
            (monitor, isGone) = (nil, false)
            return
        }
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            let isGone = path.status == .unsatisfied
            Task { @MainActor in
                // Not one that was cancelled meanwhile.
                if let self, self.monitor === monitor { self.isGone = isGone }
            }
        }
        monitor.start(queue: DispatchQueue(label: "skymac.network"))
        self.monitor = monitor
    }
}
