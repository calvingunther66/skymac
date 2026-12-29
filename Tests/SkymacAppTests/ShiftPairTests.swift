import Testing

@testable import SkymacApp

/// Both Shift keys together. Times are made up, and no key is pressed.
@Suite struct ShiftPairTests {
    /// Whether each of these made it answer: which of the two are down, and when.
    private func answers(_ steps: [(left: Bool, right: Bool, at: Double)], others: Bool = false, lastKey: Double = 0) -> [Bool] {
        var pair = ShiftPair()
        return steps.map { pair.hear(left: $0.left, right: $0.right, others: others, at: $0.at, lastKey: lastKey) }
    }

    @Test func bothTogetherAnswerOnce() {
        #expect(answers([(true, false, 10), (true, true, 10.1), (false, true, 10.3), (false, false, 10.4)]) == [false, false, true, false])
        #expect(answers([(false, true, 10), (true, true, 10.1), (false, true, 10.3), (false, false, 10.4)]) == [false, false, true, false])
        // Down and up in one event each.
        #expect(answers([(true, true, 10), (false, false, 10.2)]) == [false, true])
    }

    @Test func typingIsNotIt() {
        // One alone, and one after the other.
        #expect(!answers([(true, false, 10), (false, false, 10.1), (false, true, 10.2), (false, false, 10.3)]).contains(true))
        // A letter in between.
        #expect(!answers([(true, false, 10), (true, true, 10.1), (false, true, 10.3), (false, false, 10.4)], lastKey: 10.05).contains(true))
        // One held for a while, or both held for long.
        #expect(!answers([(true, false, 10), (true, true, 11), (true, false, 11.1), (false, false, 11.2)]).contains(true))
        #expect(!answers([(true, false, 10), (true, true, 10.1), (true, false, 12), (false, false, 12.1)]).contains(true))
        // With another modifier.
        #expect(!answers([(true, false, 10), (true, true, 10.1), (false, true, 10.3), (false, false, 10.4)], others: true).contains(true))
    }

    @Test func worksAgainOnceBothAreUp() {
        let twice = [(true, false, 10.0), (true, true, 10.1), (true, false, 10.2), (true, true, 10.3), (true, false, 10.4), (false, false, 10.5)]
        // The one that stays down does not begin another.
        #expect(answers(twice) == [false, false, true, false, false, false])
        #expect(answers(twice + [(true, true, 11), (false, false, 11.1)]).last == true)
    }
}
