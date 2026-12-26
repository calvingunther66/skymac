import AppKit
import FreefallClient
import Testing

@testable import SkymacControl

extension LiveTests {
    /// A slow app with 2000 messages in a list. Reading Mail once froze skymac for 55 s.
    @MainActor
    @Suite(.serialized)
    final class LongListTests {
        private let process = Process()

        init() async throws {
            let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
            process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound)))
                .deletingLastPathComponent().appending(path: "SkymacFixture")
            process.arguments = ["--rows", "2000"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            _ = output.fileHandleForReading.availableData
            try await Task.sleep(for: .milliseconds(600))
        }

        deinit { process.terminate() }

        @Test func isReadInTimeWithoutHoldingUpTheMenu() async throws {
            let hands = Hands(log: ActionLog(nil)) { _ in false }
            let app = try #require(NSRunningApplication(processIdentifier: process.processIdentifier))
            var longest = Duration.zero
            let beat = Task {
                var last = ContinuousClock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(5))
                    longest = max(longest, last.duration(to: .now))
                    last = .now
                }
            }
            let start = ContinuousClock.now
            let reading = try await hands.look(at: app)
            let time = start.duration(to: .now)
            beat.cancel()
            print("Read \(reading.lines.count) controls in \(time). The main thread was held up for \(longest) at most.")
            #expect(time < .seconds(WindowReader.seconds + 1))
            #expect(longest < .milliseconds(150))
            #expect(!reading.isLate)
            #expect(reading.hasHidden)
            #expect(reading.lines.contains { $0.contains("Subject 1\"") })
            #expect(!reading.lines.contains { $0.contains("Subject 1500\"") })
        }

        @Test func stopsWhenTimeIsUp() async throws {
            let start = ContinuousClock.now
            let result = await WindowReader.read(process.processIdentifier, limit: 150, seconds: 0.05)
            #expect(result.isLate)
            #expect(start.duration(to: .now) < .seconds(1))
        }
    }
}
