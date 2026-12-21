import Foundation
import HaloCore
import HaloPlatform
import Testing

@testable import Halo

/// The model names onboarding and Diagnostics show (design.md D8).
@Suite struct ModelDisplayNameTests {
    @Test func everyRegistryModelHasAName() {
        for spec in ModelRegistry.all + ModelRegistry.meetings {
            #expect(!spec.displayName.isEmpty, "\(spec.id)")
            #expect(spec.displayName != spec.name, "\(spec.id)")
        }
    }

    @Test func namesMatchTheDesign() {
        #expect(ModelRegistry.parakeetUltra.displayName == "Parakeet Ultra")
        #expect(ModelRegistry.s1MiniQ4KM.displayName == "S1-mini")
        #expect(ModelRegistry.parakeetV2.displayName == "Parakeet TDT v2")
        #expect(ModelRegistry.parakeetCtc110m.displayName == "Parakeet CTC 110M")
        #expect(ModelRegistry.parakeetUltra.id == "parakeet-ultra-coreml")
        #expect(ModelRegistry.s1MiniQ4KM.id == "s1-mini-q4km")
        #expect(ModelRegistry.parakeetV2.id == "parakeet-tdt-v2-coreml")
    }

    /// add-meeting-capture D17.
    @Test func meetingModelsHaveTheirNames() {
        #expect(ModelRegistry.sileroVad.displayName == "Silero VAD")
        #expect(ModelRegistry.localVqe.displayName == "LocalVQE")
        #expect(ModelRegistry.speakerSeparation.displayName == "Speaker separation")
    }

    /// add-meeting-capture D17: Settings › Models lists `ModelRegistry.all` only, never the meeting models.
    @MainActor @Test func modelsPaneLeavesOutTheMeetingModels() {
        let name = "halo.models.meetings.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = UserDefaults(suiteName: name)!
        let choice = DownloadChoice(
            progress: OnboardingProgress(defaults: defaults), memoryBytes: 16 * HardwareModelTiers.gibibyte)
        let state = ModelsPaneBuilder.state(
            settings: DictationSettings(defaults: defaults, globe: { .doNothing }), speech: nil, coordinator: nil,
            chip: "Apple M4 Max", memoryBytes: 64 * HardwareModelTiers.gibibyte, freeBytes: 500_000_000_000,
            choice: choice)
        let listed = Set((state.speechRows + state.cleanupRows + state.searchRows).map(\.id))
        #expect(listed == Set(ModelRegistry.all.map(\.id)))
        for spec in ModelRegistry.meetings {
            #expect(!listed.contains(spec.id))
            #expect(!state.storageItems.contains { $0.id == spec.id })
        }
    }
}
