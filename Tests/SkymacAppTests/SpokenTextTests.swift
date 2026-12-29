import Testing

@testable import SkymacApp

@Suite struct SpokenTextTests {
    @Test(arguments: [
        ("**Done.** See `notes`.", "Done. See notes."),
        ("Read https://www.example.com/a/b?q=1. Then stop.", "Read example.com. Then stop."),
        ("[The page](https://example.com/long) is open.", "The page is open."),
        ("Saved to /Users/ana/Documents/report.pdf.", "Saved to report.pdf."),
        ("It is in ~/Downloads, and/or on the desk.", "It is in Downloads, and/or on the desk."),
        ("All good 🎉 ✅", "All good"),
        ("It is 45% full & slow.", "It is 45 percent full and slow."),
        ("That costs $1, not $3.50 or €2 million.", "That costs one dollar, not three dollars and fifty cents or 2 million euros."),
        ("1 GB of 8GB, 20 °C, 5 kmh.", "1 gigabyte of 8 gigabytes, 20 degrees Celsius, 5 kmh."),
        ("- my_file\n- two", "my file\ntwo"),
        ("I need your OK to press “Send”.", "I need your OK to press “Send”."),
    ])
    func leavesOutWhatSoundsWrong(_ text: String, _ said: String) {
        #expect(SpokenText.plain(text) == said)
    }

    @Test(arguments: [
        ("It is $1,249.99.", "It is one thousand two hundred forty-nine dollars and ninety-nine cents."),
        ("1,249 files", "one thousand two hundred forty-nine files"),
        ("**$12,480.05**", "twelve thousand four hundred eighty dollars and five cents"),
        ("$1.01, $0.50 and $1.00", "one dollar and one cent, fifty cents and one dollar"),
        ("-$5, $-2 or −1,000", "minus five dollars, minus two dollars or minus one thousand"),
        ("$5 million and $1.25 billion", "five million dollars and one point two five billion dollars"),
        ("About 500,500.", "About five hundred thousand five hundred."),
        ("(1,234,567) and 1,200.05%", "(one million two hundred thirty-four thousand five hundred sixty-seven) and one thousand two hundred point zero five percent"),
        ("1,500 MB or €2,000", "one thousand five hundred megabytes or two thousand euros"),
    ])
    func writesAmountsAsWords(_ text: String, _ said: String) {
        #expect(SpokenText.plain(text) == said)
    }

    /// Read right as they are, or not to be told for sure: none of them may become another number.
    @Test(arguments: [
        "In 2026, at 10:30 on 12/29/2026, it was 2.4 gigabytes.", "Call +1 (555) 123-4567 or 555-1234.", "Version 1.2.3 of 10.0.0.1 and code A1,249.",
        "$5M, $1.5B, $10k and $5 bn", "$5-10, $5-$10 and 1,000-2,000", "$1.5 or $1,24 or 12,34,567", "A$5, 1,000s and 0,500",
        "$99999999999999999999",
    ])
    func leavesOtherNumbersAlone(_ text: String) {
        #expect(SpokenText.plain(text) == text)
    }

    @Test func putsNoUnitInTheMiddleOfAnAmount() {
        for text in ["€5M", "£10k", "€5-10", "€5.5M"] { #expect(SpokenText.plain(text) == text) }
    }

    @Test func amountsStayWithinThePieces() {
        let text = SpokenText.plain(String(repeating: "$12,480.05 and ", count: 12) + "more.")
        let pieces = SpokenText.pieces(text)
        #expect(pieces.allSatisfy { $0.count <= SpokenText.longest })
        #expect(pieces.joined(separator: " ") == text)
    }

    @Test func cutsIntoSentences() {
        #expect(SpokenText.pieces("It is 3.5 km. Go now!\nOr not?\n…") == ["It is 3.5 km.", "Go now!", "Or not?"])
        #expect(SpokenText.pieces(" \n!") == [])
    }

    @Test func cutsLongSentencesAndLosesNoWord() {
        let words = String(repeating: "one two three four five, ", count: 20) + "end."
        let pieces = SpokenText.pieces(words)
        #expect(pieces.count > 1 && pieces.allSatisfy { $0.count <= SpokenText.longest })
        #expect(pieces.joined(separator: " ") == words)
        #expect(pieces.dropLast().allSatisfy { $0.hasSuffix(",") })
        let unbroken = String(repeating: "x", count: 250)
        #expect(SpokenText.pieces(unbroken).map(\.count) == [100, 100, 50])
    }
}
