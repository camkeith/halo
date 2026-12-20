import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Speakers in the store (add-meeting-speakers tasks 1.7 and 1.11): the first pass, Redo (D8), redaction, names with
/// Undo (D10), the consent flag (D11) and the migration.
@Suite struct MeetingSpeakerStoreTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func store(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
        await store.close()
    }

    private func pass(_ store: LocalStore, _ id: String, _ lines: [(Int, Int, String, Int?)]) async throws {
        try await store.replaceSegments(
            meetingID: id, track: .others,
            with: lines.map { MeetingSegmentDraft(startMs: $0.0, endMs: $0.1, text: $0.2, speaker: $0.3) },
            engine: "ultra", ms: 1)
    }

    private func speakerOf(_ store: LocalStore, _ id: String) async throws -> [String: String?] {
        Dictionary(
            uniqueKeysWithValues: try await store.meetingSegments(id: id).map { ($0.text, $0.speakerID) })
    }

    private func moveLine(_ store: LocalStore, text: String, to speaker: String) async throws {
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE transcript_segment SET speaker_id = ?, speaker_moved = 1 WHERE text = ?",
                arguments: [speaker, text])
        }
    }

    @Test func aFirstPassAddsSpeakersByFirstSpeech() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 1_000, "one", 0), (1_000, 2_000, "two", 1), (2_000, 3_000, "three", 0)])
            let snapshot = try #require(try await store.meetingPlaybackSnapshot(id: id))
            #expect(snapshot.speakers.map(\.ordinal) == [1, 2])
            #expect(snapshot.speakers.allSatisfy { $0.track == .others && $0.name == nil && !$0.isOwner })
            let first = snapshot.speakers[0].id
            #expect(snapshot.segments.map(\.speakerID) == [first, snapshot.speakers[1].id, first])
            #expect(snapshot.segments.allSatisfy { !$0.speakerMoved })
            #expect(try await store.meetingSpeakers(id: id) == snapshot.speakers)
        }
    }

    /// A citation carries the speaker of its line, and an action item its meeting's speakers, so both can read the
    /// label the transcript shows. A block whose lines have different speakers, or none, has no speaker.
    @Test func citationsAndActionItemsCarryTheSpeakers() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 1_000, "Send the budget", 0), (2_000, 3_000, "Book the room", nil)])
            try await store.setMeetingState(id: id, .done)
            let speakers = try await store.meetingSpeakers(id: id)
            let input = try #require(try await store.meetingSummaryInput(id: id))
            try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test-model", milliseconds: 1, droppedLines: 0,
                    lines: input.segments.map { .init(kind: .action, text: $0.text, segmentIDs: [$0.id]) }),
                for: input, at: start)
            let record = try #require(try await store.meetingSummary(meetingID: id))
            #expect(record.lines.map { $0.citations.map(\.speakerID) } == [[speakers.first?.id], [nil]])
            for line in record.lines { try await store.editMeetingSummaryLine(id: line.id, .status(.open), at: start) }
            let items = try await store.actionItems().filter { $0.meetingID == id }
            #expect(items.count == 2 && items.allSatisfy { $0.speakers == speakers && !$0.inPerson })
            #expect(items.map { $0.line.citations.first?.speakerID } == [speakers.first?.id, nil])
        }
    }

    @Test func aPassWithoutSpeakersAddsNone() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, state: .processing)
            try await pass(store, id, [(0, 1_000, "one", nil)])
            #expect(try await store.meetingSpeakers(id: id).isEmpty)
            #expect(try await store.meetingSegments(id: id).map(\.speakerID) == [nil])
        }
    }

    @Test func redoWithOtherTimesKeepsTheNameAndTheMovedLine() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(
                store, id, [(0, 2_000, "jon one", 0), (2_000, 4_000, "cameron", 1), (4_000, 5_000, "jon two", 0)])
            let speakers = try await store.meetingSpeakers(id: id)
            let (jon, cameron) = (speakers[0].id, speakers[1].id)
            try await store.nameMeetingSpeakers(meetingID: id, names: [jon: "Jon"], at: start)
            try await moveLine(store, text: "jon two", to: cameron)

            // The pass numbers them the other way round and moves every boundary a little.
            try await pass(
                store, id,
                [
                    (0, 2_100, "Jon one.", 1), (2_100, 3_900, "Cameron.", 0), (3_900, 5_100, "Jon two.", 1),
                    (5_100, 6_000, "Someone new.", 2),
                ])
            let after = try await store.meetingSpeakers(id: id)
            #expect(after.map(\.id) == [jon, cameron, after[2].id])
            #expect(after.map(\.ordinal) == [1, 2, 3])
            #expect(after[0].name == "Jon")
            let lines = try await store.meetingSegments(id: id)
            #expect(lines.map(\.speakerID) == [jon, cameron, cameron, after[2].id])
            #expect(lines.map(\.speakerMoved) == [false, false, true, false])
        }
    }

    @Test func redoWithoutSpeakersKeepsThemByOverlap() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 2_000, "a", 0), (2_000, 4_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[1]: "Cameron"], at: start)
            // "middle" ties 500 to 500 and keeps the first; "nobody" is outside both.
            try await pass(
                store, id,
                [
                    (0, 1_900, "A", nil), (1_500, 2_500, "middle", nil), (2_500, 4_000, "B", nil),
                    (4_000, 5_000, "nobody", nil),
                ])
            #expect(try await store.meetingSpeakers(id: id).map(\.id) == speakers)
            let expected: [String: String?] = [
                "A": speakers[0], "middle": speakers[0], "B": speakers[1], "nobody": String?.none,
            ]
            #expect(try await speakerOf(store, id) == expected)
        }
    }

    @Test func aSpeakerJoinedIntoOneWithoutLinesKeepsItsTargetThroughRedo() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 2_000, "a", 0), (2_000, 4_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: start)
            try await store.withWrite { db in
                try db.execute(
                    sql: "UPDATE meeting_speaker SET merged_into = ? WHERE id = ?",
                    arguments: [speakers[0], speakers[1]])
            }
            // Only the joined speaker is heard now; the target keeps its name for the joined speaker's lines.
            try await pass(store, id, [(2_000, 4_000, "b again", 0)])
            let after = try await store.meetingSpeakers(id: id)
            #expect(after.map(\.id) == speakers)
            #expect(after[0].name == "Jon")
            #expect(after[1].mergedInto == speakers[0])

            // Once the joined speaker is gone too, both go.
            try await pass(store, id, [(5_000, 6_000, "later", nil)])
            #expect(try await store.meetingSpeakers(id: id).isEmpty)
        }
    }

    @Test func anIdenticalPassRewritesNothing() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            let lines: [(Int, Int, String, Int?)] = [(0, 1_000, "one", 0), (1_000, 2_000, "two", 1)]
            try await pass(store, id, lines)
            let before = try await store.meetingSegments(id: id)
            try await pass(store, id, lines)
            #expect(try await store.meetingSegments(id: id) == before)
            // A different speaker for the same words is a change.
            try await pass(store, id, [(0, 1_000, "one", 0), (1_000, 2_000, "two", 0)])
            let after = try await store.meetingSegments(id: id)
            #expect(after.map(\.id) != before.map(\.id))
            #expect(Set(after.compactMap(\.speakerID)).count == 1)
            #expect(try await store.meetingSpeakers(id: id).count == 1)
        }
    }

    @Test func aSpeakerChangeLeavesSearchAsItWas() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "quarterly pineapple", 0), (1_000, 2_000, "lychee", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            try await moveLine(store, text: "lychee", to: speakers[0])
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: start)
            #expect(try await store.search(.meeting, query: "pineapple") == [id])
            #expect(try await store.search(.meeting, query: "lychee") == [id])
            #expect(try await store.search(.meeting, query: "Jon").isEmpty)
        }
    }

    @Test func redactingASpeakersOnlyLineRemovesTheSpeakerAndItsName() async throws {
        try await store { store in
            let id = try await finishedMeeting(
                store, at: start, seconds: 2, audioExpiresAt: start.addingTimeInterval(86_400))
            try await pass(store, id, [(100, 600, "keep this", 0), (900, 1_100, "private words", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            let token = "Quillspeaker"
            let set = try #require(
                try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[1]: token], at: start))
            let line = try #require(try await store.meetingSegments(id: id).first { $0.text == "private words" })
            try await store.redactMeetingSegment(meetingID: id, segmentID: line.id)
            #expect(try await store.meetingSpeakers(id: id).map(\.id) == [speakers[0]])
            #expect(try await textHit(store, token: token) == nil)
            #expect(try await store.undoChangeSet(set).state == .tombstone)
        }
    }

    @Test func namesSaveAsOneSetWithUndoAndRedo() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 6, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1), (2_000, 3_000, "c", 2)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[2]: "Cameron"], at: start)
            let set = try #require(
                try await store.nameMeetingSpeakers(
                    meetingID: id, names: [speakers[0]: "  Jon ", speakers[1]: "Cameron", speakers[2]: " "],
                    at: start))
            func names() async throws -> [String?] { try await store.meetingSpeakers(id: id).map(\.name) }
            func namers() async throws -> [MeetingSpeakerNamer?] {
                try await store.meetingSpeakers(id: id).map(\.namedBy)
            }
            #expect(try await names() == ["Jon", "Cameron", nil])
            #expect(try await namers() == [.owner, .owner, nil])
            let fields = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_field WHERE change_set_id = ?", arguments: [set])
            }
            #expect(fields == 3)

            let undone = try await store.undoChangeSet(set)
            #expect(undone.state == .undone && undone.keptFields.isEmpty)
            #expect(try await names() == [nil, nil, "Cameron"])
            let redo = try #require(undone.recordedChangeSetID)
            #expect(try await store.undoChangeSet(redo).state == .undone)
            #expect(try await names() == ["Jon", "Cameron", nil])

            // Saving the same names again changes nothing.
            #expect(
                try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[0]: "Jon"], at: start) == nil)
        }
    }

    @Test func anUndoKeepsANameChangedSince() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            let set = try #require(
                try await store.nameMeetingSpeakers(
                    meetingID: id, names: [speakers[0]: "Jon", speakers[1]: "Cameron"], at: start))
            try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[1]: "Cam"], at: start)
            let undone = try await store.undoChangeSet(set)
            #expect(undone.keptFields == [speakers[1]])
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == [nil, "Cam"])
        }
    }

    @Test func namesAreRefusedForAnotherMeetingALinkedSpeakerOrTrash() async throws {
        try await store { store in
            let one = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            let two = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, one, [(0, 1_000, "a", 0)])
            try await pass(store, two, [(0, 1_000, "b", 0)])
            let theirs = try #require(try await store.meetingSpeakers(id: two).first).id
            await #expect(throws: StoreError.invalidJournal) {
                try await store.nameMeetingSpeakers(meetingID: one, names: [theirs: "Jon"], at: start)
            }
            // A speaker that no longer exists is skipped, not refused.
            #expect(try await store.nameMeetingSpeakers(meetingID: one, names: ["missing": "Jon"], at: start) == nil)
            try await store.withWrite { db in
                try db.execute(sql: "UPDATE meeting_speaker SET is_owner = 1 WHERE id = ?", arguments: [theirs])
            }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.nameMeetingSpeakers(meetingID: two, names: [theirs: "Jon"], at: start)
            }
            let mine = try #require(try await store.meetingSpeakers(id: one).first).id
            try await store.setMeetingState(id: one, .done)
            try await store.trashMeeting(id: one, at: start)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.nameMeetingSpeakers(meetingID: one, names: [mine: "Jon"], at: start)
            }
            #expect(try await textHit(store, token: "Jon") == nil)
        }
    }

    @Test func hostileNamesAreStoredAsOneVisibleLine() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            let hostile = "Jon'); DROP TABLE meeting_speaker; --\u{202E}\u{0000}🙂"
            let long = String(repeating: "Cameron ", count: 2_000)
            try await store.nameMeetingSpeakers(
                meetingID: id, names: [speakers[0]: hostile, speakers[1]: long], at: start)
            let names = try await store.meetingSpeakers(id: id).map(\.name)
            #expect(names == ["Jon'); DROP TABLE meeting_speaker; --🙂", long.trimmingCharacters(in: .whitespaces)])
        }
    }

    /// The first pass that gives the call speakers clears the renamed call audio, which nothing shows from then on,
    /// under its own history message: nobody renamed it. A pass without speakers, or a call never renamed, writes none.
    @Test func theFirstSeparationReplacesTheCallAudioName() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", nil), (1_000, 2_000, "b", nil)])
            let rename = try #require(try await store.renameOthersSpeaker(id: id, label: "Jon", at: start))
            try await pass(store, id, [(0, 1_000, "a", nil), (1_000, 2_000, "b", nil)])
            #expect(try await store.meeting(id: id)?.speakerOthers == "Jon")
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            let sets = try await store.withDatabase { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT change_set.id, message_key, before_value, after_value FROM change_set
                        JOIN change_field ON change_field.change_set_id = change_set.id
                        WHERE object_kind = 'meeting' AND object_id = ? AND field_name = 'speaker_others'
                        ORDER BY change_set.rowid
                        """, arguments: [id]
                ).map {
                    (
                        $0["id"] as String, $0["message_key"] as String, $0["before_value"] as String?,
                        $0["after_value"] as String?
                    )
                }
            }
            #expect(sets.map(\.1) == ["meeting.renameSpeaker", "meeting.speakersReplaceCallName"])
            #expect(sets.last?.2 == "Jon" && sets.last?.3 == nil)
            #expect(try await store.changeMessage(id: rename).hasPrefix("Renamed call audio in a meeting"))
            let clear = try #require(sets.last?.0)
            #expect(
                try await store.changeMessage(id: clear).hasPrefix(
                    "Replaced the call audio name with speakers in a meeting"))
            // A second separated pass finds nothing to clear.
            try await pass(store, id, [(0, 1_000, "a", 1), (1_000, 2_000, "b", 0)])
            let count = try await store.withDatabase { db in
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM change_field WHERE object_id = ? AND field_name = 'speaker_others'",
                    arguments: [id])
            }
            #expect(count == 2)
        }
    }

    /// Whoever writes, the store keeps no invisible name and none of the transcript's own labels (D9); lookalike
    /// letters are names since round 3.
    @Test func theStoreClearsInvisibleAndReservedNames() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let speaker = try #require(try await store.meetingSpeakers(id: id).first).id
            for name in [
                "Me", "\u{1D40C}\u{1D41E}", "Ｍｅ", "\u{2060}\u{202E}", "\u{200D}", "In the room", "Others",
                "Speaker\u{00A0}7", "speaker 12",
            ] {
                try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: "Jon"], at: start)
                try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: name], at: start)
                let stored = try await store.meetingSpeakers(id: id).first?.name
                #expect(stored == nil, "\(name.unicodeScalars.map(\.value))")
            }
            try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: "Me\u{2060}lanie\u{202E}"], at: start)
            #expect(try await store.meetingSpeakers(id: id).first?.name == "Melanie")
            for name in ["\u{041C}\u{0435}", "\u{039C}e", "\u{041E}thers", "M\u{1EB9}"] {
                try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: name], at: start)
                #expect(try await store.meetingSpeakers(id: id).first?.name == name)
            }
        }
    }

    /// A Save that reaches the store after a Redo removed one of its speakers keeps the other names (audit).
    @Test func aStaleSaveSkipsARemovedSpeakerAndSavesTheRest() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            try await pass(store, id, [(0, 2_000, "a b", 0)])
            #expect(try await store.meetingSpeakers(id: id).map(\.id) == [speakers[0]])
            let set = try #require(
                try await store.nameMeetingSpeakers(
                    meetingID: id, names: [speakers[0]: "Jon", speakers[1]: "Cameron"], at: start))
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == ["Jon"])
            let fields = try await store.withDatabase { db in
                try String.fetchAll(
                    db, sql: "SELECT object_id FROM change_field WHERE change_set_id = ?", arguments: [set])
            }
            #expect(fields == [speakers[0]])
            #expect(try await store.undoChangeSet(set).state == .undone)
            #expect(try await store.meetingSpeakers(id: id).map(\.name) == [nil])
            #expect(
                try await store.nameMeetingSpeakers(meetingID: id, names: [speakers[1]: "Cameron"], at: start) == nil)
        }
    }

    @Test func concurrentSavesEachLandAsTheirOwnSet() async throws {
        try await store { store in
            let id = try await finishedMeeting(store, at: start, seconds: 2, state: .processing)
            try await pass(store, id, [(0, 1_000, "a", 0), (1_000, 2_000, "b", 1)])
            let speakers = try await store.meetingSpeakers(id: id).map(\.id)
            let sets = try await withThrowingTaskGroup(of: String?.self) { group in
                for index in 0..<20 {
                    group.addTask {
                        try await store.nameMeetingSpeakers(
                            meetingID: id, names: [speakers[index % 2]: "Jon \(index)"], at: self.start)
                    }
                }
                return try await group.reduce(into: [String?]()) { $0.append($1) }
            }
            #expect(sets.compactMap { $0 }.count == 20)
            let names = try await store.meetingSpeakers(id: id).compactMap(\.name)
            #expect(names.count == 2 && names.allSatisfy { $0.hasPrefix("Jon ") })
        }
    }

    @Test func theConsentFlagIsSetAtTheStartOrLater() async throws {
        try await store { store in
            let recording = try await startMeeting(store, at: start)
            let older = try await finishedMeeting(store, at: start, seconds: 2, state: .done)
            let newer = try await store.createMeeting(
                createdAt: start, title: nil, sourceApp: nil, inPerson: false, language: "en",
                calendarSeriesKey: nil, occurrenceDate: nil, comparesVoices: true)
            #expect(try await store.meeting(id: older)?.comparesVoices == false)
            #expect(try await store.meeting(id: newer)?.comparesVoices == true)
            // A Redo that only redoes leaves the flag; Tell Speakers Apart sets it with its Redo.
            try await store.prepareFinalTranscript(id: older, language: nil)
            #expect(try await store.meeting(id: older)?.comparesVoices == false)
            try await store.prepareFinalTranscript(id: older, language: nil, comparesVoices: true)
            #expect(try await store.meeting(id: older)?.comparesVoices == true)
            // A refused Redo, of a meeting still recording or one that is gone, sets nothing.
            for id in [recording, "missing"] {
                await #expect(throws: StoreError.invalidJournal) {
                    try await store.prepareFinalTranscript(id: id, language: nil, comparesVoices: true)
                }
            }
            #expect(try await store.meeting(id: recording)?.comparesVoices == false)
        }
    }

    @Test func aPopulatedLibraryGainsTheSpeakerColumns() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let identifiers = try LocalStore.migrationPlan().migrations
        let index = try #require(identifiers.firstIndex { $0.hasSuffix("-meeting-speakers") })
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: identifiers[index - 1])
        try await old.open()
        let id = try await finishedMeeting(old, at: start, seconds: 2, state: .processing)
        try await old.replaceSegments(
            meetingID: id, track: .others, with: [.init(startMs: 0, endMs: 900, text: "quarterly pineapple")],
            engine: "ultra", ms: 1)
        let renamed = try #require(try await old.renameMeeting(id: id, title: "Planning", at: start))
        #expect(try await old.meetingSpeakers(id: id).isEmpty)
        await old.close()

        let store = fixture.store()
        try await store.open()
        let record = try #require(try await store.meeting(id: id))
        #expect(record.comparesVoices == false)
        #expect(record.title == "Planning")
        let lines = try await store.meetingSegments(id: id)
        #expect(lines.map(\.text) == ["quarterly pineapple"])
        #expect(lines.allSatisfy { $0.speakerID == nil && !$0.speakerMoved })
        #expect(try await store.search(.meeting, query: "pineapple") == [id])
        #expect(try await store.undoChangeSet(renamed).state == .undone)
        // A Redo of the old meeting separates once it is asked to.
        try await pass(store, id, [(0, 900, "Quarterly pineapple.", 0)])
        #expect(try await store.meetingSpeakers(id: id).count == 1)
        await store.close()
        // A fresh connection: a pooled reader that ran a check before the last write can report stale FTS5 pages.
        let reopened = fixture.store()
        try await reopened.open()
        let sound = try await reopened.withDatabase { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
                && Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
        }
        #expect(sound)
        await reopened.close()
    }
}
