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
        #expect(!detector.mayRepeatCall(echo))
        detector.addOthers(Self.segment(10_000, 14_000, Self.heard))
        #expect(detector.mayRepeatCall(echo) && detector.mayRepeatCall(echo) && detector.mayRepeatCall(echo))
        #expect(!detector.mayRepeatCall(own))
        #expect(!detector.gateOn)
    }

    /// A few words are too short for the three shared trigrams. Over the call they cannot be told from an echo, even
    /// when the microphone's copy was transcribed differently; after it, only the same words count as one.
    @Test func aShortPhraseIsAnEchoWhileTheCallTalks() {
        var detector = BleedDetector(route: .speakers)
        detector.addOthers(Self.segment(1_000, 2_000, "Sounds good."))
        detector.addOthers(Self.segment(20_000, 24_000, "So, let's ship on Friday then."))
        func echo(_ start: Int, _ end: Int, _ text: String) -> Bool {
            let segment = Self.segment(start, end, text)
            #expect(!BleedDetector.isBleed(segment, others: [Self.segment(1_000, 2_000, "Sounds good.")]))
            return detector.mayRepeatCall(segment)
        }
        #expect(echo(1_050, 2_050, "Sounds good."))
        #expect(echo(1_050, 2_050, "Sound good!"), "heard a little differently")
        #expect(echo(1_900, 2_500, "Yes, exactly."), "said over the call")
        #expect(!echo(2_000, 2_600, "Yes, exactly."), "said right after it")
        #expect(echo(3_900, 4_600, "sounds good"), "the same words, just after")
        #expect(!echo(5_001, 5_600, "sounds good"), "the same words, more than 3 s later")
        #expect(echo(24_100, 24_900, "ship on friday"), "part of a sentence, just after")
        #expect(!echo(24_100, 24_900, "ship on Monday"))
        // Enough words to compare: said over the call, they are the person's own.
        #expect(!detector.mayRepeatCall(Self.segment(21_000, 23_000, "I will send the budget on Monday")))
        // Asked by the card only: the transcript's own rule and the gate stay as they are.
        #expect(!detector.addMe(Self.segment(1_050, 2_050, "Sounds good.")).bleed)
    }

    /// One word heard differently breaks up to three trigrams, so a call sentence of five to seven words shares too few
    /// for `isBleed`: the card also compares the words in order. The transcript's rule and the gate stay as they are.
    @Test(arguments: 5...9) func aSentenceHeardALittleDifferentlyIsAnEcho(words: Int) {
        let call = (0..<words).map { "word\($0)" }
        var detector = BleedDetector(route: .speakers)
        detector.addOthers(Self.segment(1_000, 3_000, call.joined(separator: " ")))
        for position in call.indices {
            var heard = call
            heard[position] = "other"
            let echo = Self.segment(1_060, 3_060, heard.joined(separator: " "))
            #expect(detector.mayRepeatCall(echo), "word \(position) of \(words)")
            heard.remove(at: position)
            #expect(detector.mayRepeatCall(Self.segment(1_060, 3_060, heard.joined(separator: " "))) || words == 5)
        }
    }

    /// From 60% of the words in the call's order on, a line counts as the call's; fewer, or the same words in another
    /// order, are the person's own, and so is everything said more than 3 s away.
    @Test func enoughWordsInTheCallsOrderAreAnEcho() {
        var detector = BleedDetector(route: .speakers)
        detector.addOthers(Self.segment(1_000, 2_000, "Can we ship"))
        detector.addOthers(Self.segment(2_100, 4_000, "the budget on Friday, Jon?"))
        func echo(_ text: String, _ start: Int = 1_500) -> Bool {
            detector.mayRepeatCall(Self.segment(start, start + 2_000, text))
        }
        #expect(echo("we skip the budget Friday"), "4 of 5, over two of the call's sentences")
        #expect(echo("we skip a budget Friday"), "3 of 5")
        #expect(!echo("we skip a budget Monday"), "2 of 5")
        #expect(!echo("Friday budget the ship we"), "the same words backwards")
        #expect(!echo("we skip the budget Friday", 7_001))
        #expect(
            !BleedDetector.isBleed(
                Self.segment(1_500, 3_500, "we skip the budget Friday"),
                others: [
                    Self.segment(2_100, 4_000, "the budget on Friday, Jon?")
                ]))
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
