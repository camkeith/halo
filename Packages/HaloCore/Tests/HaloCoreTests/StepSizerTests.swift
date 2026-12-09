import HaloCore
import Testing

@Suite struct StepSizerTests {
    @Test func seedGivesTheEightyMillisecondStep() {
        #expect(StepSizer(seedMsPerToken: 0.2).nextTokens() == 400)
    }

    @Test func aSlowStepHalvesTheNext() {
        var sizer = StepSizer(seedMsPerToken: 0.2)
        sizer.record(tokens: 400, milliseconds: 150, thermalRose: false)
        // EWMA 0.3 x 0.375 + 0.7 x 0.2 = 0.2525 ms per token: the rule gives 316, halved to 158.
        #expect(sizer.nextTokens() == 158)

        sizer.record(tokens: 158, milliseconds: 40, thermalRose: false)
        let rule = Int(StepSizer.targetMilliseconds / sizer.millisecondsPerToken)
        #expect(sizer.nextTokens() == rule)
    }

    @Test func clampedBetweenSixteenAndFiveTwelve() {
        #expect(StepSizer(seedMsPerToken: 0.01).nextTokens() == 512)
        #expect(StepSizer(seedMsPerToken: 100).nextTokens() == 16)

        var slow = StepSizer(seedMsPerToken: 4)
        slow.record(tokens: 16, milliseconds: 400, thermalRose: false)
        #expect(slow.nextTokens() == 16)
    }

    @Test func thermalRiseHalves() {
        var sizer = StepSizer(seedMsPerToken: 0.2)
        sizer.record(tokens: 400, milliseconds: 80, thermalRose: true)
        #expect(sizer.nextTokens() == 200)
    }
}
