import Foundation
import Testing

@testable import HaloPlatform

@Suite @MainActor struct DictationHistorySettingsTests {
    private final class Suite {
        let name = "halo.history.\(UUID().uuidString)"
        var defaults: UserDefaults { UserDefaults(suiteName: name)! }

        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    private static let day: TimeInterval = 86_400

    @Test func defaultsFromAnEmptySuite() {
        let suite = Suite()
        let settings = DictationHistorySettings(defaults: suite.defaults)
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
        #expect(settings.showFineness)
        #expect(settings.effectiveAudioSeconds == 7 * Self.day)
    }

    @Test func persistsAcrossInstances() {
        let suite = Suite()
        let settings = DictationHistorySettings(defaults: suite.defaults)
        settings.keep = .forever
        settings.audio = .sevenDays
        settings.showFineness = false
        #expect(suite.defaults.string(forKey: DictationHistorySettings.Key.keep) == "forever")
        #expect(suite.defaults.string(forKey: DictationHistorySettings.Key.audio) == "sevenDays")
        #expect(suite.defaults.object(forKey: DictationHistorySettings.Key.showFineness) as? Bool == false)

        let again = DictationHistorySettings(defaults: suite.defaults)
        #expect(again.keep == .forever)
        #expect(again.audio == .sevenDays)
        #expect(!again.showFineness)
    }

    @Test func unknownStoredValuesFallBackToDefaults() {
        let suite = Suite()
        suite.defaults.set("fortnight", forKey: DictationHistorySettings.Key.keep)
        suite.defaults.set("always", forKey: DictationHistorySettings.Key.audio)
        let settings = DictationHistorySettings(defaults: suite.defaults)
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
    }

    @Test func pickerOrderAndTitles() {
        #expect(DictationKeep.allCases.map(\.title) == ["24 hours", "7 days", "30 days", "Forever", "Don't keep"])
        #expect(
            DictationAudioKeep.allCases.map(\.title) == [
                "Until transcribed", "24 hours", "7 days", "30 days", "Same as dictations",
            ])
    }

    @Test func audioIsTheShorterWindowForEveryPair() {
        let suite = Suite()
        let settings = DictationHistorySettings(defaults: suite.defaults)
        var pairs = 0
        for keep in DictationKeep.allCases {
            for audio in DictationAudioKeep.allCases {
                settings.keep = keep
                settings.audio = audio
                let expected: TimeInterval? =
                    switch (audio.seconds, keep.seconds) {
                    case (0, _): 0
                    case (nil, let keepSeconds): keepSeconds
                    case (let audioSeconds?, nil): audioSeconds
                    case (let audioSeconds?, let keepSeconds?): min(audioSeconds, keepSeconds)
                    }
                #expect(settings.effectiveAudioSeconds == expected, "keep \(keep) audio \(audio)")
                if let effective = settings.effectiveAudioSeconds, let keepSeconds = keep.seconds {
                    #expect(effective <= keepSeconds)
                }
                pairs += 1
            }
        }
        #expect(pairs == 25)
        settings.keep = .forever
        settings.audio = .sameAsDictations
        #expect(settings.effectiveAudioSeconds == nil)
        settings.audio = .untilTranscribed
        #expect(settings.effectiveAudioSeconds == 0)
    }

    @Test func audioChoicesForEachWindow() {
        #expect(DictationKeep.oneDay.audioChoices == [.untilTranscribed, .sameAsDictations])
        #expect(DictationKeep.sevenDays.audioChoices == [.untilTranscribed, .oneDay, .sameAsDictations])
        #expect(
            DictationKeep.thirtyDays.audioChoices == [.untilTranscribed, .oneDay, .sevenDays, .sameAsDictations])
        #expect(DictationKeep.forever.audioChoices == DictationAudioKeep.allCases)
        #expect(DictationKeep.off.audioChoices == [.untilTranscribed, .sameAsDictations])

        let suite = Suite()
        let settings = DictationHistorySettings(defaults: suite.defaults)
        settings.keep = .sevenDays
        #expect(settings.audioChoices == DictationKeep.sevenDays.audioChoices)
    }

    @Test func shrinkingTheWindowKeepsTheAudioChoiceAndClampsIt() {
        let suite = Suite()
        let settings = DictationHistorySettings(defaults: suite.defaults)
        settings.keep = .forever
        settings.audio = .thirtyDays
        settings.keep = .sevenDays
        #expect(settings.audio == .thirtyDays)
        #expect(settings.effectiveAudioSeconds == 7 * Self.day)
        #expect(suite.defaults.string(forKey: DictationHistorySettings.Key.audio) == "thirtyDays")

        // The 7-day default under a 7-day or 24-hour window stays 7 days, so a longer window later never lets audio
        // grow past it (audit round 5, finding 4).
        settings.keep = .thirtyDays
        settings.audio = .sevenDays
        settings.keep = .sevenDays
        #expect(settings.audio == .sevenDays)
        #expect(settings.effectiveAudioSeconds == 7 * Self.day)
        settings.keep = .oneDay
        #expect(settings.audio == .sevenDays)
        #expect(settings.effectiveAudioSeconds == Self.day)
        settings.keep = .forever
        #expect(settings.audio == .sevenDays)
        #expect(settings.effectiveAudioSeconds == 7 * Self.day)

        settings.audio = .oneDay
        settings.keep = .thirtyDays
        #expect(settings.audio == .oneDay)
        settings.audio = .untilTranscribed
        settings.keep = .oneDay
        #expect(settings.audio == .untilTranscribed)
    }

    @Test func dontKeepJournalsForTwentyFourHours() {
        #expect(DictationKeep.off.seconds == Self.day)
        #expect(DictationKeep.forever.seconds == nil)
        #expect(DictationKeep.thirtyDays.seconds == 30 * Self.day)
    }

    @Test func resetRestoresTheDefaults() {
        let suite = Suite()
        let settings = DictationHistorySettings(defaults: suite.defaults)
        settings.keep = .forever
        settings.audio = .thirtyDays
        settings.showFineness = false
        settings.reset()
        #expect(settings.keep == .thirtyDays)
        #expect(settings.audio == .sevenDays)
        #expect(settings.showFineness)
        let again = DictationHistorySettings(defaults: suite.defaults)
        #expect(again.keep == .thirtyDays)
        #expect(again.audio == .sevenDays)
        #expect(again.showFineness)
    }
}
