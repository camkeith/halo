import HaloCore
import Testing

@Suite struct HardwareModelTiersTests {
    private let gibibyte = HardwareModelTiers.gibibyte
    private let downloadable = ModelRegistry.all.map(\.id)

    @Test func anAppleSiliconEightGBMacReportsEightGibibytes() {
        let reported: UInt64 = 8 * 1024 * 1024 * 1024
        let eight = 8 * gibibyte
        #expect(reported == eight)
        #expect(HardwareModelTiers.recommend(memoryBytes: eight).tier == .essentials)
    }

    @Test func thresholdsFollowTheDocumentedRows() {
        let justUnder8 = HardwareModelTiers.recommend(memoryBytes: 8 * gibibyte - 1)
        let eight = HardwareModelTiers.recommend(memoryBytes: 8 * gibibyte)
        let sixteen = HardwareModelTiers.recommend(memoryBytes: 16 * gibibyte)
        let twentyFour = HardwareModelTiers.recommend(memoryBytes: 24 * gibibyte)
        let thirtyTwo = HardwareModelTiers.recommend(memoryBytes: 32 * gibibyte)
        let fortyEight = HardwareModelTiers.recommend(memoryBytes: 48 * gibibyte)

        #expect(justUnder8.tier == .essentials)
        #expect(justUnder8 == eight)
        #expect(sixteen.tier == .gigabytes16)
        #expect(HardwareModelTiers.recommend(memoryBytes: 16 * gibibyte - 1).tier == .essentials)
        #expect(twentyFour.tier == .gigabytes24)
        #expect(HardwareModelTiers.recommend(memoryBytes: 32 * gibibyte - 1) == twentyFour)
        #expect(HardwareModelTiers.recommend(memoryBytes: 24 * gibibyte - 1).tier == .gigabytes16)
        #expect(thirtyTwo.tier == .gigabytes32)
        #expect(HardwareModelTiers.recommend(memoryBytes: 48 * gibibyte - 1).tier == .gigabytes32)
        #expect(fortyEight.tier == .gigabytes48)
    }

    @Test func eachTierNamesTheSynthesisModels() {
        let eight = HardwareModelTiers.recommend(memoryBytes: 8 * gibibyte)
        #expect(eight.modelID(for: .cleanup) == HardwareModelTiers.cleanupModelID)
        #expect(eight.modelID(for: .notes) == HardwareModelTiers.qwen4B)
        #expect(eight.modelID(for: .agent) == nil)
        #expect(eight.modelID(for: .rewrite) == nil)
        #expect(eight.modelID(for: .embeddings) == HardwareModelTiers.embeddingGemma)
        #expect(eight.assistantName == "Qwen3.5-4B")

        let sixteen = HardwareModelTiers.recommend(memoryBytes: 16 * gibibyte)
        #expect(sixteen.assistantModelID == HardwareModelTiers.qwen4B)
        #expect(sixteen.modelID(for: .agent) == HardwareModelTiers.qwen4B)
        #expect(sixteen.modelID(for: .rewrite) == HardwareModelTiers.qwen4B)

        let twentyFour = HardwareModelTiers.recommend(memoryBytes: 24 * gibibyte)
        #expect(twentyFour.assistantModelID == HardwareModelTiers.qwen9B)
        #expect(twentyFour.assistantName == "Qwen3.5-9B")
        #expect(twentyFour.modelID(for: .notes) == HardwareModelTiers.qwen9B)

        let thirtyTwo = HardwareModelTiers.recommend(memoryBytes: 32 * gibibyte)
        #expect(thirtyTwo.assistantModelID == HardwareModelTiers.qwen4Compact)
        #expect(thirtyTwo.assistantName == "Qwen4-35B-A3B")
        #expect(thirtyTwo.modelID(for: .agent) == HardwareModelTiers.qwen4Compact)

        let fortyEight = HardwareModelTiers.recommend(memoryBytes: 48 * gibibyte)
        #expect(fortyEight.assistantModelID == HardwareModelTiers.qwen4)
        #expect(fortyEight.assistantName == "Qwen4-35B-A3B")
        #expect(fortyEight.modelID(for: .agent) == HardwareModelTiers.qwen4)
        #expect(fortyEight.modelID(for: .rewrite) == HardwareModelTiers.qwen4)
        let joined = fortyEight.roles.compactMap(\.modelID).joined(separator: " ")
        #expect(!joined.contains("Qwen3.8-27B"))
        #expect(!joined.contains("2B"))
    }

    @Test func thePinnedStoreDoesNotContainTheAssistant() {
        let ids = Set(ModelRegistry.all.map(\.id))
        for bytes in [8, 16, 24, 32, 48].map({ $0 * gibibyte }) {
            let assistant = HardwareModelTiers.recommend(memoryBytes: bytes).assistantModelID
            #expect(!ids.contains(assistant))
        }
        #expect(
            ModelRegistry.onboarding.map(\.id) == [HardwareModelTiers.speechModelID, HardwareModelTiers.cleanupModelID])
    }

    @Test func defaultChecksAreSpeechAndCleanupUntilTheAssistantIsPinned() {
        let sixteen = 16 * gibibyte
        #expect(
            HardwareModelTiers.defaultSelection(memoryBytes: sixteen, downloadableIDs: downloadable)
                == [HardwareModelTiers.speechModelID, HardwareModelTiers.cleanupModelID])
        #expect(
            HardwareModelTiers.defaultSelection(memoryBytes: nil, downloadableIDs: downloadable)
                == [HardwareModelTiers.speechModelID, HardwareModelTiers.cleanupModelID])
        #expect(
            HardwareModelTiers.defaultSelection(memoryBytes: 8 * gibibyte - 1, downloadableIDs: downloadable)
                == [HardwareModelTiers.speechModelID, HardwareModelTiers.cleanupModelID])

        let pinned = downloadable + [HardwareModelTiers.qwen4B]
        #expect(
            HardwareModelTiers.defaultSelection(memoryBytes: sixteen, downloadableIDs: pinned)
                == [HardwareModelTiers.speechModelID, HardwareModelTiers.cleanupModelID, HardwareModelTiers.qwen4B])
        #expect(
            !HardwareModelTiers.defaultSelection(memoryBytes: 48 * gibibyte, downloadableIDs: pinned)
                .contains(HardwareModelTiers.qwen4B))
    }

    @Test func aClearedModelStaysOutOfTheSavedSelection() {
        let saved = [HardwareModelTiers.speechModelID]
        #expect(
            HardwareModelTiers.resolvedSelection(
                memoryBytes: 16 * gibibyte, downloadableIDs: downloadable, saved: saved)
                == saved)
        #expect(
            HardwareModelTiers.resolvedSelection(
                memoryBytes: 16 * gibibyte, downloadableIDs: downloadable, saved: nil
            ) == [HardwareModelTiers.speechModelID, HardwareModelTiers.cleanupModelID])
    }

    @Test func theLineShowsOnlyWhileTheChecksMatch() {
        #expect(
            HardwareModelTiers.visibleLine(selectionMatches: true, memoryKnown: true) == HardwareModelTiers.matchedLine)
        #expect(
            HardwareModelTiers.visibleLine(selectionMatches: true, memoryKnown: false)
                == HardwareModelTiers.unavailableLine)
        #expect(HardwareModelTiers.visibleLine(selectionMatches: false, memoryKnown: true) == nil)
        #expect(!HardwareModelTiers.matchedLine.contains("ready"))
        #expect(!HardwareModelTiers.matchedLine.contains("Qwen"))
    }
}
