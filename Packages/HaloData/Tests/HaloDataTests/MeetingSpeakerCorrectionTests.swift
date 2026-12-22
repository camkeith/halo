import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The owner's corrections (add-meeting-speakers slice 2, task 2.1): a link to People, the Me mark, joining two
/// speakers and moving lines, each one change set with Undo, plus the reads that follow a join or a People merge.
@Suite struct MeetingSpeakerCorrectionTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func store(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
        await store.close()
    }

    /// A finished meeting whose call track has one speaker per line.
    private func separated(
        _ store: LocalStore, lines: [(Int, Int, String, Int?)], track: MeetingTrack = .others, inPerson: Bool = false
    ) async throws -> (id: String, speakers: [String]) {
        let id = try await finishedMeeting(store, at: start, seconds: 8, state: .processing)
        if inPerson { try await store.setInPerson(id: id, true, at: start) }
        try await store.replaceSegments(
            meetingID: id, track: track,
            with: lines.map { MeetingSegmentDraft(startMs: $0.0, endMs: $0.1, text: $0.2, speaker: $0.3) },
            engine: "ultra", ms: 1)
        try await store.setMeetingState(id: id, .done)
        return (id, try await store.meetingSpeakers(id: id).map(\.id))
    }

    private func names(_ store: LocalStore, _ id: String) async throws -> [String?] {
        try await store.meetingSpeakers(id: id).map { MeetingSpeakerNames.name(of: Self.speaker($0)) }
    }

    private static func speaker(_ record: MeetingSpeakerRecord) -> MeetingSpeakerNames.Speaker {
        MeetingSpeakerNames.Speaker(
            id: record.id, track: record.track, ordinal: record.ordinal, name: record.name,
            personName: record.personName, isOwner: record.isOwner, mergedInto: record.mergedInto)
    }

    // MARK: Link to People

    @Test func linkingASpeakerToAPersonClearsItsNameAndOneUndoPutsBothBack() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start)
            try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [meeting.speakers[0]: "Jonny"], at: start)
            let set = try #require(
                try await store.linkMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[0], person: person.identity.id, at: start))
            var rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows[0].name == nil && rows[0].personName == "Jon" && rows[0].namedBy == .owner)
            #expect(rows[0].personID == person.identity.id)
            #expect(try await names(store, meeting.id) == ["Jon", nil])

            let undone = try await store.undoChangeSet(set)
            #expect(undone.state == .undone && undone.keptFields.isEmpty)
            rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows[0].name == "Jonny" && rows[0].personName == nil && rows[0].namedBy == .owner)

            // Redo links it again, and clearing the link leaves the speaker with no name at all.
            let redo = try #require(undone.recordedChangeSetID)
            #expect(try await store.undoChangeSet(redo).state == .undone)
            #expect(try await names(store, meeting.id) == ["Jon", nil])
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: nil, at: start)
            rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows[0].personID == nil && rows[0].name == nil && rows[0].namedBy == nil)
        }
    }

    @Test func linkingIsRefusedForAnotherMeetingAnUnknownPersonOrACompany() async throws {
        try await store { store in
            let one = try await separated(store, lines: [(0, 1_000, "a", 0)])
            let two = try await separated(store, lines: [(0, 1_000, "b", 0)])
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start)
            let company = try await store.createGraphIdentity(kind: .company, displayName: "Northwind", at: start)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.linkMeetingSpeaker(
                    meetingID: one.id, speakerID: two.speakers[0], person: person.identity.id, at: start)
            }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.linkMeetingSpeaker(
                    meetingID: one.id, speakerID: one.speakers[0], person: "entity:missing", at: start)
            }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.linkMeetingSpeaker(
                    meetingID: one.id, speakerID: one.speakers[0], person: company.identity.id, at: start)
            }
        }
    }

    @Test func aPersonMergedInPeopleShowsTheKeptName() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0)])
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start)
            let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: start)
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: jon.identity.id, at: start)
            _ = try await store.mergeGraphIdentity(jon.identity, into: cameron.identity, at: start)
            let row = try #require(try await store.meetingSpeakers(id: meeting.id).first)
            #expect(row.personName == "Cameron" && row.personID == cameron.identity.id)
        }
    }

    /// A merge that was taken back is not followed, also when the person it had folded in is in Trash.
    @Test func aMergeTakenBackInPeopleIsNotFollowed() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0)])
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start).identity
            let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: start).identity
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: jon.id, at: start)
            let merge = try await store.mergeGraphIdentity(jon, into: cameron, at: start)
            #expect(try await names(store, meeting.id) == ["Cameron"])
            let undone = try await store.undoChangeSet(id: merge, at: start.addingTimeInterval(1))
            #expect(undone.state == .undone)
            #expect(try await names(store, meeting.id) == ["Jon"])
            let again = try #require(try await store.ownerGraphIdentity(id: jon.id))
            _ = try await store.trashGraphIdentity(
                id: again.id, expectedRevision: again.revision, at: start.addingTimeInterval(2))
            #expect(try await names(store, meeting.id) == [nil])
        }
    }

    @Test func aTrashedPersonLeavesSpeakerNumberAndComesBackWithRestore() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start)
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: person.identity.id, at: start)
            let trashed = try await store.trashGraphIdentity(
                id: person.identity.id, expectedRevision: person.identity.revision, at: start)
            var row = try #require(try await store.meetingSpeakers(id: meeting.id).first)
            #expect(row.personName == nil && row.personID == nil)
            #expect(MeetingSpeakerNames.numbered(row.ordinal) == "Speaker 1")
            #expect(try await names(store, meeting.id) == [nil, nil])

            _ = try await store.restoreGraphIdentity(
                id: trashed.identity.id, expectedRevision: trashed.identity.revision, at: start)
            row = try #require(try await store.meetingSpeakers(id: meeting.id).first)
            #expect(row.personName == "Jon" && row.personID == person.identity.id)
        }
    }

    /// A person in Trash leaves "Speaker N", and the sheet's field is free again: a name typed there replaces the link.
    @Test func aNameReplacesTheLinkToAPersonInTrash() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start)
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: person.identity.id, at: start)
            await #expect(throws: StoreError.invalidJournal, "a linked person is named in People") {
                try await store.nameMeetingSpeakers(
                    meetingID: meeting.id, names: [meeting.speakers[0]: "Cameron"], at: start)
            }
            let trashed = try await store.trashGraphIdentity(
                id: person.identity.id, expectedRevision: person.identity.revision, at: start)
            let set = try #require(
                try await store.nameMeetingSpeakers(
                    meetingID: meeting.id, names: [meeting.speakers[0]: "Cameron"], at: start))
            _ = try await store.restoreGraphIdentity(
                id: trashed.identity.id, expectedRevision: trashed.identity.revision, at: start)
            #expect(try await names(store, meeting.id) == ["Cameron", nil])
            #expect(try await store.undoChangeSet(set).keptFields.isEmpty)
            #expect(try await names(store, meeting.id) == ["Jon", nil])
        }
    }

    /// A person can be called "Me" in People. In a transcript that is the owner's label, so it never shows as one.
    @Test func aPersonNamedLikeALabelNeverReadsAsOne() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let others = try await store.createGraphIdentity(kind: .person, displayName: "Others", at: start).identity
            await #expect(throws: StoreError.invalidJournal) {
                try await store.linkMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[0], person: others.id, at: start)
            }
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start).identity
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: jon.id, at: start)
            _ = try await store.renameGraphIdentity(
                id: jon.id, expectedRevision: jon.revision, to: "Me", at: start)
            #expect(try await names(store, meeting.id) == [nil, nil])
        }
    }

    // MARK: Me

    @Test func markingASpeakerAsMeTakesTheNameOffAndOnlyOneCanBeMe() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)], track: .me, inPerson: true)
            try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [meeting.speakers[0]: "Jon"], at: start)
            let set = try #require(
                try await store.setMeetingSpeakerIsMe(
                    meetingID: meeting.id, speakerID: meeting.speakers[0], true, at: start))
            #expect(try await names(store, meeting.id) == ["Me", nil])
            // The mark moves to the speaker chosen last, and one Undo moves it back.
            let moved = try #require(
                try await store.setMeetingSpeakerIsMe(
                    meetingID: meeting.id, speakerID: meeting.speakers[1], true, at: start))
            #expect(try await names(store, meeting.id) == [nil, "Me"])
            #expect(try await store.undoChangeSet(moved).state == .undone)
            #expect(try await names(store, meeting.id) == ["Me", nil])
            // The person menu lists People on that row too: the link takes the mark off, and one Undo puts it back.
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: start).identity
            let link = try #require(
                try await store.linkMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[0], person: person.id, at: start))
            #expect(try await names(store, meeting.id) == ["Cameron", nil])
            #expect(try await store.meetingSpeakers(id: meeting.id).allSatisfy { !$0.isOwner })
            let unlinked = try await store.undoChangeSet(link)
            #expect(unlinked.state == .undone && unlinked.keptFields.isEmpty)
            #expect(try await names(store, meeting.id) == ["Me", nil])
            #expect(try await store.undoChangeSet(set).state == .undone)
            #expect(try await names(store, meeting.id) == ["Jon", nil])
            #expect(try await store.meetingSpeakers(id: meeting.id).first?.namedBy == .owner)
        }
    }

    /// The owner's own voice is the microphone's: in a call nobody else is Me, and in a room only that track's people.
    @Test func meIsRefusedOutsideTheRoom() async throws {
        try await store { store in
            for (track, inPerson) in [(MeetingTrack.others, false), (.others, true), (.me, false)] {
                let meeting = try await separated(
                    store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)], track: track, inPerson: inPerson)
                await #expect(throws: StoreError.invalidJournal, "\(track) \(inPerson)") {
                    try await store.setMeetingSpeakerIsMe(
                        meetingID: meeting.id, speakerID: meeting.speakers[0], true, at: start)
                }
                #expect(try await names(store, meeting.id) == [nil, nil])
            }
            // A mark made before the meeting became a call can still be taken off.
            let room = try await separated(store, lines: [(0, 1_000, "a", 0)], track: .me, inPerson: true)
            try await store.setMeetingSpeakerIsMe(meetingID: room.id, speakerID: room.speakers[0], true, at: start)
            try await store.setInPerson(id: room.id, false, at: start)
            let off = try await store.setMeetingSpeakerIsMe(
                meetingID: room.id, speakerID: room.speakers[0], false, at: start)
            #expect(off != nil)
            #expect(try await names(store, room.id) == [nil])
        }
    }

    // MARK: Same person as

    @Test func joiningTwoSpeakersMovesTheLabelAndOneUndoSeparatesThem() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2)])
            try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [meeting.speakers[0]: "Jon"], at: start)
            let set = try #require(
                try await store.mergeMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[1], into: meeting.speakers[0], at: start))
            var rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows.map(\.mergedInto) == [nil, meeting.speakers[0], nil])
            let speakers = rows.map(Self.speaker)
            #expect(MeetingSpeakerNames.listed(speakers, track: .others).map(\.id) == [rows[0].id, rows[2].id])
            #expect(MeetingSpeakerNames.resolve(meeting.speakers[1], in: speakers)?.id == meeting.speakers[0])

            // A join into a joined speaker takes its target, so no loop can form, and the loop itself is refused.
            try await store.mergeMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[2], into: meeting.speakers[1], at: start)
            rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows[2].mergedInto == meeting.speakers[0])
            await #expect(throws: StoreError.invalidJournal) {
                try await store.mergeMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[0], into: meeting.speakers[2], at: start)
            }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.mergeMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[0], into: meeting.speakers[0], at: start)
            }

            #expect(try await store.undoChangeSet(set).state == .undone)
            #expect(try await store.meetingSpeakers(id: meeting.id)[1].mergedInto == nil)
        }
    }

    @Test func aJoinIsRefusedAcrossTracksAndMeetings() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 8, state: .processing)
            try await store.setInPerson(id: id, true, at: start)
            for track in [MeetingTrack.me, .others] {
                try await store.replaceSegments(
                    meetingID: id, track: track,
                    with: [MeetingSegmentDraft(startMs: 0, endMs: 1_000, text: track.rawValue, speaker: 0)],
                    engine: "ultra", ms: 1)
            }
            try await store.setMeetingState(id: id, .done)
            let rows = try await store.meetingSpeakers(id: id)
            #expect(rows.count == 2)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.mergeMeetingSpeaker(
                    meetingID: id, speakerID: rows[0].id, into: rows[1].id, at: start)
            }
            let other = try await separated(store, lines: [(0, 1_000, "a", 0)])
            await #expect(throws: StoreError.invalidJournal) {
                try await store.mergeMeetingSpeaker(
                    meetingID: id, speakerID: rows[1].id, into: other.speakers[0], at: start)
            }
        }
    }

    // MARK: Move lines

    @Test func movingALineToAnotherSpeakerMarksItAndOneUndoPutsItBack() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 1)])
            let lines = try await store.meetingSegments(id: meeting.id)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[1].id, lines[2].id],
                    to: .speaker(meeting.speakers[0]), at: start))
            #expect(moved.speakerID == meeting.speakers[0])
            var after = try await store.meetingSegments(id: meeting.id)
            #expect(after.map(\.speakerID) == [meeting.speakers[0], meeting.speakers[0], meeting.speakers[0]])
            #expect(after.map(\.speakerMoved) == [false, true, true])
            // Moving them again where they already are changes nothing.
            #expect(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[1].id], to: .speaker(meeting.speakers[0]), at: start)
                    == nil)

            #expect(try await store.undoChangeSet(moved.changeSet).state == .undone)
            after = try await store.meetingSegments(id: meeting.id)
            #expect(after.map(\.speakerID) == [meeting.speakers[0], meeting.speakers[1], meeting.speakers[1]])
            #expect(after.allSatisfy { !$0.speakerMoved })
        }
    }

    @Test func movingALineToANewSpeakerAddsItAndItsUndoLeavesItWithoutLines() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 0)])
            let lines = try await store.meetingSegments(id: meeting.id)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[1].id], to: .newSpeaker, at: start))
            let rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows.map(\.ordinal) == [1, 2])
            #expect(rows[1].id == moved.speakerID)
            #expect(try await store.meetingSegments(id: meeting.id).map(\.speakerID) == [rows[0].id, rows[1].id])

            #expect(try await store.undoChangeSet(moved.changeSet).state == .undone)
            let undone = try await store.meetingSpeakers(id: meeting.id)
            #expect(undone.map(\.id) == [rows[0].id], "no line shows the new speaker, so nothing lists it")
            #expect(try await store.meetingSegments(id: meeting.id).map(\.speakerID) == [rows[0].id, rows[0].id])

            // New Speaker again takes the same number.
            let again = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[0].id], to: .newSpeaker, at: start))
            #expect(again.speakerID == moved.speakerID)
            #expect(try await store.meetingSpeakers(id: meeting.id).map(\.ordinal) == [1, 2])
        }
    }

    /// A speaker without lines of its own is free for New Speaker only while nothing else hangs on it: one that others
    /// are joined into still names their lines, and one that is joined shows its target's name.
    @Test(arguments: [false, true])
    func aNewSpeakerNeverTakesOneThatIsJoined(_ emptiesTheTarget: Bool) async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2)])
            let lines = try await store.meetingSegments(id: meeting.id).map(\.id)
            try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [meeting.speakers[2]: "Jon"], at: start)
            try await store.mergeMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[1], into: meeting.speakers[0], at: start)
            _ = try await store.moveMeetingLines(
                meetingID: meeting.id, segmentIDs: [lines[emptiesTheTarget ? 0 : 1]],
                to: .speaker(meeting.speakers[2]), at: start)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[2]], to: .newSpeaker, at: start))
            #expect(!meeting.speakers.contains(moved.speakerID))
        }
    }

    /// A joined speaker can be the target when another window joined it: the lines go to the speaker it stands for, so
    /// a later Separate takes none of them away.
    @Test func aMoveToAJoinedSpeakerGoesToItsTarget() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2)])
            let line = try #require(try await store.meetingSegments(id: meeting.id).last).id
            try await store.mergeMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[1], into: meeting.speakers[0], at: start)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [line], to: .speaker(meeting.speakers[1]), at: start))
            #expect(moved.speakerID == meeting.speakers[0])
            #expect(try await store.meetingSegments(id: meeting.id).last?.speakerID == meeting.speakers[0])
        }
    }

    @Test func aMoveIsRefusedForAnotherMeetingALiveLineOrTwoTracks() async throws {
        try await store { store in
            // A room with speakers on both tracks and one caption no final pass has replaced.
            let meeting = try await separated(store, lines: [(0, 1_000, "others", 0)], inPerson: true)
            try await store.replaceSegments(
                meetingID: meeting.id, track: .me,
                with: [MeetingSegmentDraft(startMs: 1_000, endMs: 2_000, text: "me", speaker: 0)],
                engine: "ultra", ms: 1)
            try await store.insertLiveSegments(
                meetingID: meeting.id, track: .others,
                segments: [MeetingSegmentDraft(startMs: 2_000, endMs: 3_000, text: "live")], onSpeakers: false)
            let other = try await separated(store, lines: [(0, 1_000, "b", 0)])
            let theirs = try #require(try await store.meetingSegments(id: other.id).first).id
            let before = try await store.meetingSegments(id: meeting.id)
            func line(_ text: String) throws -> String { try #require(before.first { $0.text == text }).id }
            func speaker(_ track: MeetingTrack) async throws -> MeetingSpeakerTarget {
                .speaker(try #require(try await store.meetingSpeakers(id: meeting.id).first { $0.track == track }).id)
            }
            let (others, me) = (try await speaker(.others), try await speaker(.me))
            let refused: [(String, [String], MeetingSpeakerTarget)] = [
                ("another meeting", [theirs], .newSpeaker), ("no line", ["missing"], .newSpeaker),
                ("a live line", [try line("live")], .newSpeaker), ("a live line", [try line("live")], others),
                ("two tracks", [try line("others"), try line("me")], .newSpeaker),
                ("two tracks", [try line("others"), try line("me")], others),
                ("two tracks", [try line("others"), try line("me")], me),
                ("the other track's speaker", [try line("others")], me),
                ("the other track's speaker", [try line("me")], others),
            ]
            for (reason, lines, target) in refused {
                await #expect(throws: StoreError.invalidJournal, "\(reason)") {
                    try await store.moveMeetingLines(meetingID: meeting.id, segmentIDs: lines, to: target, at: start)
                }
            }
            #expect(try await store.meetingSegments(id: meeting.id) == before)
        }
    }

    /// Redo Final Transcript often hears the same again. Then it writes nothing, so the line the owner moved is still
    /// that line and its Undo holds. Once it writes other words, every line is new, and the Undo touches none of them.
    @Test(arguments: [false, true])
    func anUndoAfterARedoActsOnTheMovedLineOrOnNone(_ hearsOtherWords: Bool) async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 1)])
            let (first, second) = (meeting.speakers[0], meeting.speakers[1])
            let before = try await store.meetingSegments(id: meeting.id).map(\.id)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [before[1]], to: .speaker(first), at: start))
            try await store.replaceSegments(
                meetingID: meeting.id, track: .others,
                with: [("a", 0), ("b", 1), ("c", 1)].enumerated().map {
                    MeetingSegmentDraft(
                        startMs: $0 * 1_000, endMs: ($0 + 1) * 1_000, text: $1.0 + (hearsOtherWords ? "!" : ""),
                        speaker: $1.1)
                }, engine: "ultra", ms: 1)
            var after = try await store.meetingSegments(id: meeting.id)
            #expect(after.map(\.speakerID) == [first, first, second])
            #expect(after.map(\.speakerMoved) == [false, true, false])
            #expect(Set(after.map(\.id)).isDisjoint(with: before) == hearsOtherWords)
            #expect((after.map(\.id) == before) != hearsOtherWords)
            let undone = try await store.undoChangeSet(moved.changeSet)
            after = try await store.meetingSegments(id: meeting.id)
            #expect(undone.state == (hearsOtherWords ? .tombstone : .undone))
            #expect(after.map(\.speakerID) == [first, hearsOtherWords ? first : second, second])
            #expect(after.map(\.speakerMoved) == [false, hearsOtherWords, false])
        }
    }

    @Test func aMovedLineAndItsNewSpeakerSurviveARedo() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 2_000, "a", 0), (2_000, 4_000, "b", 0)])
            let lines = try await store.meetingSegments(id: meeting.id)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[1].id], to: .newSpeaker, at: start))
            try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [moved.speakerID: "Jon"], at: start)
            // The new pass hears one speaker again; the moved stretch keeps the speaker the owner gave it.
            try await store.replaceSegments(
                meetingID: meeting.id, track: .others,
                with: [
                    MeetingSegmentDraft(startMs: 0, endMs: 2_100, text: "A", speaker: 0),
                    MeetingSegmentDraft(startMs: 2_100, endMs: 3_900, text: "B", speaker: 0),
                ], engine: "ultra", ms: 1)
            let rows = try await store.meetingSpeakers(id: meeting.id)
            #expect(rows.map(\.name) == [nil, "Jon"])
            let after = try await store.meetingSegments(id: meeting.id)
            #expect(after.map(\.speakerID) == [rows[0].id, moved.speakerID])
            #expect(after.map(\.speakerMoved) == [false, true])
            // The line has a new id, so its Undo can no longer be taken.
            #expect(try await store.undoChangeSet(moved.changeSet).state == .tombstone)
        }
    }

    @Test func anUndoKeepsAFieldChangedSince() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let set = try #require(
                try await store.mergeMeetingSpeaker(
                    meetingID: meeting.id, speakerID: meeting.speakers[1], into: meeting.speakers[0], at: start))
            try await store.mergeMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[1], into: nil, at: start)
            let undone = try await store.undoChangeSet(set)
            #expect(undone.state == .undone && undone.keptFields == [meeting.speakers[1]])
            #expect(try await store.meetingSpeakers(id: meeting.id)[1].mergedInto == nil)
        }
    }

    /// Another window, or the journal, can undo sets out of order. A field that no longer fits beside what changed
    /// since is kept, so an Undo never fails on the table's checks and never closes a join into a loop.
    @Test func anUndoOutOfOrderKeepsWhatNoLongerFits() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)], track: .me, inPerson: true)
            let (first, second) = (meeting.speakers[0], meeting.speakers[1])
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start).identity
            // A cleared name cannot come back beside the link made since.
            try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [first: "Cameron"], at: start)
            let cleared = try #require(
                try await store.nameMeetingSpeakers(meetingID: meeting.id, names: [first: nil], at: start))
            try await store.linkMeetingSpeaker(meetingID: meeting.id, speakerID: first, person: jon.id, at: start)
            #expect(try await store.undoChangeSet(cleared).keptFields == [first])
            #expect(try await names(store, meeting.id) == ["Jon", nil])

            // A second Me cannot come back beside the one chosen since.
            try await store.setMeetingSpeakerIsMe(meetingID: meeting.id, speakerID: second, true, at: start)
            let unmarked = try #require(
                try await store.setMeetingSpeakerIsMe(meetingID: meeting.id, speakerID: second, false, at: start))
            try await store.setMeetingSpeakerIsMe(meetingID: meeting.id, speakerID: first, true, at: start)
            #expect(try await store.undoChangeSet(unmarked).keptFields == [second])
            #expect(try await names(store, meeting.id) == ["Me", nil])

            // A separated join cannot come back once its target was joined the other way.
            try await store.mergeMeetingSpeaker(meetingID: meeting.id, speakerID: first, into: second, at: start)
            let separated = try #require(
                try await store.mergeMeetingSpeaker(meetingID: meeting.id, speakerID: first, into: nil, at: start))
            try await store.mergeMeetingSpeaker(meetingID: meeting.id, speakerID: second, into: first, at: start)
            #expect(try await store.undoChangeSet(separated).keptFields == [first])
            #expect(try await store.meetingSpeakers(id: meeting.id).map(\.mergedInto) == [nil, first])
        }
    }

    /// Redact removes a speaker whose last line was moved away, so the Undo of that move has nothing to go back to.
    @Test func anUndoOfAMoveFromASpeakerThatIsGoneIsKept() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 0)])
            let lines = try await store.meetingSegments(id: meeting.id)
            let moved = try #require(
                try await store.moveMeetingLines(
                    meetingID: meeting.id, segmentIDs: [lines[1].id], to: .speaker(meeting.speakers[0]), at: start))
            try await store.redactMeetingSegment(meetingID: meeting.id, segmentID: lines[2].id)
            let line = try #require(try await store.meetingSegments(id: meeting.id).first { $0.id == lines[1].id })
            let undone = try await store.undoChangeSet(moved.changeSet)
            #expect(undone.state == .undone && undone.keptFields == [line.id])
            #expect(
                try await store.meetingSegments(id: meeting.id).first { $0.id == line.id }?.speakerID
                    == meeting.speakers[0])
        }
    }

    /// The Action items page and the meeting read the same names: a merge in People, a person in Trash and a speaker
    /// no line shows any more.
    @Test func actionItemsReadTheSameSpeakersAsTheMeeting() async throws {
        try await store { store in
            let meeting = try await separated(store, lines: [(0, 1_000, "I will", 0), (1_000, 2_000, "b", 1)])
            let input = try #require(try await store.meetingSummaryInput(id: meeting.id))
            try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test-model", milliseconds: 1, droppedLines: 0,
                    lines: [.init(kind: .action, text: "Send it", segmentIDs: [input.segments[0].id])]),
                for: input, at: start)
            let line = try #require(try await store.meetingSummary(meetingID: meeting.id)?.lines.first)
            try await store.editMeetingSummaryLine(id: line.id, .status(.open), at: start)
            let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: start).identity
            let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron", at: start).identity
            try await store.linkMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[0], person: jon.id, at: start)
            _ = try await store.mergeGraphIdentity(jon, into: cameron, at: start)
            let item = try #require(try await store.actionItems().first)
            #expect(item.speakers.map(\.personName) == ["Cameron", nil])
            #expect(try await store.meetingSpeakers(id: meeting.id) == item.speakers)
        }
    }

    // MARK: Citations across joins (task 2.6)

    @Test func aCitationOverTwoJoinedSpeakersReadsTheJoinedSpeaker() async throws {
        try await store { store in
            let meeting = try await separated(
                store, lines: [(0, 2_000, "Send the budget", 0), (2_000, 4_000, "I will", 1)])
            let input = try #require(try await store.meetingSummaryInput(id: meeting.id))
            let cited = try #require(input.segments.first).id
            try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test-model", milliseconds: 1, droppedLines: 0,
                    lines: [.init(kind: .decision, text: "The budget goes out", segmentIDs: [cited])]),
                for: input, at: start)
            // A new pass cuts the same words in two, so the one block now stands on a line of each speaker.
            try await store.replaceSegments(
                meetingID: meeting.id, track: .others,
                with: [
                    MeetingSegmentDraft(startMs: 0, endMs: 1_000, text: "Send the", speaker: 0),
                    MeetingSegmentDraft(startMs: 1_000, endMs: 4_000, text: "budget I will", speaker: 1),
                ], engine: "ultra", ms: 1)
            func citations() async throws -> [TranscriptCitation] {
                let record = try #require(try await store.meetingSummary(meetingID: meeting.id))
                return record.lines.flatMap(\.citations)
            }
            let split = try await citations()
            #expect(split.map(\.segmentIDs.count) == [2], "the quote spans a line of each speaker")
            #expect(split.map(\.speakerID) == [nil], "two speakers in one block have none")

            try await store.mergeMeetingSpeaker(
                meetingID: meeting.id, speakerID: meeting.speakers[1], into: meeting.speakers[0], at: start)
            #expect(try await citations().map(\.speakerID) == [meeting.speakers[0]])
        }
    }
}
