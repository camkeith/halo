import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// Speaker labels and turns in the meeting page (add-meeting-speakers task 1.10).
@Suite struct MeetingSpeakerRowsTests {
    private static let english = MeetingLanguageOption(id: "en", name: "English")
    typealias Speaker = MeetingSpeakerNames.Speaker

    private func state(
        _ segments: [MeetingSegmentInput], speakers: [Speaker], inPerson: Bool = false, othersLabel: String? = nil
    ) -> MeetingViewState {
        MeetingViewState.make(
            MeetingViewInput(
                id: "m1", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_652_120),
                durationMilliseconds: 60_000, language: Self.english, phase: .done, inPerson: inPerson,
                othersLabel: othersLabel, speakers: speakers, segments: segments, timeZone: .gmt,
                locale: Locale(identifier: "en_US")))
    }

    private func line(
        _ id: String, _ track: MeetingSpeaker, _ second: Int, _ speaker: String?
    ) -> MeetingSegmentInput {
        MeetingSegmentInput(
            id: id, speaker: track, startMilliseconds: second * 1_000, endMilliseconds: second * 1_000 + 900,
            text: "words \(id)", isFinal: true, speakerID: speaker)
    }

    private func rows(_ state: MeetingViewState) -> [MeetingRow] {
        state.items.compactMap { if case .row(let row) = $0 { row } else { nil } }
    }

    @Test func aTurnBreaksWhereTheSpeakerChanges() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2, name: "Jon"),
        ]
        let result = rows(
            state(
                [
                    line("1", .others, 0, "a"), line("2", .others, 1, "a"), line("3", .others, 2, "b"),
                    line("4", .me, 3, nil), line("5", .others, 4, "b"),
                ], speakers: speakers))
        #expect(result.map(\.speakerName) == ["Speaker 1", "Speaker 1", "Jon", "Me", "Jon"])
        #expect(result.map(\.showsSpeaker) == [true, false, true, true, true])
        #expect(result.map(\.speakerID) == ["a", "a", "b", nil, "b"])
        #expect(result.allSatisfy { $0.labelToken == HaloTokens.Color.ink2 })
        #expect(result[2].accessibilityLabel.hasPrefix("Jon, "))
        // Named speakers stand for themselves, not for everyone heard through the Mac.
        #expect(result[0].speakerHint == nil)
    }

    /// One unnamed speaker keeps the track's label with its hint. A renamed call label is not shown once the call has
    /// speakers: Rename Call Audio… is hidden then, and the label could stand for just one of them (audit).
    @Test func oneSpeakerReadsOthersWithItsHintAndNotAStaleCallLabel() {
        let result = rows(
            state(
                [line("1", .others, 0, "a"), line("2", .others, 1, "a"), line("3", .others, 2, nil)],
                speakers: [Speaker(id: "a", track: .others, ordinal: 1)], othersLabel: "Jon"))
        #expect(result.map(\.speakerName) == ["Others", "Others", "Others"])
        #expect(result.map(\.showsSpeaker) == [true, false, false])
        #expect(result[0].speakerHint == MeetingViewState.othersHint)
        let unseparated = rows(state([line("1", .others, 0, nil)], speakers: [], othersLabel: "Jon"))
        #expect(unseparated.map(\.speakerName) == ["Jon"])
    }

    @Test func inPersonTheRoomIsSplitAndMeIsNamedOnlyWhenNotInPerson() {
        let speakers = [Speaker(id: "a", track: .me, ordinal: 1), Speaker(id: "b", track: .me, ordinal: 2)]
        let lines = [line("1", .me, 0, "a"), line("2", .me, 1, "b"), line("3", .me, 2, nil)]
        #expect(
            rows(state(lines, speakers: speakers, inPerson: true)).map(\.speakerName) == [
                "Speaker 1", "Speaker 2", "In the room",
            ])
        // Marked not in person after it was separated: Me again, one turn.
        let call = rows(state(lines, speakers: speakers))
        #expect(call.map(\.speakerName) == ["Me", "Me", "Me"])
        #expect(call.map(\.showsSpeaker) == [true, false, false])
    }

    @Test func unplacedLinesKeepTheTrackLabelAndBreakTheTurn() {
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2)]
        let result = rows(
            state(
                [line("1", .others, 0, "a"), line("2", .others, 1, nil), line("3", .others, 2, nil)],
                speakers: speakers))
        #expect(result.map(\.speakerName) == ["Speaker 1", "Others", "Others"])
        #expect(result.map(\.showsSpeaker) == [true, true, false])
    }

    @Test func renameCallAudioHidesOnceTheCallIsSeparated() {
        let plain = state([line("1", .others, 0, nil)], speakers: [])
        #expect(plain.renameShown)
        let room = state(
            [line("1", .me, 0, "a")], speakers: [Speaker(id: "a", track: .me, ordinal: 1)], inPerson: true)
        #expect(room.renameShown && !room.renameEnabled)
        let call = state([line("1", .others, 0, "a")], speakers: [Speaker(id: "a", track: .others, ordinal: 1)])
        #expect(!call.renameShown)
    }
}
