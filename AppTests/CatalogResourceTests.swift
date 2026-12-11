import Foundation
import HaloCore
import Testing

@testable import Halo

/// The bundled catalog (add-llm-service D15, task 10.5): `ModelCatalog.json` ships in Halo.app, decodes, holds the
/// three tier defaults, and each tier default's spec equals its compiled registry spec.
@Suite struct CatalogResourceTests {
    @Test func theBundledCatalogDecodesWithTheTierDefaults() throws {
        let catalog = try #require(LanguageModelCoordinator.bundledCatalog())
        #expect(catalog.schema == ModelCatalog.schemaVersion)
        #expect(catalog.engine == .current)
        #expect(catalog.promptVersion == ModelCatalog.currentPromptVersion)
        #expect(catalog.gateVersion == ModelCatalog.currentGateVersion)
        #expect(catalog.entries.map(\.spec.id) == ModelRegistry.languageModels.map(\.id))
    }

    @Test func eachTierDefaultMatchesTheRegistry() throws {
        let catalog = try #require(LanguageModelCoordinator.bundledCatalog())
        for spec in ModelRegistry.languageModels {
            let entry = try #require(catalog.entries.first { $0.spec.id == spec.id }, "\(spec.id)")
            #expect(entry.spec == spec, "\(spec.id)")
            #expect(entry.geometry.textWeightBytes > 0 && entry.geometry.kvBytesPerToken > 0, "\(spec.id)")
        }
    }

    @Test func aBundleWithoutTheCatalogGivesNone() {
        #expect(LanguageModelCoordinator.bundledCatalog(in: Bundle(for: BundleMarker.self)) == nil)
    }
}

private final class BundleMarker {}
