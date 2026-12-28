import SkymacMemory

/// What works on a request. It only asks for steps, through `MacTools`: `Hands` decides.
/// This is all that `Agent` needs. The full contract is planned in docs/models.md.
@MainActor
protocol Brain: AnyObject {
    /// Where a request goes, in a word for the person.
    var place: String { get }
    /// The next run is for a program outside skymac: it gets nothing of the person's.
    var isForOutside: Bool { get set }
    /// It runs one task beside the others: nothing of the person's, and nothing to go on with.
    var isTask: Bool { get set }
    /// The latest run's conversation, as soon as it is known.
    var latestSession: String? { get set }
    /// `id` has to come with every tool call. Throws if it was stopped before an answer.
    func run(
        _ request: String, id: String, continuing session: String?, skills: [Skill], onTool: @escaping @MainActor (String) -> Void
    ) async throws -> Answer
    /// Ends the run that began last.
    func stop()
}

extension Brain {
    var isForOutside: Bool { get { false } set {} }
    var isTask: Bool { get { false } set {} }
    var latestSession: String? { get { nil } set {} }
}

struct Answer: Sendable {
    var text: String
    /// To go on with the same conversation later.
    var session: String?
    var isError: Bool
    /// All that was read and written for it, cached or not.
    var tokens = 0
}
