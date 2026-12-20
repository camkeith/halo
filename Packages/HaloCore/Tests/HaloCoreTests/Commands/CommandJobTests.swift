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
}
