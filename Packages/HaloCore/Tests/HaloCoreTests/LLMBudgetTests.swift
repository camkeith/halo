import HaloCore
import Testing

@Suite struct LLMBudgetTests {
    private static let gibibyte = HardwareModelTiers.gibibyte

    @Test func budgetOnTheDevMac() {
        #expect(LLMBudget.bytes(memoryBytes: 48 * Self.gibibyte, workingSetBytes: 40_201_000_000) == 38_053_516_352)
    }

    @Test func budgetIsCappedByMemoryLessEightGibibytes() {
        // A working set larger than memory - 8 GiB is capped there: 16 GiB gives 8 GiB - 2 GiB.
        #expect(
            LLMBudget.bytes(memoryBytes: 16 * Self.gibibyte, workingSetBytes: 12 * Self.gibibyte)
                == Int64(6 * Self.gibibyte))
    }

    @Test func noBudgetBelowSixteenGibibytes() {
        #expect(LLMBudget.bytes(memoryBytes: 8 * Self.gibibyte, workingSetBytes: 5_726_630_000) == nil)
    }

    @Test func fitFormulaAddsItsTerms() {
        let geometry = ModelGeometry(
            textWeightBytes: 2_000_000_000, decodeBytesPerToken: 3_000_000_000, kvBytesPerToken: 32_768,
            fixedStateBytes: 50_000_000, maxContext: 262_144)
        let expected: Int64 =
            2_000_000_000 + FitEstimator.runtimeBytes + 50_000_000 + 32_768 * 40_000
            + FitEstimator.prefillTransient(stepTokens: 512, context: 40_000, kvBytesPerToken: 32_768)
        #expect(FitEstimator.resident(geometry: geometry, context: FitEstimator.notesContext) == expected)
        #expect(
            FitEstimator.resident(geometry: geometry, context: 0, stepTokens: 16)
                < FitEstimator.resident(geometry: geometry, context: 0, stepTokens: 512))
    }

    @Test func transientIsActivationsPlusAShareOfTheCache() {
        // The step's activations, plus 82% of the KV cache (task 9.4).
        #expect(
            FitEstimator.prefillTransient(stepTokens: 512, context: 0, kvBytesPerToken: 32_768)
                == FitEstimator.prefillTransientBytesPerStepToken * 512)
        #expect(
            FitEstimator.prefillTransient(stepTokens: 512, context: 40_000, kvBytesPerToken: 32_768)
                == 383_000 * 512 + 32_768 * 40_000 * 82 / 100)
        #expect(
            FitEstimator.prefillTransient(stepTokens: 256, context: 40_000, kvBytesPerToken: 32_768)
                < FitEstimator.prefillTransient(stepTokens: 512, context: 40_000, kvBytesPerToken: 32_768))
    }

    @Test func refitMatchesTheDevMacMeasurements() {
        // Task 9.4 on the M4 Max: resident text weights, KV bytes per token and measured peaks at step 512. Every
        // prediction is within 0.3 GB.
        let rows: [(weights: Int64, kv: Int64, tokens: Int, peak: Int64)] = [
            (2_367_118_848, 32_768, 2_012, 3_523_140_924), (2_367_118_848, 32_768, 16_012, 4_052_195_944),
            (2_367_118_848, 32_768, 40_012, 5_747_249_768), (5_038_041_600, 32_768, 2_012, 6_014_521_098),
            (5_038_041_600, 32_768, 16_012, 6_769_716_752), (5_038_041_600, 32_768, 40_012, 8_449_633_806),
            (19_508_787_456, 20_480, 2_012, 20_244_917_562), (19_508_787_456, 20_480, 16_012, 20_749_989_096),
            (19_508_787_456, 20_480, 40_012, 21_676_881_096),
        ]
        for row in rows {
            let geometry = ModelGeometry(
                textWeightBytes: row.weights, decodeBytesPerToken: row.weights, kvBytesPerToken: row.kv,
                fixedStateBytes: 0, maxContext: row.tokens)
            let predicted = FitEstimator.resident(geometry: geometry, context: row.tokens)
            #expect(abs(predicted - row.peak) <= 300_000_000, "\(row.weights) \(row.tokens)")
        }
    }

    @Test func admissionAtExactlyPeakPlusMargin() {
        let peak: Int64 = 5_000_000_000
        let large = 48 * Self.gibibyte
        let small = 8 * Self.gibibyte
        #expect(Admission.admits(freeBytes: peak + Int64(Self.gibibyte), peakBytes: peak, memoryBytes: large))
        #expect(!Admission.admits(freeBytes: peak + Int64(Self.gibibyte) - 1, peakBytes: peak, memoryBytes: large))
        #expect(Admission.admits(freeBytes: peak + Int64(Self.gibibyte / 2), peakBytes: peak, memoryBytes: small))
        #expect(!Admission.admits(freeBytes: peak + Int64(Self.gibibyte / 2) - 1, peakBytes: peak, memoryBytes: small))
    }

    @Test func besideOnTheDevMac() {
        // The 35B-A3B resident at 40k (about 24 GB) and the 4B beside it at 16k (about 4.7 GB).
        let plan = ResidencyPlanner.plan(
            memoryBytes: 48 * Self.gibibyte, budgetBytes: 38_053_516_352, mainBytes: 24_000_000_000,
            secondBytes: 4_700_000_000, freeBytes: 12_000_000_000)
        #expect(plan == .beside)
    }

    @Test func borrowWhenAdmissionFailsEvenWithinBudget() {
        let plan = ResidencyPlanner.plan(
            memoryBytes: 48 * Self.gibibyte, budgetBytes: 38_053_516_352, mainBytes: 24_000_000_000,
            secondBytes: 4_700_000_000, freeBytes: 5_000_000_000)
        #expect(plan == .borrow)
    }

    @Test func borrowOnSixteenGibibytes() {
        // The 4B resident at 40k (about 5.5 GB) leaves no room in a 6 GiB budget for the 9B.
        let plan = ResidencyPlanner.plan(
            memoryBytes: 16 * Self.gibibyte, budgetBytes: Int64(6 * Self.gibibyte), mainBytes: 5_500_000_000,
            secondBytes: 8_000_000_000, freeBytes: 9_000_000_000)
        #expect(plan == .borrow)
    }

    @Test func refusedOnEightGibibytes() {
        let plan = ResidencyPlanner.plan(
            memoryBytes: 8 * Self.gibibyte, budgetBytes: nil, mainBytes: 0, secondBytes: 1_000_000_000,
            freeBytes: 6_000_000_000)
        #expect(plan == .refused)
    }

    @Test func eightGigabyteSentence() {
        #expect(EightGigabyteVerdict.sentence(freeBytes: 3_000_000_000) == "Close other apps to free about 1.8 GB.")
        #expect(EightGigabyteVerdict.sentence(freeBytes: 3_050_000_000) == "Close other apps to free about 1.8 GB.")
        #expect(EightGigabyteVerdict.sentence(freeBytes: 4_799_999_999) == "Close other apps to free about 0.1 GB.")
        #expect(EightGigabyteVerdict.sentence(freeBytes: 4_800_000_000) == "Runs now")
        #expect(EightGigabyteVerdict.sentence(freeBytes: 7_000_000_000) == "Runs now")
    }
}
