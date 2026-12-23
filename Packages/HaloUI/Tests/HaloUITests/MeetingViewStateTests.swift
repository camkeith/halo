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

    // MARK: Marks (add-notch-meetings D14)

    private func shape(_ state: MeetingViewState) -> [String] {
        state.items.map { item in
            switch item {
            case .row(let row): row.id
            case .gap(let gap): gap.text
            case .mark(let mark): mark.text
            }
        }
    }

    /// `m1` 2 to 6 s, `o1` 8 to 12 s, `o2` 12 to 20 s, with one mark at `milliseconds`.
    private func marked(_ milliseconds: Int..., gaps: [MeetingGapInput] = []) -> MeetingViewState {
        func line(_ id: String, _ speaker: MeetingSpeaker, _ start: Int, _ end: Int) -> MeetingSegmentInput {
            MeetingSegmentInput(
                id: id, speaker: speaker, startMilliseconds: start, endMilliseconds: end, text: id, isFinal: true)
        }
        return .make(
            input(
                segments: [
                    line("m1", .me, 2_000, 6_000), line("o1", .others, 8_000, 12_000),
                    line("o2", .others, 12_000, 20_000),
                ], gaps: gaps
            ) { input in
                input.marks = milliseconds.map { MeetingMarkInput(id: "mark-\($0)", milliseconds: $0) }
            })
    }

    /// A mark stands before the words being said at the press: inside a segment before that segment, between two
    /// before the next, before the first at the top, and after the last at the end.
    @Test func aMarkStandsBeforeTheWordsBeingSaidThen() {
        #expect(shape(marked(3_000)) == ["Marked 0:03", "m1", "o1", "o2"])
        #expect(shape(marked(0)) == ["Marked 0:00", "m1", "o1", "o2"])
        #expect(shape(marked(7_000)) == ["m1", "Marked 0:07", "o1", "o2"])
        // The end of a segment is not in it.
        #expect(shape(marked(12_000)) == ["m1", "o1", "Marked 0:12", "o2"])
        #expect(shape(marked(11_999)) == ["m1", "Marked 0:11", "o1", "o2"])
        #expect(shape(marked(20_000)) == ["m1", "o1", "o2", "Marked 0:20"])
        #expect(shape(marked(3_723_000)).last == "Marked 1:02:03")
        // Several keep their order wherever they fall, whatever order they were read in.
        #expect(
            shape(marked(30_000, 9_000, 5_000, 8_000))
                == ["Marked 0:05", "m1", "Marked 0:08", "Marked 0:09", "o1", "o2", "Marked 0:30"])
        #expect(Set(marked(9_000, 8_000).items.map(\.id)).count == 5)
    }

    /// A mark ends a turn, as a gap does, so the row after it names its speaker.
    @Test func theRowAfterAMarkNamesItsSpeaker() {
        #expect(rows(marked()).map(\.showsSpeaker) == [true, true, false])
        #expect(rows(marked(13_000)).map(\.showsSpeaker) == [true, true, true])
    }

    @Test func aMarkKeepsItsPlaceAmongGaps() {
        let gap = MeetingGapInput(speaker: nil, startMilliseconds: 6_500, endMilliseconds: 7_800, reason: .paused)
        #expect(shape(marked(6_200, gaps: [gap])) == ["m1", "Marked 0:06", "Paused", "o1", "o2"])
        #expect(shape(marked(7_900, gaps: [gap])) == ["m1", "Paused", "Marked 0:07", "o1", "o2"])
    }

    /// While the meeting records, the words being said are not there yet, so the mark is last and the next line lands
    /// after it. The final transcript cuts the words anew and the mark is before the same words.
    @Test func aMarkStaysPutWhenTheFinalTranscriptReplacesTheLiveOne() {
        var segments = [segment("live1", .others, 2, "We decided", final: false)]
        func state(_ phase: MeetingPhase) -> MeetingViewState {
            .make(
                input(phase: phase, segments: segments) {
                    $0.marks = [MeetingMarkInput(id: "k", milliseconds: 5_000)]
                })
        }
        #expect(shape(state(.recording)) == ["live1", "Marked 0:05"])
        segments.append(segment("live2", .others, 4, "to ship on Friday", final: false))
        #expect(shape(state(.recording)) == ["live1", "Marked 0:05", "live2"])
        segments += [
            MeetingSegmentInput(
                id: "final1", speaker: .others, startMilliseconds: 2_000, endMilliseconds: 4_100, text: "We decided",
                isFinal: true),
            MeetingSegmentInput(
                id: "final2", speaker: .others, startMilliseconds: 4_100, endMilliseconds: 6_000,
                text: "to ship on Friday", isFinal: true),
        ]
        #expect(shape(state(.done)) == ["final1", "Marked 0:05", "final2"])
    }

    /// Marks are not words: with nothing said the page still says so, and VoiceOver's latest caption is a line.
    @Test func aMarkIsNoCaption() {
        let empty = MeetingViewState.make(
            input(phase: .recording) { $0.marks = [MeetingMarkInput(id: "k", milliseconds: 1_000)] })
        #expect(empty.emptyLine == MeetingViewState.nothingSaid)
        #expect(empty.latestCaption == nil)
        #expect(marked(20_000).latestCaption?.contains("o2") == true)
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
