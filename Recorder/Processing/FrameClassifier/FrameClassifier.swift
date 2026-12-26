import Foundation
import RecorderDatabase
import RecorderShared

/// Says what kind of activity each screen shows, whether it looks sensitive, and whether the person is still
/// doing the same thing. On trial: the answers are written to `frame_label`, and nothing else in skymac uses them.
///
/// Labels wait for power or an idle Mac (`BackgroundWork`). Screens are not held in memory for that: they are
/// taken from the database later. Without a model in `FrameModel.folder`, or with the setting "off", nothing happens.
public actor FrameClassifier {
    struct Screen: Sendable {
        let frameID: Int64
        let time: Date
        let bundleID: String?
        let title: String?
        let url: String?
        let lines: [ScreenText.Line]

        var text: String { ScreenText.student(bundleID: bundleID, title: title, url: url, lines: lines) }
    }

    /// Defaults key: "off", or "trial", which is also the default.
    static let modeDefaultsKey = "frameClassifierMode"
    /// Never the whole old history.
    static let furthestBack: TimeInterval = 3 * 86_400
    static let batch = 16
    private static let idleSeconds: Double = 120
    private static let longestGap: TimeInterval = 3600

    private let database: DatabaseManager
    private let folder: URL
    private var model: FrameModel?
    private var isUnusable = false
    private var loop: Task<Void, Never>?
    private var lastWork = Date.distantPast
    /// Frames with nothing to label, so that they are not looked at again.
    private var skipped: Set<Int64> = []
    private var recent: [(screen: Screen, vector: [Float])] = []

    public init(database: DatabaseManager) { self.init(database: database, folder: FrameModel.folder) }

    init(database: DatabaseManager, folder: URL) { (self.database, self.folder) = (database, folder) }

    public func start(conditions: @escaping @Sendable () -> WorkConditions) {
        loop?.cancel()
        loop = Task(priority: .background) { [weak self] in
            while !Task.isCancelled {
                guard let pause = await self?.turn(conditions) else { return }
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    public func stop() {
        loop?.cancel()
        (loop, model) = (nil, nil)
    }

    /// One batch, if this is a good time. Returns how long to wait.
    private func turn(_ conditions: @Sendable () -> WorkConditions) async -> Double {
        if isUnusable || !isOn || BackgroundWork.hold(conditions()) != nil {
            // The person is back: the memory goes back at once.
            model = nil
        } else {
            do {
                if try await labelBatch(conditions: conditions, label: label) > 0 {
                    lastWork = Date()
                } else if Date().timeIntervalSince(lastWork) > Self.idleSeconds {
                    model = nil
                }
            } catch {
                // Not again until the next start. The recording does not depend on it.
                Log.warning("[FrameClassifier] Stopped: \(error)", category: .processing)
                (isUnusable, model) = (true, nil)
            }
        }
        return model == nil ? 60 : 10
    }

    /// Labels the oldest unlabelled screens of the last days, in time order, and stops between two of them as soon
    /// as the Mac is wanted again. Returns how many were handed to `label`.
    @discardableResult
    func labelBatch(
        conditions: @Sendable () -> WorkConditions, label: (Screen) async throws -> Void, now: Date = Date()
    ) async throws -> Int {
        let ids = try await database.unlabelledFrameIDs(
            since: now - Self.furthestBack, excluding: skipped, limit: Self.batch)
        var done = 0
        for id in ids {
            if Task.isCancelled || !isOn || BackgroundWork.hold(conditions()) != nil {
                model = nil
                break
            }
            guard let screen = try await screen(frameID: id), screen.lines.count >= 3 else {
                skipped.insert(id)
                continue
            }
            try await label(screen)
            done += 1
        }
        return done
    }

    func screen(frameID: Int64) async throws -> Screen? {
        guard let source = try await database.labelSource(frameID: frameID) else { return nil }
        return Screen(
            frameID: frameID, time: source.time, bundleID: source.bundleID, title: source.title, url: source.url,
            lines: source.lines.map { ScreenText.Line(text: $0.text, height: $0.height) })
    }

    private var isOn: Bool {
        let defaults = UserDefaults(suiteName: "io.github.calvingunther66.skymac") ?? .standard
        return defaults.string(forKey: Self.modeDefaultsKey) != "off"
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent("model.json").path)
    }

    private func label(_ screen: Screen) async throws {
        if model == nil {
            let began = ContinuousClock.now
            model = try await FrameModel.load(from: folder)
            Log.info("[FrameClassifier] Model loaded in \(ContinuousClock.now - began)", category: .processing)
        }
        guard let model else { return }
        let answer = try await model.answer(screen.text)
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
            skipped.insert(screen.frameID)
            Log.debug("[FrameClassifier] Label not saved: \(error)", category: .processing)
        }
    }

    /// Nil means unsure. Only activities that the model is good at are ever believed.
    static func believed(_ guess: String, _ confidence: Double, _ limits: [String: Double]) -> String? {
        limits[guess].map { confidence >= $0 } == true ? guess : nil
    }
}
