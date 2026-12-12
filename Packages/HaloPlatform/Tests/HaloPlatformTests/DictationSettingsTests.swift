import Foundation
import HaloCore
import HaloPlatform
import Testing

@MainActor
struct DictationSettingsTests {
    /// A fresh suite per test, removed at the end; never the app's real domain.
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.settings.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    private let suite = Suite()

    private func settings(globe: GlobeKeyAction = .doNothing) -> DictationSettings {
        DictationSettings(defaults: suite.defaults, globe: { globe })
    }

    @Test func defaults() {
        let settings = settings()
        #expect(settings.language == .en)
        #expect(!settings.hasStoredLanguage)
        #expect(settings.key == .fn)
        #expect(settings.keyBehavior == .hold)
        #expect(settings.keySpace)
        #expect(settings.microphone == .automatic)
        #expect(settings.microphoneName == nil)
        #expect(!settings.loginItemOffered)
        #expect(settings.speechPin == nil)
        #expect(settings.showHaloIn == "automatic")
        #expect(settings.showLatency)
        #expect(settings.showLastDictation)
        #expect(!settings.showRecentDictations)
    }

    @Test func speechPinRoundTripsAndResetClearsDictation() {
        let settings = settings()
        settings.speechPin = .parakeetV2
        settings.language = .de
        settings.key = .rightCommand
        let again = DictationSettings(defaults: suite.defaults, globe: { .doNothing })
        #expect(again.speechPin == .parakeetV2)
        #expect(again.language == .de)
        again.resetDictation()
        #expect(again.speechPin == nil)
        #expect(again.language == .en)
        #expect(again.key == .fn)
        let stored = DictationSettings(defaults: suite.defaults, globe: { .doNothing })
        #expect(stored.speechPin == nil)
        #expect(stored.language == .en)
        settings.showHaloIn = "notch"
        settings.showLatency = false
        settings.showLastDictation = false
        settings.showRecentDictations = true
        #expect(DictationSettings(defaults: suite.defaults, globe: { .doNothing }).showRecentDictations)
        again.resetDictation()
        #expect(again.showHaloIn == "automatic")
        #expect(again.showLatency)
        #expect(again.showLastDictation)
        #expect(!again.showRecentDictations)
    }

    @Test(arguments: [GlobeKeyAction.changeInputSource, .emojiAndSymbols, .startDictation, .systemDefault])
    func controlOptionOnWhenTheGlobeKeyActs(_ globe: GlobeKeyAction) {
        #expect(settings(globe: globe).controlOption)
    }

    @Test func controlOptionOffForDoNothing() {
        #expect(!settings(globe: .doNothing).controlOption)
    }

    @Test func explicitControlOptionWinsOverTheGlobeDefault() {
        settings(globe: .emojiAndSymbols).controlOption = false
        #expect(!settings(globe: .emojiAndSymbols).controlOption)
        settings(globe: .doNothing).controlOption = true
        #expect(settings(globe: .doNothing).controlOption)
    }

    @Test func keySpaceReadsFalseForOtherKeys() {
        let settings = settings()
        settings.key = .rightCommand
        #expect(!settings.keySpace)
        settings.key = .rightOption
        #expect(!settings.keySpace)
        settings.key = .fn
        #expect(settings.keySpace)
    }

    @Test func roundTripThroughTheSuite() {
        let first = settings()
        first.language = .de
        first.key = .rightOption
        first.keyBehavior = .tap
        first.keySpace = false
        first.microphone = .device(uid: "USB-1")
        first.microphoneName = "Desk Mic"
        first.loginItemOffered = true
        let second = settings()
        #expect(second.language == .de)
        #expect(second.hasStoredLanguage)
        #expect(second.key == .rightOption)
        #expect(second.keyBehavior == .tap)
        second.key = .fn
        #expect(!second.keySpace)
        #expect(second.microphone == .device(uid: "USB-1"))
        #expect(second.microphoneName == "Desk Mic")
        #expect(second.loginItemOffered)
        second.microphone = .automatic
        #expect(settings().microphone == .automatic)
        #expect(suite.defaults.string(forKey: DictationSettings.Key.microphone) == "automatic")
    }

    @Test func unknownStoredValuesFallBackToTheDefaults() {
        let defaults = suite.defaults
        defaults.set("xx", forKey: DictationSettings.Key.language)
        defaults.set("leftShift", forKey: DictationSettings.Key.key)
        defaults.set("press", forKey: DictationSettings.Key.keyBehavior)
        defaults.set("yes", forKey: DictationSettings.Key.controlOption)
        defaults.set("no", forKey: DictationSettings.Key.keySpace)
        let settings = settings(globe: .doNothing)
        #expect(settings.language == .en)
        #expect(settings.key == .fn)
        #expect(settings.keyBehavior == .hold)
        #expect(!settings.controlOption)
        #expect(settings.keySpace)
    }

    /// The notch and notice keys (improve-notch-island D20, task 13.1): their defaults, their stored values, unknown
    /// values falling back, and Reset Settings restoring every one.
    @Test func notchAndNoticeKeysRoundTripAndReset() {
        let fresh = settings()
        #expect(fresh.notchOpenOn == .hover)
        #expect(fresh.trackpadFeedback)
        #expect(!fresh.showRecentDictations)
        #expect(!fresh.presentingHintShown)
        #expect(!fresh.tipShown)
        #expect(fresh.showAttentionNotices)
        #expect(fresh.showBackgroundNotices)
        #expect(fresh.keepNoticesOnScreen == .standard)
        #expect(fresh.announceListening == .headphonesElseTone)

        fresh.notchOpenOn = .click
        fresh.trackpadFeedback = false
        fresh.showRecentDictations = true
        fresh.presentingHintShown = true
        fresh.tipShown = true
        fresh.showAttentionNotices = false
        fresh.showBackgroundNotices = false
        fresh.keepNoticesOnScreen = .untilClosed
        fresh.announceListening = .never
        let defaults = suite.defaults
        typealias Key = DictationSettings.Key
        #expect(defaults.string(forKey: Key.notchOpenOn) == "click")
        #expect(defaults.object(forKey: Key.trackpadFeedback) as? Bool == false)
        #expect(defaults.object(forKey: Key.showRecentDictations) as? Bool == true)
        #expect(defaults.object(forKey: Key.presentingHintShown) as? Bool == true)
        #expect(defaults.object(forKey: Key.tipShown) as? Bool == true)
        #expect(defaults.object(forKey: Key.showAttentionNotices) as? Bool == false)
        #expect(defaults.object(forKey: Key.showBackgroundNotices) as? Bool == false)
        #expect(defaults.string(forKey: Key.keepNoticesOnScreen) == "untilClosed")
        #expect(defaults.string(forKey: Key.announceListening) == "never")
        #expect(Key.notchOpenOn == "dictation.notch.openOn")
        #expect(Key.trackpadFeedback == "dictation.notch.trackpadFeedback")
        #expect(Key.showRecentDictations == "dictation.notch.showRecent")
        #expect(Key.presentingHintShown == "dictation.notch.presentingHintShown")
        #expect(Key.tipShown == "dictation.notch.tipShown")
        #expect(Key.showAttentionNotices == "notices.showAttention")
        #expect(Key.showBackgroundNotices == "notices.showBackground")
        #expect(Key.keepNoticesOnScreen == "notices.keepOnScreen")
        #expect(Key.announceListening == "notices.announceListening")

        let stored = settings()
        #expect(stored.notchOpenOn == .click)
        #expect(!stored.trackpadFeedback)
        #expect(stored.presentingHintShown)
        #expect(stored.tipShown)
        #expect(!stored.showAttentionNotices)
        #expect(!stored.showBackgroundNotices)
        #expect(stored.keepNoticesOnScreen == .untilClosed)
        #expect(stored.announceListening == .never)

        stored.resetDictation()
        let reset = settings()
        #expect(reset.notchOpenOn == .hover)
        #expect(reset.trackpadFeedback)
        #expect(!reset.showRecentDictations)
        #expect(!reset.presentingHintShown)
        #expect(!reset.tipShown)
        #expect(reset.showAttentionNotices)
        #expect(reset.showBackgroundNotices)
        #expect(reset.keepNoticesOnScreen == .standard)
        #expect(reset.announceListening == .headphonesElseTone)

        defaults.set("press", forKey: Key.notchOpenOn)
        defaults.set("forever", forKey: Key.keepNoticesOnScreen)
        #expect(settings().notchOpenOn == .hover)
        #expect(settings().keepNoticesOnScreen == .standard)
    }
}
