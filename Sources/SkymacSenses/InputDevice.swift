import AVFoundation
import CoreAudio
import os

/// Which microphone to use.
struct InputDevice {
    let device: AVCaptureDevice
    var name: String { device.localizedName }

    /// When each one was found to send only zeros. It gets another chance later.
    private static let silent = OSAllocatedUnfairLock(initialState: [String: Date]())

    /// The one chosen in System Settings. With Bluetooth headphones the Mac's own comes
    /// first: theirs takes a second to start, lowers the sound of what is playing, and at
    /// times sends nothing.
    static func best() -> InputDevice? {
        let known = candidates()
        return (known.first { !isSilent($0) } ?? known.first).map(InputDevice.init)
    }

    /// False if there is no other to try.
    func markSilent() -> Bool {
        let id = device.uniqueID
        Self.silent.withLock { $0[id] = .now }
        if Self.candidates().contains(where: { !Self.isSilent($0) }) { return true }
        Self.silent.withLock { $0.removeAll() }
        return false
    }

    private static func isSilent(_ device: AVCaptureDevice) -> Bool {
        let id = device.uniqueID
        return silent.withLock { $0[id] }.map { $0.timeIntervalSinceNow > -600 } ?? false
    }

    private static func candidates() -> [AVCaptureDevice] {
        let chosen = AVCaptureDevice.default(for: .audio)
        let own = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.first { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) }
        let isBluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
            .contains { chosen?.transportType == Int32(bitPattern: $0) }
        let order = (isBluetooth ? [own, chosen] : [chosen, own]).compactMap { $0 }
        return order.count == 2 && order[0] == order[1] ? [order[0]] : order
    }
}
