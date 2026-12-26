import Foundation
import Testing

@testable import HaloPlatform

/// Meeting preferences in a temporary defaults suite (add-meeting-capture D17); the real domain is never written.
@MainActor @Suite struct MeetingSettingsTests {
    private func suite() -> UserDefaults {
        let name = "MeetingSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func defaults() {
        let settings = MeetingSettings(defaults: suite())
        #expect(settings.askWhenCallStarts)
        #expect(settings.autoStopSilence)
        #expect(settings.consentReminder)
        #expect(settings.separateSpeakers)
        #expect(!settings.showLiveCaptions, "the live captions card is opt-in")
        #expect(!settings.consentShown)
        #expect(!settings.firstUseDone)
        #expect(!settings.presentingHintShown)
        #expect(settings.audioRetention == .thirtyDays)
        #expect(settings.othersAudioRetention == .sevenDays)
        #expect(settings.audioRetention(for: .me) == .thirtyDays)
        #expect(settings.audioRetention(for: .others) == .sevenDays)
        #expect(settings.lastProbe == nil)
    }

    @Test func calendarDetectionRequiresBothChoices() {
        let defaults = suite()
        let settings = MeetingSettings(defaults: defaults)
        #expect(settings.askWhenCallStarts)
        #expect(!settings.calendarCallDetectionEnabled)
        settings.recognizeCallsFromCalendar = true
        #expect(settings.calendarCallDetectionEnabled)
        #expect(MeetingSettings(defaults: defaults).calendarCallDetectionEnabled)
        settings.askWhenCallStarts = false
        #expect(!settings.calendarCallDetectionEnabled)
    }

    @Test func valuesRoundTripThroughTheirKeys() {
        let defaults = suite()
        let settings = MeetingSettings(defaults: defaults)
        settings.askWhenCallStarts = false
        settings.autoStopSilence = false
        settings.consentReminder = false
        settings.separateSpeakers = false
        settings.showLiveCaptions = true
        settings.consentShown = true
        settings.firstUseDone = true
        settings.presentingHintShown = true
        settings.audioRetention = .untilTranscribed
        settings.setAudioRetention(.ninetyDays, for: .others)
        settings.lastProbe = .notGranted

        #expect(defaults.bool(forKey: "meetings.askWhenCallStarts") == false)
        #expect(defaults.object(forKey: "meetings.separateSpeakers") as? Bool == false)
        #expect(defaults.object(forKey: "meetings.showLiveCaptions") as? Bool == true)
        #expect(defaults.string(forKey: "meetings.audioRetention") == "untilTranscribed")
        #expect(defaults.string(forKey: "meetings.othersAudioRetention") == "ninetyDays")
        #expect(defaults.string(forKey: "meetings.lastProbe") == "notGranted")
        let reread = MeetingSettings(defaults: defaults)
        #expect(!reread.askWhenCallStarts)
        #expect(!reread.autoStopSilence)
        #expect(!reread.consentReminder)
        #expect(!reread.separateSpeakers)
        #expect(reread.showLiveCaptions)
        #expect(reread.consentShown)
        #expect(reread.firstUseDone)
        #expect(reread.presentingHintShown)
        #expect(reread.audioRetention == .untilTranscribed)
        #expect(reread.othersAudioRetention == .ninetyDays)
        #expect(reread.lastProbe == .notGranted)

        reread.lastProbe = nil
        #expect(MeetingSettings(defaults: defaults).lastProbe == nil)
    }

    @Test func retentionChoicesInPickerOrder() {
        #expect(
            MeetingAudioRetention.allCases.map(\.title) == [
                "7 days", "30 days", "90 days", "Until transcribed", "Forever",
            ])
        #expect(MeetingAudioRetention.thirtyDays.seconds == TimeInterval(30 * 86_400))
        #expect(MeetingAudioRetention.untilTranscribed.seconds == 0)
        #expect(MeetingAudioRetention.forever.seconds == nil)
    }

    @Test func anUnknownStoredValueFallsBackToTheDefault() {
        let defaults = suite()
        defaults.set("twoWeeks", forKey: "meetings.audioRetention")
        defaults.set("maybe", forKey: "meetings.lastProbe")
        let settings = MeetingSettings(defaults: defaults)
        #expect(settings.audioRetention == .thirtyDays)
        #expect(settings.othersAudioRetention == .sevenDays)
        #expect(settings.audioRetention(for: .me) == .thirtyDays)
        #expect(settings.audioRetention(for: .others) == .sevenDays)
        #expect(settings.lastProbe == nil)
    }
}
