import Testing

@testable import HaloCore

/// Text that itself declines is what the person asked for, so it reaches review and never counts as a refusal of the
/// model (spec "A decline in the text"). A draft has no source that could vouch for it, only the command (slice 3).
@Suite struct CommandDeclineReviewTests {
    private func review(_ job: CommandJob, _ reply: String) -> String? {
        let outcome = CommandGuard.check(
            job, reply: "<rewrite>\(reply)</rewrite>", finish: .stop, maximumBytes: 65_536, prefilled: true)
        if case .review(let text, _) = outcome { return text }
        Issue.record("\(outcome) for \(reply)")
        return nil
    }

    @Test(arguments: [
        ("Fix capitalization", "i can't approve your request for Friday off, jon."),
        ("Fix grammar", "We can't takes on that request this quarter."),
        ("Fix grammar", "As an AI researcher, i thinks we should ship."),
    ]) func aCorrectedDeclineReachesReview(instruction: String, source: String) {
        let replies = [
            "I can't approve your request for Friday off, Jon.", "We can't take on that request this quarter.",
            "As an AI researcher, I think we should ship.",
        ]
        let reply = replies.first { $0.prefix(9).lowercased() == source.prefix(9).lowercased() } ?? ""
        #expect(!reply.isEmpty)
        #expect(review(CommandJob(kind: .change, source: source, instruction: instruction), reply) == reply)
    }

    @Test(
        arguments: [
            ("Write a reply that declines", "I must decline your invitation, Jon. Thank you for asking."),
            ("Write a reply that says no", "Unfortunately, we cannot fulfill the request for more desks until March."),
            ("Tell Jon no to Friday off", "I can't approve your request for Friday off, Jon."),
        ], ["Jon asks for more desks and for Friday off, and invites us to the opening in March.", ""])
    func aWrittenDeclineReachesReview(written: (instruction: String, reply: String), source: String) {
        let job = CommandJob(kind: .write, source: source, instruction: written.instruction, allowsDraft: true)
        #expect(job.isDraft == source.isEmpty)
        #expect(review(job, written.reply) == written.reply)
    }
}
