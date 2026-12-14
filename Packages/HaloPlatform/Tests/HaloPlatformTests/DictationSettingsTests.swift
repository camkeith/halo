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
        again.resetDictation()
        #expect(again.showHaloIn == "automatic")
        #expect(again.showLatency)
        #expect(again.showLastDictation)
    }

    @Test(arguments: [GlobeKeyAction.changeInputSource, .emojiAndSymbols, .startDictation, .systemDefault])
    func controlOptionOnWhenTheGlobeKeyActs(_ globe: GlobeKeyAction) {
        #expect(settings(globe: globe).controlOption)
    }

    @Test func controlOptionOffForDoNothing() {
        #expect(!settings(globe: .doNothing).controlOption)
    }

    @Test func availableInstructionKeyPreservesTheConfiguredKeyWhileVoiceOverChanges() {
        let settings = settings(globe: .emojiAndSymbols)
        settings.key = .controlOption
        #expect(settings.availableInstructionKey(voiceOverRunning: false) == .controlOption)
        #expect(settings.availableInstructionKey(voiceOverRunning: true) == nil)
        #expect(settings.availableInstructionKey(voiceOverRunning: false) == .controlOption)
        #expect(suite.defaults.string(forKey: DictationSettings.Key.key) == "controlOption")

        settings.key = .fn
        settings.controlOption = true
        #expect(settings.availableInstructionKey(voiceOverRunning: false) == .controlOption)
        #expect(settings.availableInstructionKey(voiceOverRunning: true) == .fn)
        #expect(settings.controlOption)
        #expect(settings.key == .fn)
    }

    @Test(arguments: [DictationKey.fn, .rightOption, .rightCommand])
    func availableInstructionKeyKeepsUnaffectedKeys(_ key: DictationKey) {
        let settings = settings()
        settings.key = key
        #expect(settings.availableInstructionKey(voiceOverRunning: false) == key)
        #expect(settings.availableInstructionKey(voiceOverRunning: true) == key)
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

    // MARK: Control and Option as the key (add-onboarding-shortcuts D2, D20)

    @Test func controlOptionKeyRoundTrips() {
        let first = settings()
        #expect(!first.hasStoredKey)
        first.key = .controlOption
        #expect(first.hasStoredKey)
        #expect(suite.defaults.string(forKey: DictationSettings.Key.key) == "controlOption")
        let second = settings()
        #expect(second.key == .controlOption)
        #expect(second.hasStoredKey)
    }

    @Test func unknownStoredKeyReadsFnButCountsAsStored() {
        suite.defaults.set("leftShift", forKey: DictationSettings.Key.key)
        let settings = settings()
        #expect(settings.key == .fn)
        #expect(settings.hasStoredKey)
    }

    @Test func controlOptionReadsTrueForTheKeyAndKeepsTheStoredChoice() {
        let settings = settings(globe: .doNothing)
        settings.controlOption = false
        settings.key = .controlOption
        #expect(settings.controlOption)
        #expect(!settings.keySpace)
        #expect(suite.defaults.object(forKey: DictationSettings.Key.controlOption) as? Bool == false)
        settings.key = .rightOption
        #expect(!settings.controlOption)
        settings.controlOption = true
        settings.key = .rightCommand
        #expect(settings.controlOption)
    }

    @Test func instructedKey() {
        let acting = settings(globe: .emojiAndSymbols)
        #expect(acting.instructedKey(globeActs: true) == .controlOption)
        acting.controlOption = false
        #expect(acting.instructedKey(globeActs: true) == .fn)
        acting.controlOption = true
        #expect(acting.instructedKey(globeActs: false) == .fn)
        for key in [DictationKey.rightOption, .rightCommand, .controlOption] {
            acting.key = key
            #expect(acting.instructedKey(globeActs: true) == key)
            #expect(acting.instructedKey(globeActs: false) == key)
        }
        // The no-argument form reads the Globe key's own action.
        acting.key = .fn
        #expect(acting.instructedKey == .controlOption)
        #expect(settings(globe: .doNothing).instructedKey == .fn)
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
}
