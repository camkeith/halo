import Testing

@testable import HaloPlatform

/// The paired check's gate with fixed sample sets (add-capture-hub task 9.1, D12).
@Suite struct PairedVerdictTests {
    typealias Key = PairedVerdict.Key

    /// 20 values whose nearest-rank p50 is `p50` (the 10th) and p95 is `p95` (the 19th).
    static func samples(p50: Double, p95: Double) -> [Double] {
        Array(repeating: p50 - 1, count: 9) + Array(repeating: p50, count: 9) + [p95, p95 + 50]
    }

    /// A synthetic set that passes: the hub is faster at the end, equal at the start, warm well inside its limits.
    static func passing() -> [Key: [Double]] {
        var set: [Key: [Double]] = [:]
        for condition in PairedVerdict.Condition.allCases {
            let warm = condition == .warm
            set[Key(.old, condition, .keyToAudioMs)] = samples(p50: 48, p95: 50)
            set[Key(.hub, condition, .keyToAudioMs)] = warm ? samples(p50: 4, p95: 10) : samples(p50: 48, p95: 50)
            set[Key(.old, condition, .keyToDeliveredMs)] = samples(p50: 148, p95: 152)
            set[Key(.hub, condition, .keyToDeliveredMs)] =
                warm ? samples(p50: 104, p95: 110) : samples(p50: 148, p95: 152)
            set[Key(.old, condition, .endToInsertMs)] = samples(p50: 110, p95: 115)
            set[Key(.hub, condition, .endToInsertMs)] = samples(p50: 20, p95: 25)
            set[Key(.hub, condition, .finishMs)] = samples(p50: 10, p95: 20)
        }
        return set
    }

    @Test func percentilesAreNearestRank() {
        #expect(PairedVerdict.percentile(50, of: [3, 1, 2, 4]) == 2)
        #expect(PairedVerdict.percentile(95, of: Array(1...20).map(Double.init)) == 19)
        #expect(PairedVerdict.percentile(95, of: Array(1...40).map(Double.init)) == 38)
        #expect(PairedVerdict.percentile(50, of: [7]) == 7)
        #expect(PairedVerdict.percentile(50, of: []) == nil)
        let summary = PairedVerdict(Self.passing(), mode: .synthetic).summaries[Key(.hub, .cold, .finishMs)]
        #expect(summary == PairedVerdict.Summary(count: 20, p50: 10, p95: 20))
    }

    @Test func thePassingSetPasses() {
        let verdict = PairedVerdict(Self.passing(), mode: .synthetic)
        #expect(verdict.passed, "\(verdict.failures)")
        #expect(verdict.jsonLine().hasSuffix("\"verdict\":\"pass\"}"))
    }

    @Test func aHubEndToInsertP50AboveTheOldFails() {
        var set = Self.passing()
        set[Key(.hub, .cold, .endToInsertMs)] = Self.samples(p50: 111, p95: 115)
        let verdict = PairedVerdict(set, mode: .synthetic)
        #expect(verdict.failures == ["cold.endToInsertMs.p50"])
        #expect(verdict.jsonLine().contains("\"verdict\":\"fail\",\"failedRule\":\"cold.endToInsertMs.p50\""))
    }

    @Test func aWarmKeyToAudioP95Of13Fails() {
        var set = Self.passing()
        set[Key(.hub, .warm, .keyToAudioMs)] = Self.samples(p50: 4, p95: 13)
        #expect(PairedVerdict(set, mode: .synthetic).failures == ["warm.keyToAudioMs.limit"])
    }

    @Test func aWarmKeyToDeliveredP95Of113Fails() {
        var set = Self.passing()
        set[Key(.hub, .warm, .keyToDeliveredMs)] = Self.samples(p50: 104, p95: 113)
        #expect(PairedVerdict(set, mode: .synthetic).failures == ["warm.keyToDeliveredMs.limit"])
    }

    @Test func aHubP95TwoMillisecondsAboveTheOldPassesAndMoreFails() {
        var set = Self.passing()
        set[Key(.hub, .cold, .endToInsertMs)] = Self.samples(p50: 20, p95: 117)
        #expect(PairedVerdict(set, mode: .synthetic).passed)
        set[Key(.hub, .cold, .endToInsertMs)] = Self.samples(p50: 20, p95: 117.1)
        #expect(PairedVerdict(set, mode: .synthetic).failures == ["cold.endToInsertMs.p95"])
    }

    @Test func aColdKeyToAudioP50WithinHalfAMillisecondPassesInSyntheticMode() {
        var set = Self.passing()
        set[Key(.hub, .cold, .keyToAudioMs)] = Self.samples(p50: 48.4, p95: 50)
        #expect(PairedVerdict(set, mode: .synthetic).passed)
        set[Key(.hub, .cold, .keyToAudioMs)] = Self.samples(p50: 48.6, p95: 50)
        #expect(PairedVerdict(set, mode: .synthetic).failures == ["cold.keyToAudioMs.p50"])
    }

    @Test func realAppModeAllowsTwoMillisecondsAtP50AndChecksTheBudget() {
        var set = Self.passing()
        set[Key(.hub, .cold, .keyToAudioMs)] = Self.samples(p50: 50, p95: 50)
        #expect(PairedVerdict(set, mode: .realApp).passed)
        set[Key(.old, .cold, .endToInsertMs)] = Self.samples(p50: 400, p95: 600)
        set[Key(.hub, .cold, .endToInsertMs)] = Self.samples(p50: 310, p95: 450)
        #expect(PairedVerdict(set, mode: .realApp).failures == ["cold.endToInsertMs.budget"])
    }

    @Test func aDeviceStartP95ThreeMillisecondsAboveLegacyPasses() {
        let device: [Key: [Double]] = [
            Key(.old, .cold, .keyToAudioMs): Self.samples(p50: 33, p95: 40),
            Key(.hub, .cold, .keyToAudioMs): Self.samples(p50: 34, p95: 43),
            Key(.old, .cold, .keyToDeliveredMs): Self.samples(p50: 140, p95: 150),
            Key(.hub, .cold, .keyToDeliveredMs): Self.samples(p50: 45, p95: 55),
            Key(.hub, .cold, .finishMs): Self.samples(p50: 8, p95: 12),
        ]
        #expect(PairedVerdict(device, mode: .device).passed)
        var slower = device
        slower[Key(.hub, .cold, .keyToAudioMs)] = Self.samples(p50: 34, p95: 43.5)
        #expect(PairedVerdict(slower, mode: .device).failures == ["cold.keyToAudioMs.p95"])
        var late = device
        late[Key(.hub, .cold, .keyToDeliveredMs)] = Self.samples(p50: 140, p95: 150)
        #expect(PairedVerdict(late, mode: .device).failures == ["cold.keyToDeliveredMs.p50"])
    }

    @Test func aHubFinishP95Of26Fails() {
        var set = Self.passing()
        set[Key(.hub, .cold, .finishMs)] = Self.samples(p50: 10, p95: 26)
        #expect(PairedVerdict(set, mode: .synthetic).failures == ["cold.finishMs.limit"])
    }

    @Test func swappingThePathsOfAPassingSetFails() {
        var swapped: [Key: [Double]] = [:]
        for (key, values) in Self.passing() {
            swapped[Key(key.path == .hub ? .old : .hub, key.condition, key.metric)] = values
        }
        let verdict = PairedVerdict(swapped, mode: .synthetic)
        #expect(!verdict.passed)
        #expect(verdict.failures.contains("cold.endToInsertMs.p50"))
    }

    @Test func noSamplesOrAMissingPathFails() {
        #expect(PairedVerdict([:], mode: .synthetic).failures == ["noSamples"])
        var set = Self.passing()
        set[Key(.old, .warm, .endToInsertMs)] = nil
        #expect(PairedVerdict(set, mode: .synthetic).failures == ["warm.endToInsertMs.missing"])
    }
}
