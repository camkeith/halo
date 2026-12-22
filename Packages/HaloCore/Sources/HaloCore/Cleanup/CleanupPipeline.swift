/// The one cleanup pipeline (add-dictation-cleanup D1). The dictation controller, history's Retry and the model harness
/// all call it; only `generate` differs. Pure apart from `generate`: it reads nothing and logs nothing.
public enum CleanupPipeline {
    /// For `none`, only the line commands. Otherwise the rule pre-pass; on the model route, `generate`, the dash pass,
    /// snap 2 with `glossary` (add-personalization D7), the guard and the glossary lock against the transcript and the
    /// rule fallback; then the style finish. The glossary never reaches the model's request.
    public static func run(
        transcript: String, language: DictationLanguage, route: CleanupRoute, reason: CleanupReason,
        control: CleanupControl, terminal: Bool, glossary: Glossary = .empty, commonWords: CommonWords = CommonWords(),
        generate: @Sendable (CleanupModelRequest) async -> CleanupModelReply
    ) async -> CleanupOutcome {
        if route == .none {
            let text = CleanupRules.lineCommands(transcript, language: language, terminal: terminal)
            return CleanupOutcome(text: text, route: .none, reason: reason, trip: nil, modelMilliseconds: nil)
        }
        let prepassed = CleanupRules.apply(transcript, language: language, terminal: terminal)
        var outcome = CleanupOutcome(text: prepassed, route: .rules, reason: reason, trip: nil, modelMilliseconds: nil)
        if route == .model {
            let request = CleanupModelRequest(
                text: prepassed, control: control, deadlineMilliseconds: CleanupRouting.deadlineMilliseconds)
            let reply = await generate(request)
            outcome.modelMilliseconds = reply.modelMilliseconds
            if let text = reply.text {
                var output = CleanupRules.removeDashes(text, input: transcript)
                // Snap 2 restores a dictionary term the model re-cased or re-spaced; a dropped term trips the lock.
                output = SnapPass.apply(output, glossary: glossary, commonWords: commonWords).text
                if let trip = CleanupGuard.check(input: transcript, output: output)
                    ?? (GlossaryLock.check(input: transcript, output: output, glossary: glossary) ? .glossaryLock : nil)
                {
                    outcome.reason = .guardTripped
                    outcome.trip = trip
                } else {
                    outcome.text = output
                    outcome.route = .model
                }
            } else {
                outcome.reason = fallbackReason(reply.failure ?? .modelFailed)
            }
        }
        let finished = CleanupRules.finishStyleReport(outcome.text, style: control.style)
        outcome.text = finished.text
        outcome.droppedFinalPeriod = finished.droppedFinalPeriod
        return outcome
    }

    static func fallbackReason(_ failure: CleanupModelFailure) -> CleanupReason {
        switch failure {
        case .modelNotReady: .modelNotReady
        case .tooLong: .tooLong
        case .deadline: .deadline
        case .modelFailed: .modelFailed
        }
    }
}
