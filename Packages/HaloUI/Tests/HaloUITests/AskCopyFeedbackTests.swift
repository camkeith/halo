import Testing

@testable import HaloUI

struct AskCopyFeedbackTests {
    @Test func latestSuccessOwnsTwoSecondDeadline() {
        let start = ContinuousClock.now
        var feedback = AskCopyFeedback()
        feedback.confirm(at: start)
        let first = start + .seconds(2)
        #expect(feedback.deadline == first)

        feedback.confirm(at: start + .seconds(1))
        let second = start + .seconds(3)
        feedback.expire(first)
        #expect(feedback.deadline == second)
        feedback.expire(second)
        #expect(feedback.deadline == nil)
    }
}
