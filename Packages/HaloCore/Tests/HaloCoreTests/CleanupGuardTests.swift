import HaloCore
import Testing

@Suite struct CleanupGuardTests {
    private func check(_ input: String, _ output: String) -> CleanupGuardTrip? {
        CleanupGuard.check(input: input, output: output)
    }

    /// 100 distinct letter-only words that are neither fillers nor spoken commands.
    private static let longWords: [String] = {
        let letters = Array("bcdfgjklpqrstvz")
        var words: [String] = []
        for first in letters {
            for second in letters where words.count < 100 { words.append("q\(first)o\(second)") }
        }
        return words
    }()

    @Test func emptyOutput() {
        #expect(check("send it", "") == .emptyOutput)
        #expect(check("um uh", "") == nil)
        #expect(check("um uh", "   ") == nil)
    }

    @Test func markdownEscape() {
        #expect(check("use snake_case here", "Use snake\\_case here.") == .markdownEscape)
        #expect(check("use snake_case here", "Use snake_case here.") == nil)
        #expect(check("tag \\# here", "Tag \\# here.") == nil)
    }

    @Test func lostIdentifier() {
        #expect(check("call getUserById now", "Call the user lookup now.") == .lostIdentifier)
        #expect(check("call getUserById now", "Call getUserById now.") == nil)
        #expect(
            check(
                "please call the getUserById function no wait the getUser function",
                "Please call the getUser function.") == nil)
        #expect(check("open v2 of the doc", "Open the doc.") == .lostIdentifier)
    }

    @Test func novelWord() {
        #expect(check("send the report today", "Send the report today, Superwhisper.") == .novelWord)
        #expect(check("send the report today", "Send the report today.") == nil)
        #expect(check("thanks for the help", "Thanks Superwhisper for the help.") == .novelWord)
        #expect(check("the answer is forty two", "The answer is 43.") == .novelWord)
    }

    @Test func lengthRatio() {
        let input = Self.longWords.joined(separator: " ")
        let short = Self.longWords.prefix(69).joined(separator: " ")
        #expect(check(input, short) == .lengthRatio)
        #expect(check(input, Self.longWords.prefix(70).joined(separator: " ")) == nil)
        let cued = (Self.longWords.prefix(49) + ["no", "wait"] + Self.longWords.dropFirst(49).prefix(49))
            .joined(separator: " ")
        #expect(cued.split(separator: " ").count == 100)
        #expect(check(cued, Self.longWords.prefix(50).joined(separator: " ")) == nil)
        #expect(check(cued, Self.longWords.prefix(44).joined(separator: " ")) == .lengthRatio)
        #expect(check("yes no", "yes yes no no") == .lengthRatio)
    }

    @Test(arguments: [
        ("the answer is forty two", "The answer is 42."),
        ("the call is at three fifteen p m", "The call is at 3:15pm."),
        (
            "the invoice came to twenty three thousand four hundred and fifty dollars",
            "The invoice came to $23,450."
        ),
        ("the launch is on march third twenty twenty six", "The launch is on March 3, 2026."),
        ("we meet at half past three", "We meet at half past 3."),
        ("it was the twenty first of may", "It was the 21st of May."),
        ("in nineteen ninety nine we left", "In 1999 we left."),
    ])
    func spokenNumbersPass(input: String, output: String) {
        #expect(check(input, output) == nil)
    }

    @Test func licensedForms() {
        #expect(check("my name is J O N", "My name is Jon.") == nil)
        #expect(check("email john dot smith at acme dot com", "Email john.smith@acme.com.") == nil)
        #expect(check("we are gonna ship it", "We are going to ship it.") == nil)
        #expect(check("i am sure we do not know", "I'm sure we don't know.") == nil)
        #expect(check("she ship the builds", "She shipped the build.") == nil)
        #expect(check("buy milk eggs and bread", "Buy:\n- milk\n- eggs\n- bread") == nil)
        #expect(check("first item second item third item", "1. first item\n2. second item\n3. third item") == nil)
    }

    @Test func spokenNumberValues() {
        #expect(SpokenNumbers.values(in: "forty two").contains(42))
        #expect(SpokenNumbers.values(in: "twenty three thousand four hundred and fifty").contains(23_450))
        #expect(SpokenNumbers.values(in: "march third twenty twenty six").isSuperset(of: [3, 2026]))
        #expect(SpokenNumbers.values(in: "three fifteen").isSuperset(of: [3, 15]))
        #expect(SpokenNumbers.values(in: "thirty first").contains(31))
        #expect(SpokenNumbers.values(in: "half past four").isSuperset(of: [30, 4]))
        #expect(SpokenNumbers.values(in: "nineteen oh five").contains(1905))
        #expect(SpokenNumbers.values(in: "two million").contains(2_000_000))
        #expect(SpokenNumbers.values(in: "a hundred and five").contains(105))
        #expect(SpokenNumbers.digitValues("$23,450") == [23_450])
        #expect(SpokenNumbers.digitValues("3:15pm") == [3, 15])
    }
}
