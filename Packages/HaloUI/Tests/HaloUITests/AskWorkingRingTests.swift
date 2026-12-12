import Testing

@testable import HaloUI

@MainActor @Suite struct AskWorkingRingTests {
    @Test func countAndAccessibilityValue() {
        let ring = AskWorkingRing(count: 2, writing: true, reduceMotion: false)
        #expect(ring.countText == "2")
        #expect(ring.accessibilityValue == "Writing in 2 chats")
        #expect(AskWorkingRing(count: 1, writing: true, reduceMotion: false).accessibilityValue == "Writing in 1 chat")
        #expect(AskWorkingRing(count: 2, writing: false, reduceMotion: false).accessibilityValue == "2 chats waiting")
    }

    @Test func arcOnlyMovesWhileWritingWithoutReduceMotion() {
        let writing = AskWorkingRing(count: 2, writing: true, reduceMotion: false)
        #expect(writing.angularVelocity == 150)
        #expect(AskWorkingRing(count: 2, writing: false, reduceMotion: false).angularVelocity == 0)
        #expect(AskWorkingRing(count: 2, writing: true, reduceMotion: true).angularVelocity == 0)
    }

    @Test func countAndRingUseNeutralInk() {
        #expect(AskWorkingRing.ink == HaloTokens.Color.ink2)
    }
}
