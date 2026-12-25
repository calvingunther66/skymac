import Foundation
import RecorderDatabase
import RecorderShared

/// Says what kind of activity each new screen shows, whether it looks sensitive, and whether the person is still
/// doing the same thing. On trial: the answers are written to `frame_label`, and nothing else in skymac uses them.
///
/// Without a model in `FrameModel.folder`, or with the setting "off", nothing happens.
public actor FrameClassifier {
    struct Screen: Sendable {
        let frameID: Int64
        let time: Date
        let bundleID: String?
        let title: String?
        let url: String?
        let lines: [ScreenText.Line]
    }

    /// Defaults key: "off", or "trial", which is also the default.
    static let modeDefaultsKey = "frameClassifierMode"
    /// Screens that came in while the model was busy or loading. Labels are a bonus: the oldest go first.
    private static let mostWaiting = 32
    private static let idleSeconds: Double = 120
    private static let longestGap: TimeInterval = 3600

    private let database: DatabaseManager
    private let folder: URL
    private var model: FrameModel?
    private var isUnusable = false
    private var waiting: [Screen] = []
    private var worker: Task<Void, Never>?
    private var unload: Task<Void, Never>?
    private var recent: [(screen: Screen, vector: [Float])] = []

    public init(database: DatabaseManager) { self.init(database: database, folder: FrameModel.folder) }

    init(database: DatabaseManager, folder: URL) { (self.database, self.folder) = (database, folder) }

    /// Returns at once. The recorder never waits for a label.
    func add(_ screen: Screen) {
        guard !isUnusable, screen.lines.count >= 3, isOn else { return }
        waiting.append(screen)
        if waiting.count > Self.mostWaiting { waiting.removeFirst() }
        guard worker == nil else { return }
        unload?.cancel()
        worker = Task(priority: .utility) { await work() }
    }

    /// For tests.
    func finish() async { await worker?.value }

    private var isOn: Bool {
        let defaults = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard
        return defaults.string(forKey: Self.modeDefaultsKey) != "off"
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent("model.json").path)
    }

    private func work() async {
        while !waiting.isEmpty {
            let screen = waiting.removeFirst()
            do {
                if model == nil {
                    let began = ContinuousClock.now
                    model = try await FrameModel.load(from: folder)
                    Log.info("[FrameClassifier] Model loaded in \(ContinuousClock.now - began)", category: .processing)
                }
                try await label(screen)
            } catch {
                // Not again until the next start. The recording does not depend on it.
                Log.warning("[FrameClassifier] Stopped: \(error)", category: .processing)
                (isUnusable, model, waiting) = (true, nil, [])
            }
        }
        worker = nil
        // 8 GB is little. A person who stops working gets the memory back.
        unload = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleSeconds))
            guard !Task.isCancelled else { return }
            await self?.forgetModel()
        }
    }

    private func forgetModel() { if worker == nil { model = nil } }

    private func label(_ screen: Screen) async throws {
        guard let model else { return }
        let text = ScreenText.student(bundleID: screen.bundleID, title: screen.title, url: screen.url, lines: screen.lines)
        let answer = try await model.answer(text)
        let before = recent.filter { $0.screen.time < screen.time && screen.time.timeIntervalSince($0.screen.time) < Self.longestGap }
            .max { $0.screen.time < $1.screen.time }
        var same: Double?
        if let before {
            same = try await model.isSameTask(
                answer.vector, before.vector, seconds: screen.time.timeIntervalSince(before.screen.time),
                sameApp: before.screen.bundleID == screen.bundleID)
        }
        recent.append((screen, answer.vector))
        if recent.count > 8 { recent.removeFirst() }
        do {
            try await database.setFrameLabel(FrameLabel(
                frameID: screen.frameID, activity: Self.believed(answer.guess, answer.confidence, model.settings.believed),
                guess: answer.guess, confidence: answer.confidence, sensitive: answer.sensitive,
                sameTask: same, previousFrameID: before?.screen.frameID, model: model.settings.version))
        } catch {
            // For instance a frame that was deleted a moment ago.
            Log.debug("[FrameClassifier] Label not saved: \(error)", category: .processing)
        }
    }

    /// Nil means unsure. Only activities that the model is good at are ever believed.
    static func believed(_ guess: String, _ confidence: Double, _ limits: [String: Double]) -> String? {
        limits[guess].map { confidence >= $0 } == true ? guess : nil
    }
}
