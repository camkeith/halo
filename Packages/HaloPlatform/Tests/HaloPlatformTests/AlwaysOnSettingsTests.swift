import Foundation
import Testing

@testable import HaloPlatform

@Suite @MainActor struct AlwaysOnSettingsTests {
    private final class Suite {
        let name = "halo.alwaysOn.\(UUID().uuidString)"
        var defaults: UserDefaults { UserDefaults(suiteName: name)! }

        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    @Test func defaultsToOneDay() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults)
        #expect(settings.audioRetention == .oneDay)
        #expect(settings.audioRetention.seconds == 86_400)
    }

    @Test func persistsRetention() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults)
        settings.audioRetention = .sevenDays
        #expect(suite.defaults.string(forKey: AlwaysOnSettings.Key.audioRetention) == "sevenDays")

        let again = AlwaysOnSettings(defaults: suite.defaults)
        #expect(again.audioRetention == .sevenDays)
        #expect(again.audioRetention.seconds == 7 * 86_400)
    }

    @Test func unknownStoredValueFallsBackToOneDay() {
        let suite = Suite()
        suite.defaults.set("forever", forKey: AlwaysOnSettings.Key.audioRetention)
        let settings = AlwaysOnSettings(defaults: suite.defaults)
        #expect(settings.audioRetention == .oneDay)
    }

    @Test func sevenDaysIsTheLongestOption() {
        let seconds = AlwaysOnAudioRetention.allCases.map(\.seconds)
        #expect(seconds.max() == AlwaysOnAudioRetention.sevenDays.seconds)
        #expect(AlwaysOnAudioRetention.sevenDays.seconds == 7 * 86_400)
    }
}
