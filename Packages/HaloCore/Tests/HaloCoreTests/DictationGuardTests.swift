import Foundation
import HaloCore
import Testing

@Suite struct DictationGuardTests {
    private let start = ContinuousClock.now

    private func at(_ seconds: Double) -> ContinuousClock.Instant {
        start + .milliseconds(Int(seconds * 1_000))
    }

    @Test func heldFromKeyDownUntilOneSecondAfterSettled() {
        var dictation = DictationGuard()
        let session = UUID()
        #expect(!dictation.isHeld(at: at(0)))

        dictation.keyDown(session: session)
        #expect(dictation.isHeld(at: at(0)))

        dictation.settled(session: session, at: at(2))
        #expect(dictation.isHeld(at: at(2.9)))
        #expect(!dictation.isHeld(at: at(3)))
        #expect(dictation.releaseTime == at(3))
    }

    @Test func unmatchedSettledChangesNothing() {
        var dictation = DictationGuard()
        dictation.settled(session: UUID(), at: at(1))
        #expect(!dictation.isHeld(at: at(1)))
        #expect(dictation.releaseTime == nil)

        let session = UUID()
        dictation.keyDown(session: session)
        dictation.settled(session: UUID(), at: at(1))
        #expect(dictation.isHeld(at: at(5)))
        #expect(dictation.releaseTime == nil)
    }

    @Test func overlappingSessionsHoldUntilTheLastSettles() {
        var dictation = DictationGuard()
        let first = UUID()
        let second = UUID()
        dictation.keyDown(session: first)
        dictation.keyDown(session: second)

        dictation.settled(session: first, at: at(1))
        #expect(dictation.isHeld(at: at(4)))

        dictation.settled(session: second, at: at(4))
        #expect(dictation.isHeld(at: at(4.9)))
        #expect(!dictation.isHeld(at: at(5)))
    }

    @Test func aNewKeyDownDuringTheHoldOverHoldsAgain() {
        var dictation = DictationGuard()
        let first = UUID()
        dictation.keyDown(session: first)
        dictation.settled(session: first, at: at(1))
        dictation.keyDown(session: UUID())
        #expect(dictation.isHeld(at: at(10)))
        #expect(dictation.releaseTime == nil)
    }

    @Test func handsFreeHoldsWithoutAnElapsedTimeRelease() {
        var dictation = DictationGuard()
        dictation.keyDown(session: UUID())
        #expect(dictation.isHeld(at: at(600)))
    }

    @Test func aCommandReleasesAtOnce() {
        var dictation = DictationGuard()
        let command = UUID()
        dictation.keyDown(session: command)
        #expect(dictation.isHeld(at: at(2)))
        dictation.settled(session: command, at: at(2), holdOver: .zero)
        #expect(!dictation.isHeld(at: at(2)))
    }

    @Test func aCommandNeverShortensTheProtectionOfADictation() {
        var dictation = DictationGuard()
        let command = UUID()
        let words = UUID()
        dictation.keyDown(session: command)
        dictation.keyDown(session: words)
        dictation.settled(session: command, at: at(1), holdOver: .zero)
        #expect(dictation.isHeld(at: at(5)))
        dictation.settled(session: words, at: at(5))
        #expect(dictation.isHeld(at: at(5.9)))
        #expect(!dictation.isHeld(at: at(6)))

        // The dictation settles first, and the command within its hold-over.
        let earlier = UUID()
        let later = UUID()
        dictation.keyDown(session: earlier)
        dictation.keyDown(session: later)
        dictation.settled(session: earlier, at: at(10))
        dictation.settled(session: later, at: at(10.2), holdOver: .zero)
        #expect(dictation.isHeld(at: at(10.9)))
        #expect(!dictation.isHeld(at: at(11)))
    }
}
