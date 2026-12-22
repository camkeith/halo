import HaloCore
import Testing

@testable import Halo

/// Always-on's log lines, toasts and spoken words (add-always-on D10, D11, task 5.10).
@MainActor @Suite struct AlwaysOnWordsTests {
    /// Every line the App can write. Each builder takes only codes, counts and states, so nothing heard fits in one.
    @Test func logLinesAreCodesAndCounts() {
        #expect(
            AlwaysOnLogLine.state(.paused([.meeting, .owner]), source: .menu)
                == "alwaysOn state=paused reasons=owner,meeting source=menu")
        #expect(AlwaysOnLogLine.state(.off, source: .automatic) == "alwaysOn state=off reasons= source=automatic")
        #expect(AlwaysOnLogLine.piece(seconds: 12) == "alwaysOn piece seconds=12")
        #expect(AlwaysOnLogLine.conversation(seconds: 90) == "alwaysOn conversation seconds=90")
        #expect(AlwaysOnLogLine.transcript(words: false) == "alwaysOn conversation words=0")
        #expect(
            AlwaysOnLogLine.retention(AlwaysOnRetentionResult(conversations: 2, audio: 3))
                == "alwaysOn retention conversations=2 audio=3")
        #expect(AlwaysOnLogLine.failed(.deleteAll) == "alwaysOn failed reason=deleteAll")
        #expect(AlwaysOnLogLine.drainTimedOut == "alwaysOn drain timedOut=1")
    }

    @Test func everyStateIsSpokenWithTheFeaturesName() {
        #expect(AlwaysOnToasts.spoken(.off) == "Always-on is off")
        #expect(AlwaysOnToasts.spoken(.recording) == "Always-on is on")
        #expect(AlwaysOnToasts.spoken(.paused([.owner])) == "Always-on is paused")
        #expect(AlwaysOnToasts.spoken(.paused([.meeting])) == "Always-on is paused during your meeting")
        #expect(AlwaysOnToasts.spoken(.paused([.microphoneUnavailable])) == "Always-on is paused: no microphone")
        for reason in PauseReason.allCases {
            #expect(AlwaysOnToasts.spoken(.paused([reason])).hasPrefix("Always-on is paused"), "\(reason)")
        }
    }

    @Test func theFourReasonsThatNeedAnAnswerSaySoWithoutRepeatingPaused() {
        let details = AlwaysOnToasts.speakingReasons.sorted().map(AlwaysOnToasts.detail)
        #expect(
            details == [
                "No microphone", "Speech recognition isn't ready", "Your Mac is almost out of space",
                "Halo can't open your library",
            ])
        for reason in AlwaysOnToasts.speakingReasons {
            let toast = AlwaysOnToasts.reason(reason)
            #expect(toast.title == "Always-on is paused")
            #expect(toast.primary == nil, "An automatic pause ends by itself")
        }
    }

    /// Until everything Always-on needs is in the build, nothing offers it (D16).
    @Test func alwaysOnIsOfferedOnlyWhenNothingIsMissing() {
        #expect(AlwaysOnOffer.isEnabled == (AlwaysOnState.isOffered() && AlwaysOnOffer.missing.isEmpty))
        #expect(!AlwaysOnOffer.isEnabled, "Offering Always-on is a reviewed change: update this test with it")
    }
}
