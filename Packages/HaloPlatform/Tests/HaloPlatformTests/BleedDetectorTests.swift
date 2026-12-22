import HaloCore
import Testing

@testable import HaloPlatform

/// Bleed detection and the gate rule (add-meeting-capture D10); pure, in meeting-timeline milliseconds.
@Suite struct BleedDetectorTests {
    static func segment(_ start: Int, _ end: Int, _ text: String) -> LiveTranscriptSegment {
        LiveTranscriptSegment(startMilliseconds: start, endMilliseconds: end, text: text)
    }

    static let heard = "so the quarterly numbers look strong and we should ship on friday"

    @Test func echoOnSpeakersTurnsTheGateOnOnce() {
        var detector = BleedDetector(route: .speakers)
        detector.addOthers(Self.segment(10_000, 14_000, Self.heard))
        let first = detector.addMe(Self.segment(10_500, 14_500, "the quarterly numbers look strong"))
        #expect(first == BleedDetector.Verdict(bleed: true, turnGateOn: false))
        detector.addOthers(Self.segment(40_000, 44_000, "we need the launch checklist before the review"))
        let second = detector.addMe(Self.segment(41_000, 44_500, "need the launch checklist before"))
        #expect(second == BleedDetector.Verdict(bleed: true, turnGateOn: true))
        #expect(detector.gateOn)
        detector.addOthers(Self.segment(50_000, 53_000, "and one more thing about the budget"))
        let third = detector.addMe(Self.segment(50_200, 53_200, "one more thing about the budget"))
        #expect(third == BleedDetector.Verdict(bleed: true, turnGateOn: false))
    }

    /// The microphone's copy can be confirmed before the call's words: asked again later, the segment is known as echo,
    /// and asking counts toward no gate (add-notch-meetings D13).
    @Test func anEchoConfirmedBeforeTheCallIsKnownOnceTheCallArrives() {
        var detector = BleedDetector(route: .speakers)
        let echo = Self.segment(10_500, 14_500, "the quarterly numbers look strong")
        let own = Self.segment(15_000, 16_000, "I will send the budget on Monday")
        #expect(!detector.addMe(echo).bleed)
        #expect(!detector.repeatsCall(echo))
        detector.addOthers(Self.segment(10_000, 14_000, Self.heard))
        #expect(detector.repeatsCall(echo) && detector.repeatsCall(echo) && detector.repeatsCall(echo))
        #expect(!detector.repeatsCall(own))
        #expect(!detector.gateOn)
    }

    @Test func headphonesNeverGate() {
        var detector = BleedDetector(route: .headphones)
        detector.addOthers(Self.segment(10_000, 14_000, Self.heard))
        detector.addOthers(Self.segment(20_000, 24_000, Self.heard))
        let first = detector.addMe(Self.segment(10_500, 14_500, "the quarterly numbers look strong"))
        let second = detector.addMe(Self.segment(20_500, 24_500, "the quarterly numbers look strong"))
        #expect(first.bleed && second.bleed)
        #expect(!first.turnGateOn && !second.turnGateOn)
        #expect(!detector.gateOn)
    }

    @Test func twoBleedSegmentsMoreThanSixtySecondsApartDoNotGate() {
        var detector = BleedDetector(route: .speakers)
        detector.addOthers(Self.segment(0, 4_000, Self.heard))
        let early = detector.addMe(Self.segment(500, 4_500, "the quarterly numbers look strong"))
        #expect(early.bleed)
        detector.addOthers(Self.segment(70_000, 74_000, Self.heard))
        let late = detector.addMe(Self.segment(70_500, 74_500, "the quarterly numbers look strong"))
        #expect(late == BleedDetector.Verdict(bleed: true, turnGateOn: false))
    }

    @Test func othersFartherThanThreeSecondsAreNotCompared() {
        let others = [Self.segment(0, 4_000, Self.heard)]
        #expect(!BleedDetector.isBleed(Self.segment(7_100, 9_000, "the quarterly numbers look strong"), others: others))
        #expect(BleedDetector.isBleed(Self.segment(6_900, 9_000, "the quarterly numbers look strong"), others: others))
    }

    @Test func fewerThanThreeSharedTrigramsIsNotBleed() {
        let others = [Self.segment(0, 4_000, Self.heard)]
        // "the quarterly numbers look" shares two trigrams.
        #expect(!BleedDetector.isBleed(Self.segment(0, 3_000, "the quarterly numbers look"), others: others))
        #expect(!BleedDetector.isBleed(Self.segment(0, 3_000, "I think we are on track"), others: others))
    }

    @Test func punctuationAndCaseAreIgnored() {
        let others = [Self.segment(0, 4_000, "So, the Quarterly NUMBERS look strong!")]
        #expect(BleedDetector.isBleed(Self.segment(0, 3_000, "the quarterly numbers... look strong."), others: others))
        let expected: Set<[String]> = [["hello", "world", "how"], ["world", "how", "are"]]
        #expect(BleedDetector.trigrams("Hello, World! How are") == expected)
    }

    @Test func aRouteChangeEndsTheGateAndStartsANewSpan() {
        var detector = BleedDetector(route: .speakers)
        detector.addOthers(Self.segment(0, 4_000, Self.heard))
        _ = detector.addMe(Self.segment(500, 4_500, "the quarterly numbers look strong"))
        detector.addOthers(Self.segment(10_000, 14_000, Self.heard))
        let gate = detector.addMe(Self.segment(10_500, 14_500, "the quarterly numbers look strong"))
        #expect(gate.turnGateOn)
        let turnOff = detector.routeChanged(to: .headphones)
        #expect(turnOff)
        #expect(!detector.gateOn)
        let again = detector.routeChanged(to: .speakers)
        #expect(!again)
        detector.addOthers(Self.segment(20_000, 24_000, Self.heard))
        let first = detector.addMe(Self.segment(20_500, 24_500, "the quarterly numbers look strong"))
        #expect(first == BleedDetector.Verdict(bleed: true, turnGateOn: false))
    }
}
