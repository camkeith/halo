import Foundation
import HaloCore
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

    @Test func textRetentionDefaultsToNinetyDays() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults)
        #expect(settings.textRetention == .ninetyDays)
        #expect(AlwaysOnTextRetention.allCases.map(\.seconds) == [2_592_000, 7_776_000, 31_536_000, nil])
        #expect(AlwaysOnTextRetention.allCases.map(\.title) == ["30 days", "90 days", "1 year", "Forever"])
        settings.textRetention = .forever
        #expect(AlwaysOnSettings(defaults: suite.defaults).textRetention == .forever)
        suite.defaults.set("always", forKey: AlwaysOnSettings.Key.textRetention)
        #expect(AlwaysOnSettings(defaults: suite.defaults).textRetention == .ninetyDays)
    }

    /// Reading the settings, as the app does at launch, writes nothing: no Always-on key exists until the owner acts.
    @Test func readingWritesNoKey() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults)
        _ = (settings.isOn, settings.ownerPaused, settings.ranCleanly, settings.needsConsent, settings.consentAt)
        _ = settings.consentText(chord: "⌃⇧⌘O")
        for key in AlwaysOnSettings.Key.all { #expect(suite.defaults.object(forKey: key) == nil, "\(key)") }
        #expect(AlwaysOnSettings.Key.all.allSatisfy { $0.hasPrefix("alwaysOn.") })
        #expect(Set(AlwaysOnSettings.Key.all).count == 7)
    }

    @Test func aFreshInstallIsOffWithoutConsent() {
        let settings = AlwaysOnSettings(defaults: Suite().defaults)
        #expect(!settings.isOn)
        #expect(!settings.ownerPaused)
        #expect(settings.ranCleanly)
        #expect(settings.needsConsent)
        #expect(settings.consentVersion == nil)
    }

    @Test func consentIsRecordedWithItsVersionAndTime() {
        let suite = Suite()
        let at = Date(timeIntervalSince1970: 1_766_000_000)
        AlwaysOnSettings(defaults: suite.defaults).recordConsent(at: at)
        let again = AlwaysOnSettings(defaults: suite.defaults)
        #expect(again.consentVersion == AlwaysOnConsentText.version)
        #expect(again.consentAt == at)
        #expect(!again.needsConsent)
        suite.defaults.set(AlwaysOnConsentText.version - 1, forKey: AlwaysOnSettings.Key.consentVersion)
        #expect(AlwaysOnSettings(defaults: suite.defaults).needsConsent)
    }

    @Test func theConsentTextFollowsTheWindows() {
        let settings = AlwaysOnSettings(defaults: Suite().defaults)
        #expect(settings.consentText(chord: "⌃⇧⌘O") == AlwaysOnConsentText())
        settings.textRetention = .forever
        settings.audioRetention = .sixHours
        #expect(
            settings.consentText(chord: nil) == AlwaysOnConsentText(wordsKept: nil, audioKept: "6 hours", chord: nil))
    }

    /// D4: a run ends cleanly only by turning it off or quitting; a pause keeps it unclean.
    @Test func cleanExitBookkeeping() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults)
        settings.markRunning()
        #expect(settings.isOn)
        #expect(!AlwaysOnSettings(defaults: suite.defaults).ranCleanly)
        settings.setOwnerPaused(true)
        let paused = AlwaysOnSettings(defaults: suite.defaults)
        #expect(paused.ownerPaused)
        #expect(!paused.ranCleanly)
        settings.markCleanExit()
        #expect(AlwaysOnSettings(defaults: suite.defaults).ranCleanly)
        #expect(AlwaysOnSettings(defaults: suite.defaults).isOn)
        settings.markRunning()
        settings.markOff()
        let off = AlwaysOnSettings(defaults: suite.defaults)
        #expect(!off.isOn)
        #expect(!off.ownerPaused)
        #expect(off.ranCleanly)
    }
}
