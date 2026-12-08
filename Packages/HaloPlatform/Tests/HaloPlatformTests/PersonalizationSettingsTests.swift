import Foundation
import Testing

@testable import HaloPlatform

@Suite @MainActor struct PersonalizationSettingsTests {
    private final class Suite {
        let name = "halo.personalization.\(UUID().uuidString)"
        var defaults: UserDefaults { UserDefaults(suiteName: name)! }

        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    @Test func defaultsFromAnEmptySuite() {
        let settings = PersonalizationSettings(defaults: Suite().defaults)
        #expect(settings.learn)
        #expect(settings.screenNames)
    }

    @Test func persistsAcrossInstances() {
        let suite = Suite()
        let settings = PersonalizationSettings(defaults: suite.defaults)
        settings.learn = false
        settings.screenNames = false
        #expect(suite.defaults.object(forKey: PersonalizationSettings.Key.learn) as? Bool == false)
        #expect(suite.defaults.object(forKey: PersonalizationSettings.Key.screenNames) as? Bool == false)

        let again = PersonalizationSettings(defaults: suite.defaults)
        #expect(!again.learn)
        #expect(!again.screenNames)
    }

    @Test func resetRestoresTheDefaults() {
        let suite = Suite()
        let settings = PersonalizationSettings(defaults: suite.defaults)
        settings.learn = false
        settings.screenNames = false
        settings.reset()
        #expect(settings.learn)
        #expect(settings.screenNames)
        let again = PersonalizationSettings(defaults: suite.defaults)
        #expect(again.learn)
        #expect(again.screenNames)
    }
}
