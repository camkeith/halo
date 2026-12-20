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
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(settings.audioRetention == .oneDay)
        #expect(settings.audioRetention.seconds == 86_400)
    }

    @Test func persistsRetention() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        settings.audioRetention = .sevenDays
        #expect(suite.defaults.string(forKey: AlwaysOnSettings.Key.audioRetention) == "sevenDays")

        let again = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(again.audioRetention == .sevenDays)
        #expect(again.audioRetention.seconds == 7 * 86_400)
    }

    @Test func unknownStoredValueFallsBackToOneDay() {
        let suite = Suite()
        suite.defaults.set("forever", forKey: AlwaysOnSettings.Key.audioRetention)
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(settings.audioRetention == .oneDay)
    }

    @Test func sevenDaysIsTheLongestOption() {
        let seconds = AlwaysOnAudioRetention.allCases.map(\.seconds)
        #expect(seconds.max() == AlwaysOnAudioRetention.sevenDays.seconds)
        #expect(AlwaysOnAudioRetention.sevenDays.seconds == 7 * 86_400)
    }

    @Test func textRetentionDefaultsToNinetyDays() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(settings.textRetention == .ninetyDays)
        #expect(AlwaysOnTextRetention.allCases.map(\.seconds) == [2_592_000, 7_776_000, 31_536_000, nil])
        #expect(AlwaysOnTextRetention.allCases.map(\.title) == ["30 days", "90 days", "1 year", "Forever"])
        settings.textRetention = .forever
        #expect(AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).textRetention == .forever)
        suite.defaults.set("always", forKey: AlwaysOnSettings.Key.textRetention)
        #expect(AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).textRetention == .ninetyDays)
    }

    /// Reading the settings, as the app does at launch, writes nothing: no Always-on key exists until the owner acts.
    @Test func readingWritesNoKey() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        _ = (settings.isOn, settings.ownerPaused, settings.ranCleanly, settings.needsConsent, settings.consentAt)
        _ = settings.consentText(chord: "⌃⇧⌘O")
        for key in AlwaysOnSettings.Key.all { #expect(suite.defaults.object(forKey: key) == nil, "\(key)") }
        #expect(AlwaysOnSettings.Key.all.allSatisfy { $0.hasPrefix("alwaysOn.") })
        #expect(Set(AlwaysOnSettings.Key.all).count == 7)
    }

    @Test func aFreshInstallIsOffWithoutConsent() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(!settings.isOn)
        #expect(!settings.ownerPaused)
        #expect(settings.ranCleanly)
        #expect(settings.needsConsent)
        #expect(settings.consentVersion == nil)
    }

    @Test func consentIsRecordedWithItsVersionAndTime() {
        let suite = Suite()
        let at = Date(timeIntervalSince1970: 1_766_000_000)
        AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).recordConsent(at: at)
        let again = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(again.consentVersion == AlwaysOnConsentText.version)
        #expect(again.consentAt == at)
        #expect(!again.needsConsent)
        suite.defaults.set(AlwaysOnConsentText.version - 1, forKey: AlwaysOnSettings.Key.consentVersion)
        #expect(AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).needsConsent)
    }

    @Test func theConsentTextFollowsTheWindows() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(settings.consentText(chord: "⌃⇧⌘O") == AlwaysOnConsentText())
        settings.textRetention = .forever
        settings.audioRetention = .sixHours
        #expect(
            settings.consentText(chord: nil) == AlwaysOnConsentText(wordsKept: nil, audioKept: "6 hours", chord: nil))
    }

    /// D4: a run ends cleanly only by turning it off or quitting; a pause keeps it unclean.
    @Test func cleanExitBookkeeping() {
        let suite = Suite()
        let settings = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        settings.markRunning()
        #expect(settings.isOn)
        #expect(!AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).ranCleanly)
        settings.setOwnerPaused(true)
        let paused = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(paused.ownerPaused)
        #expect(!paused.ranCleanly)
        settings.markCleanExit()
        #expect(AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).ranCleanly)
        #expect(AlwaysOnSettings(defaults: suite.defaults, domain: suite.name).isOn)
        settings.markRunning()
        settings.markOff()
        let off = AlwaysOnSettings(defaults: suite.defaults, domain: suite.name)
        #expect(!off.isOn)
        #expect(!off.ownerPaused)
        #expect(off.ranCleanly)
    }

    /// `UserDefaults` whose typed getters answer planted keys first, as the argument domain does for a launch argument,
    /// while the persistent domain holds only what was written. Nothing process-wide is touched.
    private final class ArgumentDefaults: UserDefaults {
        nonisolated(unsafe) let planted: [String: Any]

        init?(suiteName: String, planted: [String: Any]) {
            self.planted = planted
            super.init(suiteName: suiteName)
        }

        override func object(forKey key: String) -> Any? { planted[key] ?? super.object(forKey: key) }
        override func bool(forKey key: String) -> Bool { planted[key] as? Bool ?? super.bool(forKey: key) }
        override func integer(forKey key: String) -> Int { planted[key] as? Int ?? super.integer(forKey: key) }
        override func string(forKey key: String) -> String? { planted[key] as? String ?? super.string(forKey: key) }
        override func value(forKey key: String) -> Any? { planted[key] ?? super.value(forKey: key) }
        override func dictionaryRepresentation() -> [String: Any] {
            super.dictionaryRepresentation().merging(planted) { _, planted in planted }
        }
    }

    /// D5: a launch argument (`-alwaysOn.isOn YES -alwaysOn.consentVersion 1`) lands in the argument domain, which
    /// `UserDefaults` reads before the app's own choices. It neither turns Always-on on nor skips consent.
    @Test func aLaunchArgumentCannotTurnItOnOrSkipConsent() throws {
        let suite = Suite()
        let planted: [String: Any] = [
            AlwaysOnSettings.Key.isOn: true,
            AlwaysOnSettings.Key.consentVersion: AlwaysOnConsentText.version,
            AlwaysOnSettings.Key.consentAt: Date(),
            AlwaysOnSettings.Key.ranCleanly: true,
            AlwaysOnSettings.Key.audioRetention: AlwaysOnAudioRetention.sevenDays.rawValue,
        ]
        let defaults = try #require(ArgumentDefaults(suiteName: suite.name, planted: planted))
        #expect(defaults.bool(forKey: AlwaysOnSettings.Key.isOn), "the planted keys answer every getter")
        #expect(defaults.value(forKey: AlwaysOnSettings.Key.isOn) as? Bool == true)
        #expect(defaults.dictionaryRepresentation()[AlwaysOnSettings.Key.isOn] as? Bool == true)
        let settings = AlwaysOnSettings(defaults: defaults, domain: suite.name)
        #expect(!settings.isOn)
        #expect(settings.needsConsent)
        #expect(settings.consentAt == nil)
        #expect(settings.audioRetention == .oneDay)
        #expect(
            AlwaysOnState.restored(
                isOn: settings.isOn, ownerPaused: settings.ownerPaused, ranCleanly: settings.ranCleanly,
                automatic: []) == .off)
        // The owner's own choice, written to the persistent domain, still counts.
        settings.recordConsent(at: Date())
        settings.markRunning()
        let again = AlwaysOnSettings(defaults: defaults, domain: suite.name)
        #expect(again.isOn)
        #expect(!again.needsConsent)
        #expect(!again.ranCleanly)
    }
}
