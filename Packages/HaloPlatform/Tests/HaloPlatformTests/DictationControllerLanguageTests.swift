import Foundation
import HaloCore
import HaloPlatform
import Testing

/// Which language a session uses (add-writing-styles-and-languages D7): the one remembered for the app in front at
/// key-down, kept until the session ends.
@MainActor
struct DictationControllerLanguageTests {
    private let rig = DictationRig()

    init() {
        rig.settings.addLanguage(.es)
        rig.settings.choose(.es, for: DictationRig.mail.bundleID)
        rig.settings.frontApp = { [weak rig] in
            rig?.controller.inProcessTarget?()?.app.bundleID ?? rig?.frontmost?.bundleID
        }
    }

    private func dictate() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
    }

    @Test func eachAppGetsItsOwnLanguage() async {
        rig.controller.startListening()
        rig.frontmost = DictationRig.mail
        await dictate()
        #expect(await eventually { rig.speech.requests.count == 1 })
        #expect(rig.speech.requests.last?.language == .es)
        #expect(rig.speech.log.contains("prewarm es"))
        #expect(await eventually { rig.controller.lastOutcome != nil })
        rig.advance(.seconds(2))

        rig.frontmost = DictationRig.notes
        await dictate()
        #expect(await eventually { rig.speech.requests.count == 2 })
        #expect(rig.speech.requests.last?.language == .en)
        #expect(await eventually { rig.controller.state == .idle || rig.controller.lastTranscript != nil })
    }

    @Test func aHandsFreeSessionKeepsItsLanguageWhenTheFocusMoves() async {
        rig.controller.startListening()
        rig.frontmost = DictationRig.mail
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(rig.controller.announcer.language == .es)
        // The focus moves, and the owner changes Mail's language: both are for the next dictation.
        rig.frontmost = DictationRig.notes
        rig.settings.choose(.en, for: DictationRig.mail.bundleID)
        #expect(rig.settings.language == .en)
        #expect(rig.controller.announcer.language == .es)
        #expect(await eventually { rig.speech.requests.count == 1 })
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await eventually { rig.controller.lastTranscript != nil })
        #expect(rig.speech.requests.map(\.language) == [.es])
    }

    @Test func thisSessionSaysItsLanguage() async {
        rig.controller.startListening()
        rig.frontmost = DictationRig.mail
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(rig.announcements == ["Listening, \(DictationLanguage.es.displayName())"])
        rig.escape()
    }

    /// The Ask panel is not the app in front, but the words go into Halo.
    @Test func halosOwnFieldUsesHalosLanguage() async {
        rig.settings.choose(.es, for: DictationRig.halo.bundleID)
        rig.frontmost = DictationRig.notes
        #expect(rig.settings.language == .en)
        rig.controller.inProcessTarget = {
            InProcessTarget(id: UUID(), app: DictationRig.halo, insert: { _, _ in true })
        }
        #expect(rig.settings.language == .es)
    }

    @Test func readinessAsksForTheLanguageInUse() {
        let english = SpeechServiceStatus(engines: [.parakeetV2: .ready], appleLanguages: [])
        rig.frontmost = DictationRig.notes
        #expect(rig.controller.canDictate(using: english))
        rig.frontmost = DictationRig.mail
        #expect(!rig.controller.canDictate(using: english))
    }
}
