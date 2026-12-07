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
        // 70 words a list may keep and 30 joins it may drop: 100 counted words.
        let kept = Array(Self.longWords.prefix(70))
        let input = kept.enumerated().map { $0.offset < 30 ? "\($0.element) and" : $0.element }.joined(separator: " ")
        #expect(check(input, kept.prefix(69).joined(separator: " ")) == .lengthRatio)
        #expect(check(input, kept.joined(separator: " ")) == nil)
        #expect(check(Self.longWords.joined(separator: " "), kept.joined(separator: " ")) == .lostWord)
        let cued = (Self.longWords.prefix(49) + ["no", "wait"] + Self.longWords.dropFirst(49).prefix(49))
            .joined(separator: " ")
        #expect(cued.split(separator: " ").count == 100)
        #expect(check(cued, Self.longWords.prefix(50).joined(separator: " ")) == nil)
        #expect(check(cued, Self.longWords.prefix(44).joined(separator: " ")) == .lengthRatio)
        #expect(check("yes no", "yes yes no no") == .lengthRatio)
    }

    /// The restated words before a cue do not count against the output (R1: two cases of the shape).
    @Test(arguments: [
        ("send it to mark I mean send it to priya", "Send it to Priya."),
        ("call me at noon I mean call me at three", "Call me at three."),
    ])
    func restatedCorrectionPasses(input: String, output: String) {
        #expect(check(input, output) == nil)
        #expect(check(input, output.split(separator: " ").last.map(String.init) ?? "") == .lengthRatio)
    }

    /// A cue dropped with every other word kept presents the retracted value as final (R1: two cases of the shape).
    @Test(arguments: [
        (
            "the file is on the desktop I mean in downloads", "The file is on the desktop in downloads.",
            "The file is in Downloads."
        ),
        ("meet me at five no wait at six", "Meet me at 5 at 6.", "Meet me at 6."),
    ])
    func unappliedCorrection(input: String, kept: String, corrected: String) {
        #expect(check(input, kept) == .unappliedCorrection)
        #expect(check(input, corrected) == nil)
    }

    /// A content word dropped without a cue (R1: two cases of the shape); fillers, joins, number words and spelled
    /// letters may go.
    @Test func lostWord() {
        #expect(
            check(
                "my three priorities are hiring fundraising and shipping the beta",
                "My three priorities are:\n- Hiring\n- Fundraising\n- Shipping")
                == .lostWord)
        #expect(
            check(
                "my three priorities are hiring fundraising and shipping the beta",
                "My three priorities are:\n- Hiring\n- Fundraising\n- Shipping the beta")
                == nil)
        #expect(
            check(
                "please book the venue and the caterer for the offsite next friday",
                "Please book the venue for the offsite next Friday.") == .lostWord)
        #expect(check("the total came to forty two dollars and fifty cents", "The total came to $42.50.") != .lostWord)
        #expect(check("um my name is J O N", "My name is Jon.") == nil)
        #expect(check("we need to follow up tomorrow", "We need to follow-up tomorrow.") == nil)
        #expect(check("we are going to ship it to the team today", "We're gonna ship it to the team today.") == nil)
    }

    /// A negated contraction replaced by its bare verb flips the meaning, so the guard trips (review finding 1).
    @Test(arguments: [
        ("i don't want it", "I do want it."),
        ("it isn't ready", "It is ready."),
        ("the build wasn't green", "The build was green."),
        ("he doesn't agree", "He does agree."),
        ("he didn't go", "He did go."),
    ])
    func droppedNegationTrips(input: String, output: String) {
        #expect(check(input, output) == .lostWord)
    }

    @Test func keptNegationPasses() {
        #expect(check("i don't want it", "I don't want it.") == nil)
        #expect(check("i don't want it", "I do not want it.") == nil)
        #expect(check("it is not ready", "It isn't ready.") == nil)
    }

    @Test(arguments: [
        ("the answer is forty two", "The answer is 42."),
        ("the meeting is in room four fifteen", "The meeting is in room 415."),
        ("dial five five five one two one two", "Dial 5551212."),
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
        #expect(SpokenNumbers.values(in: "four fifteen").contains(415))
        #expect(SpokenNumbers.values(in: "eight oh two").contains(802))
        #expect(!SpokenNumbers.values(in: "four twelve then four fifteen").contains(412_415))
        #expect(SpokenNumbers.digitValues("$23,450") == [23_450])
        #expect(SpokenNumbers.digitValues("3:15pm") == [3, 15])
    }
}
