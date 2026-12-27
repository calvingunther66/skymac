import Foundation
import Testing

@testable import SkymacModel

private let kit = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../ml/model-kit").standardized

/// A Python of 3.12 or newer. The system's python3 is too old.
private let python: String? = {
    let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    let installed = ["python3.14", "python3.13", "python3.12"].flatMap { name in path.map { "\($0)/\(name)" } }
    return ([kit.appending(path: ".venv/bin/python").path] + installed).first { python in
        guard FileManager.default.isExecutableFile(atPath: python) else { return false }
        let process = Process()
        process.executableURL = URL(filePath: python)
        process.arguments = ["-c", "import sys; sys.exit(sys.version_info < (3, 12))"]
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}()

private func stub(_ file: URL) throws -> Process {
    let process = Process()
    process.executableURL = URL(filePath: python!)
    process.arguments = ["-B", "-m", "model_kit.stub"]
    process.currentDirectoryURL = kit
    process.environment = ["SKYMAC_MODEL": file.path]
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
}

@Test(.enabled(if: python != nil, "no Python of 3.12 or newer was found"))
func thePythonStubChooses() async throws {
    let folder = folder()
    let hub = ModelHub(folder: folder)
    defer { hub.stop(); try? FileManager.default.removeItem(at: folder) }
    // Any name: the example takes it from its file.
    let file = try hub.add("mine")

    // The first time it is refused, and the owner is shown its card.
    let first = try stub(file)
    defer { first.terminate() }
    try await until { hub.models()[0].state == .wantsIn }
    try await until { !first.isRunning }
    #expect(first.terminationStatus != 0)
    let card = try #require(hub.models()[0].card)
    #expect(card == ModelCard(id: "mine", jobs: [.choose], senses: [.elements]))
    try hub.agree("mine", to: card)
    try hub.set(.use, for: .choose, of: "mine")

    let model = try stub(file)
    defer { model.terminate() }
    try await until { hub.model(using: .choose) == "mine" }
    #expect(await hub.choose("mine", goal: "archive this message", screen: screen()) == .pick("e2"))
    #expect(await hub.choose("mine", goal: "empty the bin", screen: screen()) == ModelAnswer.none)

    // Hanging up ends it.
    hub.stop()
    try await until { !model.isRunning }
}
