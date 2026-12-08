import HaloCore
import Testing

@testable import Halo

/// The model names onboarding and Diagnostics show (design.md D8).
@Suite struct ModelDisplayNameTests {
    @Test func everyRegistryModelHasAName() {
        for spec in ModelRegistry.all {
            #expect(!spec.displayName.isEmpty, "\(spec.id)")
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
}
