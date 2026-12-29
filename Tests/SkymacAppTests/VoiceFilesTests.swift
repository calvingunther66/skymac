import CryptoKit
import Foundation
import Network
import Testing

@testable import SkymacApp

/// Serves what the test has, and counts.
private final class PretendServer: @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [String: Data]
    private var asked: [String] = []
    var hangsAt: String?
    var names: [String] { lock.withLock { asked } }

    init(_ contents: [String: Data]) { self.contents = contents }
    func change(_ name: String, to data: Data) { lock.withLock { contents[name] = data } }

    var fetch: VoiceFiles.Fetch {
        { url, progress in
            let name = url.lastPathComponent
            let data = self.lock.withLock {
                self.asked.append(name)
                return self.contents[name]!
            }
            if name == self.hangsAt { try await Task.sleep(for: .seconds(600)) }
            progress(data.count)
            let file = FileManager.default.temporaryDirectory.appending(path: "skymac-test-\(UUID().uuidString)")
            try data.write(to: file)
            return file
        }
    }
}

private func entry(_ path: String, _ data: Data) -> VoiceFile {
    VoiceFile(path, data.count, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
}

@MainActor
@Suite struct VoiceFilesTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
    private let first = Data("first file".utf8)
    private let second = Data("the second one".utf8)
    private var files: [VoiceFile] { [entry("a/one.bin", first), entry("b/two.bin", second)] }

    private func make(_ server: PretendServer, free: Int = .max) -> VoiceFiles {
        VoiceFiles(folder: folder, files: files, fetch: server.fetch, free: { _ in free })
    }

    private func until(_ isTrue: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue())
    }

    private var server: PretendServer { PretendServer(["one.bin": first, "two.bin": second]) }

    @Test func downloadsChecksAndRemoves() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = server
        let voice = make(server)
        var readies = 0
        voice.onReady = { readies += 1 }
        #expect(voice.state == .missing && !voice.isReady)
        voice.download()
        voice.download()
        try await until { voice.state == .ready }
        #expect(voice.isReady && readies == 1 && server.names == ["one.bin", "two.bin"])
        #expect(try Data(contentsOf: voice.place(of: files[1])) == second)
        try await voice.check()
        // As long, but not the same.
        try Data("first pile".utf8).write(to: voice.place(of: files[0]))
        await #expect(throws: VoiceFiles.Failure.mismatch("a/one.bin")) { try await voice.check() }
        #expect(voice.state == .missing && !FileManager.default.fileExists(atPath: voice.place(of: files[0]).path))
        // Only the one that is gone.
        voice.download()
        try await until { voice.state == .ready }
        #expect(server.names == ["one.bin", "two.bin", "one.bin"])
        voice.remove()
        #expect(voice.state == .missing && !voice.isReady && !FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func keepsNoFileThatDoesNotMatch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = server
        server.change("two.bin", to: Data("something else".utf8))
        let voice = make(server)
        voice.download()
        try await until { if case .failed = voice.state { true } else { false } }
        #expect(!voice.isReady && !FileManager.default.fileExists(atPath: voice.place(of: files[1]).path))
        voice.refresh()
        #expect(voice.state == .failed(VoiceFiles.words(VoiceFiles.Failure.mismatch(""))))
    }

    @Test func canBeCancelledAndGoesOn() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = server
        server.hangsAt = "two.bin"
        let voice = make(server)
        voice.download()
        try await until { server.names.count == 2 }
        #expect(voice.state == .downloading(first.count))
        voice.cancel()
        #expect(voice.state == .missing)
        try await Task.sleep(for: .milliseconds(100))
        #expect(voice.state == .missing && !voice.isReady)
        server.hangsAt = nil
        voice.download()
        try await until { voice.state == .ready }
        #expect(server.names == ["one.bin", "two.bin", "two.bin"])
    }

    @Test func asksForNothingWithoutSpace() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = server
        let voice = make(server, free: VoiceFiles.spare)
        voice.download()
        try await until { if case .failed = voice.state { true } else { false } }
        #expect(server.names.isEmpty)
        #expect(voice.state == .failed("There is not enough free space. It needs 200 MB."))
    }

    /// What the library would otherwise fetch by itself must all be in the list.
    @Test func listsAllThatIsLoaded() {
        let paths = VoiceFiles.manifest.map(\.path)
        let pack = "v2.1/english_2026-10/"
        #expect(Set(paths).count == paths.count)
        for needed in ["bos_emb.bin", "text_embed_table.bin", "tokenizer.model", "bos_before_voice.bin", "speaker_proj_weight.bin"] {
            #expect(paths.contains(pack + "constants_bin/" + needed))
        }
        for voice in NaturalVoice.voices { #expect(paths.contains(pack + "constants_bin/\(voice).safetensors")) }
        #expect(paths.filter { $0.hasSuffix(".safetensors") }.count == NaturalVoice.voices.count)
        for model in ["pocket_state", "mimi_decoder"] { #expect(paths.contains(pack + model + ".mlmodelc/weights/weight.bin")) }
        #expect(paths.contains("encoder_recover_pinv.bin"))
        #expect(VoiceFiles.manifest.allSatisfy { $0.size > 0 && $0.hash.count == 64 && $0.hash.allSatisfy(\.isHexDigit) })
        #expect(VoiceFiles.megabytes(VoiceFiles.manifest.reduce(0) { $0 + $1.size }) == "307 MB")
        #expect(
            VoiceFiles.address(of: VoiceFiles.manifest[0]).absoluteString.hasPrefix(
                "https://huggingface.co/FluidInference/pocket-tts-coreml/resolve/c2e998e269e4d4b51f74061faddb8450cd8f9a9a/"))
        #expect(NaturalVoice.voices.map(NaturalVoice.title).contains("Stuart") && NaturalVoice.voices.contains(NaturalVoice.standard))
    }

    /// The real request, to a server on this Mac.
    @Test func fetchesAFileAndRefusesAnError() async throws {
        let server = try NWListener(using: .tcp, on: .any)
        server.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let isThere = data.map { String(decoding: $0, as: UTF8.self).hasPrefix("GET /there ") } == true
                let body = isThere ? "the file" : "no"
                let head = "HTTP/1.1 \(isThere ? "200 OK" : "404 Not Found")\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let (ports, port) = AsyncStream.makeStream(of: UInt16.self)
        server.stateUpdateHandler = { [weak server] state in
            if case .ready = state, let value = server?.port?.rawValue { port.yield(value) }
        }
        server.start(queue: .global())
        defer { server.cancel() }
        var found = ports.makeAsyncIterator()
        let at = "http://127.0.0.1:\(try #require(await found.next()))/"
        let file = try await VoiceFetch.fetch(URL(string: at + "there")!) { _ in }
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "the file")
        await #expect(throws: (any Error).self) { try await VoiceFetch.fetch(URL(string: at + "gone")!) { _ in } }
    }
}
