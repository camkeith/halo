import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// The capture announcements (improve-notch-island D18, O18) with a fake poster, tone player, clock, VoiceOver
/// flag and output route.
@MainActor @Suite struct DictationAnnouncerTests {
    @MainActor final class Rig {
        let clock = ManualClock()
        var posted: [DictationAnnouncer.Announcement] = []
        var tones = 0
        var voiceOver = true
        var setting = AnnounceListening.headphonesElseTone
        var language: DictationLanguage?
        let headphones = HeadphonesFlag()
        var announcer: DictationAnnouncer!

        init() {
            announcer = DictationAnnouncer(
                post: { [unowned self] in posted.append($0) },
                playTone: { [unowned self] in tones += 1 },
                isVoiceOverEnabled: { [unowned self] in voiceOver },
                isHeadphones: { [headphones] in headphones.value },
                setting: { [unowned self] in setting },
                language: { [unowned self] in language },
                clock: clock)
        }

        var texts: [String] { posted.map(\.text) }

        /// A hold: key-down, then listening.
        func hold() {
            announcer.keyDown()
            announcer.stateChanged(from: .idle, to: Self.listening)
        }

        static let session = UUID()
        static let listening = DictationState.listening(.pushToTalk, sessionID: session)
        static let paused = DictationState.paused(.toggle, sessionID: session)
        static let finalizing = DictationState.finalizing(sessionID: session)
    }

    /// The route cache as the announcer sees it: read from any thread, never a CoreAudio read.
    final class HeadphonesFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        var value: Bool {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    // MARK: Listening by output route

    @Test func byDefaultListeningIsSpokenOnHeadphones() {
        let rig = Rig()
        rig.headphones.value = true
        rig.hold()
        #expect(rig.posted == [.init("Listening", priority: .high)])
        #expect(rig.tones == 0)
    }

    @Test func byDefaultSpeakersWithVoiceOverPlayTheToneAndSpeakNothing() {
        let rig = Rig()
        rig.hold()
        #expect(rig.posted.isEmpty)
        #expect(rig.tones == 1)
    }

    @Test func byDefaultSpeakersWithoutVoiceOverPlayAndSpeakNothing() {
        let rig = Rig()
        rig.voiceOver = false
        rig.hold()
        #expect(rig.posted.isEmpty)
        #expect(rig.tones == 0)
    }

    @Test func alwaysSpeakSpeaksOnSpeakers() {
        let rig = Rig()
        rig.setting = .always
        rig.hold()
        #expect(rig.texts == ["Listening"])
        #expect(rig.tones == 0)
    }

    @Test func toneOnlyPlaysTheToneOnHeadphonesToo() {
        let rig = Rig()
        rig.setting = .tone
        rig.headphones.value = true
        rig.hold()
        #expect(rig.posted.isEmpty)
        #expect(rig.tones == 1)
    }

    @Test func neverDoesNeither() {
        let rig = Rig()
        rig.setting = .never
        rig.headphones.value = true
        rig.hold()
        rig.setting = .never
        rig.headphones.value = false
        rig.clock.advance(by: .seconds(10))
        rig.announcer.stateChanged(from: Rig.listening, to: .idle)
        rig.hold()
        #expect(rig.posted.isEmpty)
        #expect(rig.tones == 0)
    }

    @Test func theCueIsChosenAtKeyDownFromTheCachedRoute() {
        let rig = Rig()
        rig.headphones.value = true
        rig.announcer.keyDown()
        // Unplugged after the key: this dictation keeps the cue chosen at the key.
        rig.headphones.value = false
        rig.announcer.stateChanged(from: .idle, to: Rig.listening)
        #expect(rig.texts == ["Listening"])
    }

    // MARK: Language (add-writing-styles-and-languages D7)

    @Test func listeningNamesTheLanguageReadAtKeyDown() {
        let rig = Rig()
        rig.headphones.value = true
        rig.language = .es
        rig.announcer.keyDown()
        // The focus moved to an app in another language before the state changed.
        rig.language = .de
        rig.announcer.stateChanged(from: .idle, to: Rig.listening)
        #expect(rig.posted == [.init("Listening, \(DictationLanguage.es.displayName())", priority: .high)])
        #expect(rig.announcer.language == .es)
    }

    @Test func oneLanguageIsNotNamed() {
        let rig = Rig()
        rig.headphones.value = true
        rig.language = .es
        rig.announcer.keyDown()
        rig.language = nil
        rig.hold()
        #expect(rig.texts.last == "Listening")
        #expect(rig.announcer.language == nil)
    }

    @Test func theToneSaysNoLanguage() {
        let rig = Rig()
        rig.language = .es
        rig.hold()
        #expect(rig.tones == 1)
        #expect(rig.texts.isEmpty)
    }

    // MARK: Strings

    @Test func insertedNamesTheAppWithoutLatency() {
        let rig = Rig()
        rig.announcer.stateChanged(from: Rig.finalizing, to: .inserted(.verified, appName: "Slack"))
        #expect(rig.posted == [.init("Inserted into Slack", priority: .medium)])
    }

    @Test func pausedCancelledAndNoInput() {
        let rig = Rig()
        rig.announcer.stateChanged(from: Rig.listening, to: Rig.paused)
        rig.announcer.cancelled()
        rig.announcer.noInput(microphone: "MacBook Pro Microphone")
        #expect(
            rig.texts == [
                "Dictation paused", "Dictation cancelled", "No microphone input from MacBook Pro Microphone",
            ])
        #expect(rig.posted.allSatisfy { $0.priority == .medium })
    }

    @Test func writingOnlyPastTheThreshold() async {
        let rig = Rig()
        rig.announcer.stateChanged(from: Rig.listening, to: Rig.finalizing)
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.clock.advance(by: .milliseconds(900))
        rig.announcer.stateChanged(from: Rig.finalizing, to: .inserted(.verified, appName: "Notes"))
        #expect(await eventually { rig.clock.sleepers == 0 })
        rig.clock.advance(by: .seconds(1))
        await Task.yield()
        #expect(rig.texts == ["Inserted into Notes"])

        rig.announcer.stateChanged(from: Rig.listening, to: Rig.finalizing)
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.clock.advance(by: .seconds(1))
        #expect(await eventually { rig.texts.last == "Writing" })
        #expect(rig.texts == ["Inserted into Notes", "Writing"])
    }

    // MARK: Interruption

    @Test func aKeyDownWithinThreeSecondsInterrupts() {
        let rig = Rig()
        rig.announcer.stateChanged(from: Rig.finalizing, to: .inserted(.verified, appName: "Notes"))
        rig.clock.advance(by: .seconds(1))
        rig.announcer.keyDown()
        #expect(rig.posted == [.init("Inserted into Notes", priority: .medium), DictationAnnouncer.interruption])
        #expect(DictationAnnouncer.interruption == .init(" ", priority: .high))
    }

    @Test func aKeyDownAfterThreeSecondsDoesNotInterrupt() {
        let rig = Rig()
        rig.announcer.stateChanged(from: Rig.finalizing, to: .inserted(.verified, appName: "Notes"))
        rig.clock.advance(by: .seconds(3))
        rig.announcer.keyDown()
        #expect(rig.texts == ["Inserted into Notes"])
    }

    @Test func aNoticeAnnouncementCountsForTheInterruption() {
        let rig = Rig()
        rig.announcer.post(.init("Couldn't type into Notes.", priority: .high))
        rig.clock.advance(by: .milliseconds(500))
        rig.announcer.keyDown()
        #expect(rig.posted.last == DictationAnnouncer.interruption)
    }

    // MARK: Deferral fallback

    @Test func theDeferralFallbackIsOffByDefault() {
        let rig = Rig()
        #expect(!rig.announcer.defersWhileDictationLikely)
        rig.announcer.stateChanged(from: Rig.finalizing, to: .inserted(.verified, appName: "Notes"))
        rig.announcer.post(.init("Parakeet is ready.", priority: .medium))
        #expect(rig.texts == ["Inserted into Notes", "Parakeet is ready."])
    }

    @Test func withTheFallbackOnMediumAnnouncementsWaitAfterReady() async {
        let rig = Rig()
        rig.announcer.defersWhileDictationLikely = true
        rig.announcer.stateChanged(from: Rig.finalizing, to: .inserted(.verified, appName: "Notes"))
        rig.announcer.post(.init("Parakeet is ready.", priority: .medium))
        rig.announcer.post(.init("Microphone disconnected.", priority: .high))
        #expect(rig.texts == ["Inserted into Notes", "Microphone disconnected."])
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.clock.advance(by: .seconds(3))
        #expect(await eventually { rig.texts.last == "Parakeet is ready." })
    }
}
