import AVFoundation
import CoreAudio
import Testing

@testable import SkymacApp

/// Letting go of the system's voice waits for its audio service, which on GitHub's Macs may never answer. That held up all the tests.
private let hasVoice = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil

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

    /// Silenced before anything plays.
    @Test(.enabled(if: hasVoice)) func reportsOneEndForEachThingSaid() async throws {
        let voice = Voice()
        var reports: [(UUID, Voice.Speech)] = []
        voice.onSpeech = { reports.append(($0, $1)) }
        let first = try #require(voice.say("One."))
        let second = try #require(voice.say("Two."))
        #expect(reports.map(\.0) == [first])
        voice.quiet()
        voice.quiet()
        #expect(reports.map(\.0) == [first, second])
        try await Task.sleep(for: .seconds(1))
        #expect(reports.map(\.0) == [first, second])
        #expect(reports.allSatisfy { $0.1 == .ended })
    }

    @Test func sayingNothingReportsNothing() {
        let voice = Voice()
        var reports = 0
        voice.onSpeech = { _, _ in reports += 1 }
        #expect(voice.say(" **\n") == nil)
        voice.isMuted = true
        #expect(voice.say("One.") == nil)
        voice.quiet()
        #expect(reports == 0)
    }

    /// Makes no sound.
    @Test(.enabled(if: hasVoice)) func recordsSpeechToAFile() async throws {
        let start = Date.now
        let (file, isComplete) = try #require(await Voice.record("You have three new messages.", with: AVSpeechSynthesizer()))
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try AVAudioPlayer(contentsOf: file).duration > 0.8)
        // If its end were missed, it would wait for 15 seconds.
        #expect(isComplete && Date.now.timeIntervalSince(start) < 15)
        // Half a question is not one that was read out.
        if let half = await Voice.record(String(repeating: "You have three new messages. ", count: 40), with: AVSpeechSynthesizer(), seconds: 0.05) {
            #expect(!half.isComplete)
            try? FileManager.default.removeItem(at: half.file)
        }
    }

    @Test func knowsWhetherItCanBeHeard() {
        #expect(OutputDevice.isAudible(mutes: [0], volumes: [0.5]) && OutputDevice.isAudible(mutes: [0, 1], volumes: [0, 0.1]))
        #expect(!OutputDevice.isAudible(mutes: [1], volumes: [0.5]) && !OutputDevice.isAudible(mutes: [0], volumes: [0]) && !OutputDevice.isAudible(mutes: [], volumes: [0, 0]))
        // Many displays say nothing about it.
        #expect(OutputDevice.isAudible(mutes: [], volumes: []))
        print("The sound of this Mac is \(OutputDevice.isAudible() ? "on" : "off")")
    }
}
