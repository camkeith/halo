import HaloCore
import Testing

@testable import HaloUI

/// Settings › Meetings' Tell speakers apart switch and its model line (add-meeting-speakers task 1.12).
@Suite struct MeetingSpeakerSettingsTests {
    private func state(ready: Bool) -> MeetingsSettingsViewState {
        let row = MeetingModelRow(
            id: ModelRegistry.speakerSeparation.id, name: "Speaker separation", role: "Tells speakers apart",
            size: "22 MB", waitsFor: "Speaker names wait for it.",
            phase: ready ? .ready(hallmark: "abc") : .missing)
        return MeetingsSettingsViewState(
            askWhenCallStarts: true, autoStopSilence: true, consentReminder: true,
            meetingAudio: .init(words: "", status: .info, action: nil),
            calendar: .init(words: "", status: .info, action: nil), models: [row])
    }

    @Test func theSwitchSaysItNeedsTheModelUntilItIsHere() {
        #expect(state(ready: false).separateSpeakers)
        #expect(state(ready: false).speakersFootnote == "Needs the speaker model (22 MB).")
        #expect(state(ready: false).speakersFootnoteLine == "Needs the speaker model (22 MB). Download")
        #expect(state(ready: true).speakersFootnote == nil)
        #expect(MeetingsSettingsViewState.speakersTitle == "Tell speakers apart")
        #expect(
            MeetingsSettingsViewState.speakersFooter
                == "In new meetings, Halo compares the voices on this Mac and keeps nothing it compared.")
    }

    @Test func theFirstUsePageMentionsTheSpeakerModel() {
        #expect(
            MeetingAudioStepState.consent.hasSuffix(
                "If you download the speaker model, Halo also tells people apart by their voices. Tell them that too."))
    }
}
