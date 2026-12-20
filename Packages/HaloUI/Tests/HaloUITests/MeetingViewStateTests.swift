import Foundation
import Testing

@testable import HaloUI

@Suite struct MeetingViewStateTests {
    private static let zone = TimeZone(secondsFromGMT: 0)!
    private static let start = Date(timeIntervalSince1970: 1_796_652_120)  // 2026-12-07 14:02 UTC
    private static let english = MeetingLanguageOption(id: "en", name: "English")

    private func input(
        phase: MeetingPhase = .done, segments: [MeetingSegmentInput] = [], gaps: [MeetingGapInput] = [],
        change: (inout MeetingViewInput) -> Void = { _ in }
    ) -> MeetingViewInput {
        var input = MeetingViewInput(
            id: "m1", title: "Weekly sync", startedAt: Self.start, durationMilliseconds: 2_530_000,
            language: Self.english, languages: [Self.english], phase: phase, segments: segments, gaps: gaps,
            timeZone: Self.zone, locale: Locale(identifier: "en_US"))
        change(&input)
        return input
    }

    private func segment(
        _ id: String, _ speaker: MeetingSpeaker, _ seconds: Int, _ text: String, final: Bool = true
    ) -> MeetingSegmentInput {
        MeetingSegmentInput(
            id: id, speaker: speaker, startMilliseconds: seconds * 1_000, endMilliseconds: seconds * 1_000 + 1_500,
            text: text, isFinal: final)
    }

    private func rows(_ state: MeetingViewState) -> [MeetingRow] {
        state.items.compactMap { if case .row(let row) = $0 { row } else { nil } }
    }

    private func gaps(_ state: MeetingViewState) -> [MeetingGapRow] {
        state.items.compactMap { if case .gap(let gap) = $0 { gap } else { nil } }
    }

    @Test func rowsInterleaveTheTracksByTime() {
        let state = MeetingViewState.make(
            input(segments: [
                segment("o1", .others, 5, "Hi there"), segment("m1", .me, 2, "Morning"),
                segment("m2", .me, 9, "Let's start"), segment("o2", .others, 9, "Sure"),
            ]))
        #expect(rows(state).map(\.id) == ["m1", "o1", "m2", "o2"])
        #expect(rows(state).map(\.time) == ["0:02", "0:05", "0:09", "0:09"])
    }

    /// Playback follows the rows the page shows and no live line a final one replaced.
    @Test func theShownSegmentsAreTheRows() {
        let input = input(segments: [
            segment("live", .me, 1, "One", final: false), segment("m1", .me, 2, "One"),
            segment("o1", .others, 3, "Two", final: false),
        ])
        #expect(input.shownSegments.map(\.id) == ["m1", "o1"])
        #expect(rows(MeetingViewState.make(input)).map(\.id) == ["m1", "o1"])
    }

    @Test func speakerLabelOnlyOnAChange() {
        let state = MeetingViewState.make(
            input(segments: [
                segment("m1", .me, 1, "One"), segment("m2", .me, 3, "Two"), segment("o1", .others, 5, "Three"),
                segment("o2", .others, 7, "Four"), segment("m3", .me, 9, "Five"),
            ]))
        #expect(rows(state).map(\.showsSpeaker) == [true, false, true, false, true])
        #expect(rows(state).map(\.speakerName) == ["Me", "Me", "Others", "Others", "Me"])
    }

    @Test func meTextIsInkOthersTextIsInk2AndBothLabelsInk2() {
        let state = MeetingViewState.make(
            input(segments: [segment("m1", .me, 1, "Mine"), segment("o1", .others, 2, "Theirs")]))
        let all = rows(state)
        #expect(all[0].textToken == HaloTokens.Color.ink)
        #expect(all[1].textToken == HaloTokens.Color.ink2)
        #expect(all.allSatisfy { $0.labelToken == HaloTokens.Color.ink2 })
    }

    @Test func othersLabelRenameAndHint() {
        let state = MeetingViewState.make(
            input(segments: [segment("o1", .others, 2, "Theirs")]) { $0.othersLabel = "Dana" })
        #expect(rows(state)[0].speakerName == "Dana")
        #expect(state.othersLabel == "Dana")
        #expect(
            rows(state)[0].speakerHint
                == "Everyone you heard through your Mac.")
        #expect(MeetingViewState.make(input()).othersLabel == "Others")
        #expect(MeetingViewState.renameHint == "Best for one-to-one calls")
    }

    @Test func inPersonReadsInTheRoom() {
        let state = MeetingViewState.make(
            input(segments: [segment("m1", .me, 1, "Hello room")]) {
                $0.inPerson = true
                $0.othersCaptured = false
            })
        #expect(rows(state)[0].speakerName == "In the room")
        #expect(rows(state)[0].speakerHint == nil)
        // In person never shows the my-side-only note, and Rename Call Audio is off.
        #expect(state.notes.isEmpty)
        #expect(!state.renameEnabled)
    }

    @Test func gapRowsReadTheirReasonsAndEndATurn() {
        let state = MeetingViewState.make(
            input(
                segments: [segment("m1", .me, 1, "Before"), segment("m2", .me, 30, "After")],
                gaps: [
                    MeetingGapInput(speaker: nil, startMilliseconds: 10_000, endMilliseconds: 20_000, reason: .paused),
                    MeetingGapInput(
                        speaker: .me, startMilliseconds: 40_000, endMilliseconds: 44_000, reason: .dictation),
                    MeetingGapInput(
                        speaker: .others, startMilliseconds: 50_000, endMilliseconds: 52_000,
                        reason: .callAudioLost),
                    // A device switch under a second is not drawn.
                    MeetingGapInput(
                        speaker: .others, startMilliseconds: 60_000, endMilliseconds: 60_400,
                        reason: .callAudioLost),
                ]))
        #expect(gaps(state).map(\.text) == ["Paused", "You dictated here", "Halo couldn't hear the call here"])
        #expect(rows(state).map(\.showsSpeaker) == [true, true])
    }

    /// Trash first (add-meeting-capture D6): the confirmation says the meeting keeps its audio in Trash and that
    /// Restore puts it back, the Settings footer says the audio windows still apply in Trash, and no note says the
    /// audio was erased by the delete.
    @Test func deleteConfirmationSaysTheAudioStaysInTrash() {
        #expect(MeetingViewState.deleteQuestion == "Delete this meeting?")
        #expect(
            MeetingViewState.deleteMessage
                == "It stays in Trash for 30 days with its audio and transcript, and Restore puts it back.")
        #expect(
            PrivacySettingsViewState.meetingsFooter
                == "Encrypted on this Mac. Transcripts stay. These windows apply to deleted meetings in Trash too.")
        let restored = MeetingViewState.make(input())
        #expect(!restored.notes.contains { $0.text.localizedCaseInsensitiveContains("erased") })
    }

    @Test func noteStrings() {
        let mySide = MeetingViewState.make(input { $0.othersCaptured = false })
        #expect(mySide.notes.map(\.text) == ["Only your side was recorded. Turn on Meeting audio."])
        #expect(mySide.notes.first?.action == .turnOnMeetingAudio)
        #expect(mySide.notes.first?.action?.title == "Turn On")

        let echo = MeetingViewState.make(input { $0.echo = .notDownloaded })
        #expect(echo.notes.map(\.text) == ["Echo wasn't removed: the echo remover isn't downloaded."])
        #expect(echo.notes.first?.action == .downloadEchoRemover)
        #expect(echo.notes.first?.caption == "20 MB \u{00B7} Downloads from huggingface.co")
        let downloaded = MeetingViewState.make(input { $0.echo = .downloaded })
        #expect(downloaded.notes.first?.action == .redoFinalTranscript)

        let japanese = MeetingLanguageOption(id: "ja", name: "Japanese")
        let live = MeetingViewState.make(
            input(phase: .recording) {
                $0.language = japanese
                $0.languageSupport = .afterMeeting
            })
        #expect(
            live.notes.map(\.text) == [
                "Live captions aren't available in Japanese. Halo writes the transcript when the meeting ends."
            ])
        let writing = MeetingViewState.make(
            input(phase: .writing) {
                $0.language = japanese
                $0.languageSupport = .afterMeeting
            })
        #expect(
            writing.notes.map(\.text) == [
                "Live captions aren't available in Japanese. Halo is writing the transcript now."
            ])
        let none = MeetingViewState.make(
            input {
                $0.language = MeetingLanguageOption(id: "el", name: "Greek")
                $0.languageSupport = .none
            })
        #expect(
            none.notes.map(\.text) == [
                "Halo can't transcribe Greek on this Mac. The audio is kept, so you can pick another language."
            ])

        let failed = MeetingViewState.make(input(phase: .failed(stoppedMilliseconds: 1_122_000)))
        #expect(failed.notes.map(\.text) == ["Transcription stopped at 18:42. Audio is safe."])
        #expect(failed.notes.first?.action == .retry)
        // #193: retention erases a failed meeting's audio after its grace, and the note names the day.
        let expiring = MeetingViewState.make(
            input(phase: .failed(stoppedMilliseconds: 1_122_000)) {
                $0.audioDeletedOn = Self.start.addingTimeInterval(7 * 86_400)
            })
        #expect(
            expiring.notes.map(\.text) == [
                "Transcription stopped at 18:42. Halo keeps the audio until December 14, 2026, so you can try again."
            ])
        #expect(expiring.notes.first?.action == .retry)
    }

    @Test func emptyRecordingSaysNothingSaidYet() {
        let recording = MeetingViewState.make(input(phase: .recording) { $0.durationMilliseconds = 3_000 })
        #expect(recording.emptyLine == "Nothing said yet.")
        #expect(recording.isLive)
        let withRow = MeetingViewState.make(
            input(phase: .recording, segments: [segment("m1", .me, 1, "Hi", final: false)]))
        #expect(withRow.emptyLine == nil)
        #expect(MeetingViewState.make(input()).emptyLine == nil)
    }

    @Test func theNowRuleIsGoldOnlyWhileListening() {
        #expect(MeetingViewState.make(input(phase: .recording)).nowToken == HaloTokens.Color.goldInk)
        let paused = MeetingViewState.make(input(phase: .paused))
        #expect(paused.isLive)
        #expect(paused.nowToken == HaloTokens.Color.ink3)
    }

    @Test func hallmarkAfterTheFinalPass() {
        let state = MeetingViewState.make(
            input {
                $0.finalEngine = "Parakeet Ultra"
                $0.finalMilliseconds = 1_400
                $0.endedAt = Self.start
            })
        #expect(state.hallmark == "on this Mac \u{00B7} Parakeet Ultra \u{00B7} 1.4 s \u{00B7} 2:02 PM")
        let writing = MeetingViewState.make(input(phase: .writing))
        #expect(writing.hallmark == nil)
        #expect(writing.progress == "Writing the final transcript")
    }

    @Test func jumpToLiveOnlyWhenLiveAndNotAtTheEnd() {
        let live = MeetingViewState.make(input(phase: .recording))
        #expect(live.showsJumpToLive(atEnd: false))
        #expect(!live.showsJumpToLive(atEnd: true))
        #expect(!MeetingViewState.make(input()).showsJumpToLive(atEnd: false))
    }

    @Test func redoDisabledWhenTheAudioIsGone() {
        #expect(MeetingViewState.make(input()).redoEnabled)
        #expect(!MeetingViewState.make(input { $0.audioKept = false }).redoEnabled)
        #expect(!MeetingViewState.make(input(phase: .recording)).redoEnabled)
        #expect(!MeetingViewState.make(input(phase: .recording)).deleteEnabled)
        #expect(MeetingViewState.make(input()).redoTitle == "Redo Final Transcript")
        let german = MeetingViewState.make(input { $0.redoLanguage = "German" })
        #expect(german.redoTitle == "Redo Final Transcript in German")
    }

    @Test func rowAccessibilityLabelAndLatestCaption() {
        let state = MeetingViewState.make(
            input(segments: [segment("m1", .me, 700, "Agreed"), segment("o1", .others, 724, "Ship it Friday")]))
        #expect(rows(state)[1].accessibilityLabel == "Others, 12:04, Ship it Friday")
        #expect(state.latestCaption == "Others, 12:04, Ship it Friday")
    }

    @Test func finalSegmentsReplaceLiveOnesPerTrack() {
        let state = MeetingViewState.make(
            input(segments: [
                segment("live-me", .me, 1, "live me", final: false), segment("final-me", .me, 1, "final me"),
                segment("live-others", .others, 2, "live others", final: false),
            ]))
        #expect(rows(state).map(\.id) == ["final-me", "live-others"])
    }

    @Test func headerTitleMetaAndControls() {
        let state = MeetingViewState.make(input(phase: .recording) { $0.title = nil })
        #expect(state.title == "Meeting")
        #expect(state.meta == "12/07/2026 2:02 PM \u{00B7} 0:42:10")
        // The Mac's hour cycle and date order decide, never a fixed 24-hour pattern.
        let british = MeetingViewState.make(input(phase: .recording) { $0.locale = Locale(identifier: "en_GB") })
        #expect(british.meta.hasPrefix("07/12/2026 14:02 "))
        #expect(state.controls == .recording)
        #expect(MeetingViewState.make(input(phase: .paused)).controls == .paused)
        #expect(MeetingViewState.make(input { $0.canResume = true }).controls == .resumable)
        #expect(MeetingViewState.make(input()).controls == .none)
        #expect(MeetingViewState.time(3_723_000) == "1:02:03")
    }
}
