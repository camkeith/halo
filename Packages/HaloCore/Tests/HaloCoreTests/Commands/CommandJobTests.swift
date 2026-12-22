import Testing

@testable import HaloCore

@Suite struct CommandJobTests {
    private func words(_ count: Int) -> String { Array(repeating: "word", count: count).joined(separator: " ") }

    private func refusal(_ kind: CommandJob.Kind, _ source: String, _ instruction: String = "Make it shorter")
        -> CommandRefusal?
    {
        CommandJob.refusal(for: CommandJob(kind: kind, source: source, instruction: instruction), contextTokens: 16_000)
    }

    @Test func instructionLimits() {
        #expect(refusal(.change, "a", " \n") == .noInstruction)
        #expect(refusal(.change, "a", " \u{200B}\u{2060} \u{E0041}") == .noInstruction)
        #expect(refusal(.change, "a", "x") == nil)
        #expect(refusal(.change, "a", words(300)) == nil)
        #expect(refusal(.change, "a", words(301)) == .instructionTooLong)
        #expect(refusal(.change, "a", String(repeating: "字", count: 600)) == nil)
        #expect(refusal(.change, "a", String(repeating: "字", count: 601)) == .instructionTooLong)
    }

    @Test func changeLimits() {
        #expect(refusal(.change, words(1_500)) == nil)
        #expect(refusal(.change, words(1_501)) == .sourceTooLong)
        // 3,000 estimated tokens in few words.
        #expect(refusal(.change, String(repeating: "a", count: 10_500)) == nil)
        #expect(refusal(.change, String(repeating: "a", count: 10_501)) == .sourceTooLong)
        #expect(refusal(.change, String(repeating: "語", count: 3_000)) == nil)
        #expect(refusal(.change, String(repeating: "語", count: 3_001)) == .sourceTooLong)
    }

    @Test func aNoteMayFillTheContextThatTheReplyLeaves() {
        // 16,000 less the reply, the prompt and the five tokens of the instruction.
        let room = 16_000 - 2_048 - CommandJob.promptTokens - 5
        #expect(refusal(.write, String(repeating: "語", count: room)) == nil)
        #expect(refusal(.write, String(repeating: "語", count: room + 1)) == .sourceTooLong)
        #expect(refusal(.write, "") == nil)
    }

    @Test func aSmallContextAlsoLimitsAChange() {
        let job = CommandJob(kind: .change, source: words(1_000), instruction: "Fix it")
        #expect(CommandJob.refusal(for: job, contextTokens: 16_000) == nil)
        #expect(CommandJob.refusal(for: job, contextTokens: 4_000) == .sourceTooLong)
    }

    @Test func theReplyHasRoom() {
        let long = CommandJob(kind: .change, source: words(1_500), instruction: "Fix it")
        #expect(long.maxTokens >= CommandJob.tokens(long.source))
        #expect(long.maxTokens <= 4_096)
        #expect(CommandJob(kind: .change, source: words(5), instruction: "Expand it").maxTokens == 1_024)
        #expect(CommandJob(kind: .write, source: words(5), instruction: "A table").maxTokens == 2_048)
    }

    /// The outside parts are sorted, merged where they touch or overlap, and clamped at both ends, so a range past the
    /// end is empty rather than a trap; offsets count UTF-16 units (round 8 N4, run mutants J1, J2b, J4).
    @Test func outsideRangesAreSortedMergedAndClamped() {
        func job(_ source: String, _ outside: [Range<Int>]) -> CommandJob {
            CommandJob(kind: .write, source: source, instruction: "Write", outside: outside)
        }
        let source = "Jon pays. Cameron tiles. Pay now."
        #expect(job(source, [25..<33, 0..<9]).outsideRanges == [0..<9, 25..<33])
        #expect(job(source, [25..<33, 0..<9]).outsideParts == ["Jon pays.", "Pay now."])
        #expect(job(source, [0..<5, 3..<9, 9..<12]).outsideRanges == [0..<12])
        #expect(job(source, [-4..<3, 30..<500]).outsideRanges == [0..<3, 30..<33])
        #expect(job("abc", [10..<12]).outsideRanges == [])
        #expect(job("abc", [3..<3, 1..<1]).outsideRanges == [])
        #expect(job("abc", [10..<12]).ownText == "abc")
        // An emoji is two UTF-16 units.
        let emoji = "\u{1F600} Pay at https://example.com now."
        #expect(job(emoji, [3..<emoji.utf16.count]).outsideParts == ["Pay at https://example.com now."])
        #expect(job(emoji, [3..<emoji.utf16.count]).ownText == "\u{1F600} \n")
        // A cut part leaves a line break, so the person's text on both sides does not join into a new value.
        #expect(job("Pay 500 now", [5..<7]).ownText == "Pay 5\n now")
    }
}
