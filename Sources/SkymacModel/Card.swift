import Foundation

/// The questions that a model can take over.
public enum ModelJob: String, CaseIterable, Codable, Sendable {
    case route, choose, ground, plan, judge, answer, control

    /// What skymac asks for in this version.
    public static let used: [ModelJob] = [.choose, .plan]
    /// What the owner can set it to. `plan` acts on nothing yet, so it has no Use.
    public var settings: [JobSetting] {
        switch self {
        case .choose: [.off, .compare, .use]
        case .plan: [.off, .compare]
        default: []
        }
    }
}

public enum ModelSense: String, CaseIterable, Codable, Sendable { case elements, image, frames, audio, pointer }

public enum ModelPlace: String, Codable, Sendable { case thisMac, iPhone, hosted }

public enum JobSetting: String, Codable, Sendable { case off, compare, use }

/// What a model says about itself. skymac cannot check `place`.
public struct ModelCard: Equatable, Codable, Sendable {
    public var id: String
    public var jobs: Set<ModelJob>
    public var senses: Set<ModelSense>
    public var place: ModelPlace

    public init(id: String, jobs: Set<ModelJob>, senses: Set<ModelSense>, place: ModelPlace = .thisMac) {
        (self.id, self.jobs, self.senses, self.place) = (id, jobs, senses, place)
    }

    /// The jobs that skymac may give it. A model that cannot read a list of controls gets none.
    public var usable: [ModelJob] { senses.contains(.elements) ? ModelJob.used.filter(jobs.contains) : [] }

    /// 1 to 40 of a-z, 0-9 and -. It names a file.
    public static func isID(_ id: String) -> Bool {
        (1...40).contains(id.utf8.count) && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    /// From a hello that was checked.
    init?(_ json: JSON?) {
        guard let json, let id = json["id"]?.string, let place = json["place"]?.string.flatMap(ModelPlace.init),
            let jobs = json["jobs"]?.array, let senses = json["senses"]?.array
        else { return nil }
        self.init(
            id: id, jobs: Set(jobs.compactMap { $0.string.flatMap(ModelJob.init) }),
            senses: Set(senses.compactMap { $0.string.flatMap(ModelSense.init) }), place: place)
    }
}
