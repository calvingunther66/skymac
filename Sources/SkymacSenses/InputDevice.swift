import CoreAudio
import os

/// A microphone that macOS knows.
struct InputDevice: Equatable {
    let id: AudioObjectID
    let name: String

    /// Connected, but sent only zeros. A device that connects again gets a new id, and so
    /// another chance.
    private static let silent = OSAllocatedUnfairLock(initialState: Set<AudioObjectID>())

    /// The one chosen in System Settings, or else the Mac's own, if that one sends no sound.
    static func best() -> InputDevice? {
        let known = [system, builtIn].compactMap { $0 }
        let ignored = silent.withLock { $0 }
        return known.first { !ignored.contains($0.id) } ?? known.first
    }

    /// False if there is no other to try. Then all of them get another chance next time.
    func markSilent() -> Bool {
        let known = [Self.system, Self.builtIn].compactMap { $0?.id }
        return Self.silent.withLock { silent in
            silent.insert(id)
            if known.contains(where: { !silent.contains($0) }) { return true }
            silent.removeAll()
            return false
        }
    }

    private static let all = AudioObjectID(kAudioObjectSystemObject)

    private static var system: InputDevice? {
        let id = read(all, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(kAudioObjectUnknown))
        return id == kAudioObjectUnknown ? nil : InputDevice(id)
    }

    private static var builtIn: InputDevice? {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(all, &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(all, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first {
            read($0, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeBuiltIn && hasInput($0)
        }.map { InputDevice($0) }
    }

    private init(_ id: AudioObjectID) {
        self.id = id
        var address = Self.address(kAudioObjectPropertyName)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var name: Unmanaged<CFString>?
        let result = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name)
        self.name = result == noErr ? name?.takeRetainedValue() as String? ?? "Microphone" : "Microphone"
    }

    private static func hasInput(_ id: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ otherwise: UInt32) -> UInt32 {
        var address = address(selector)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value = otherwise
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : otherwise
    }
}
