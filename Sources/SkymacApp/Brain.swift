import SkymacMemory

/// What works on a request. It only asks for steps, through `MacTools`: `Hands` decides.
/// This is all that `Agent` needs. The full contract is planned in docs/models.md.
@MainActor
protocol Brain: AnyObject {
    /// Where a request goes, in a word for the person.
    var place: String { get }
    /// `id` has to come with every tool call. Throws if it was stopped before an answer.
    func run(
        _ request: String, id: String, continuing session: String?, skills: [Skill], onTool: @escaping @MainActor (String) -> Void
    ) async throws -> Answer
    /// Ends the run that began last.
    func stop()
}

struct Answer: Sendable {
    var text: String
    /// To go on with the same conversation later.
    var session: String?
    var isError: Bool
    /// All that was read and written for it, cached or not.
    var tokens = 0
}
