import AVFoundation
import CoreAudio
import Testing

@testable import SkymacApp

@MainActor
@Suite struct VoiceTests {
    private let mac = OutputDevice.Device(id: 1, uid: "speakers", transport: kAudioDeviceTransportTypeBuiltIn)
    private let pods = OutputDevice.Device(id: 2, uid: "pods", transport: kAudioDeviceTransportTypeBluetooth)
    private let usb = OutputDevice.Device(id: 3, uid: "usb", transport: kAudioDeviceTransportTypeUSB)

    @Test func neverTakesOverBluetoothHeadphones() {
        #expect(OutputDevice.pick([pods, mac, usb], current: 2) == "speakers")
        #expect(OutputDevice.pick([pods, mac], current: 1) == "speakers")
        #expect(OutputDevice.pick([pods, mac], current: nil) == "speakers")
    }

    @Test func keepsOtherDevices() {
        #expect(OutputDevice.pick([pods, mac, usb], current: 3) == "usb")
        // A Mac with no speakers of its own.
        #expect(OutputDevice.pick([pods], current: 2) == "pods")
    }

    @Test func saysNothingWhenThereIsNothingToSay() {
        #expect(ClaudeCode.isSilent("Done"))
        #expect(ClaudeCode.isSilent(" done.\n"))
        #expect(!ClaudeCode.isSilent("Done. You have 3 new messages."))
    }

    /// Makes no sound.
    @Test func recordsSpeechToAFile() async throws {
        let start = Date.now
        let file = try #require(await Voice.record("You have three new messages.", with: AVSpeechSynthesizer()))
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try AVAudioPlayer(contentsOf: file).duration > 0.8)
        #expect(Date.now.timeIntervalSince(start) < 6)
    }
}
