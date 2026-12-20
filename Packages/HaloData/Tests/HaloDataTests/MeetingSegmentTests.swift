import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingSegmentTests {
    @Test func anOthersWriteFailureRollsBackTheWholeFinalTranscript() async throws {
        try await withMeetingStore { store in
            let now = Date()
            let id = try await finishedMeeting(store, at: now, state: .processing, audioExpiresAt: now)
            for track in MeetingTrack.allCases {
                try await store.insertLiveSegments(
                    meetingID: id, track: track,
                    segments: [MeetingSegmentDraft(startMs: 0, endMs: 800, text: "pineapple")], onSpeakers: false)
            }
            let live = try await store.meetingSegments(id: id)
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER reject_final_others BEFORE INSERT ON transcript_segment
                        WHEN new.track = 'others' AND new.pass = 'final'
                        BEGIN SELECT RAISE(ABORT, 'test write failure'); END
                        """)
            }
            let result = MeetingTranscript(
                segments: [LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 900, text: "blueberry")],
                engine: .ultra, audioMilliseconds: 1_000, decodeMilliseconds: 100)
            let tracks: [MeetingTrack: MeetingTranscript] = [.me: result, .others: result]
            await #expect(throws: DatabaseError.self) { try await store.commitFinalTranscript(id: id, tracks: tracks) }
            let record = try #require(try await store.meeting(id: id))
            #expect(record.state == .processing)
            #expect(record.finalEngine == nil)
            #expect(record.recordings.count == 2)
            for segment in live {
                #expect(try await store.transcriptBlockParts(meetingID: id, blockID: segment.id) == [segment.id])
            }
            #expect(try await store.meetingSegments(id: id) == live)
            #expect(try await store.search(.meeting, query: "pineapple") == [id])
            #expect(try await store.search(.meeting, query: "blueberry").isEmpty)

            try await store.withWrite { db in try db.execute(sql: "DROP TRIGGER reject_final_others") }
            try await store.commitFinalTranscript(id: id, tracks: tracks)
            let done = try #require(try await store.meeting(id: id))
            #expect(done.state == .done)
            #expect(done.finalEngine == result.engine.rawValue)
            #expect(done.recordings.isEmpty)
            #expect(try await store.search(.meeting, query: "blueberry") == [id])
            #expect(try await store.search(.meeting, query: "pineapple").isEmpty)
        }
    }

    @Test func theFinalPassReplacesLiveSegmentsInOneTransaction() async throws {
        try await withMeetingStore { store in
            let id = try await startMeeting(store)
            try await store.insertLiveSegments(
                meetingID: id, track: .others,
                segments: [
                    MeetingSegmentDraft(startMs: 0, endMs: 2_000, text: "the quarterly pineapple"),
                    MeetingSegmentDraft(startMs: 3_000, endMs: 4_000, text: "next steps"),
                ], onSpeakers: false)
            try await store.insertLiveSegments(
                meetingID: id, track: .me,
                segments: [MeetingSegmentDraft(startMs: 2_000, endMs: 3_000, text: "agreed on lychee")],
                onSpeakers: false)
            #expect(try await store.search(.meeting, query: "pineapple") == [id])

            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: [
                    MeetingSegmentDraft(startMs: 0, endMs: 2_100, text: "The quarterly roadmap."),
                    MeetingSegmentDraft(startMs: 3_000, endMs: 4_000, text: "Next steps."),
                ], engine: "parakeetUltra", ms: 1_400)
            let segments = try await store.meetingSegments(id: id)
            let others = segments.filter { $0.track == .others }
            #expect(others.map(\.pass) == [.final, .final])
            #expect(others.map(\.text) == ["The quarterly roadmap.", "Next steps."])
            // The Me track keeps its live captions until its own final pass.
            #expect(segments.filter { $0.track == .me }.map(\.pass) == [.live])
            #expect(try await store.search(.meeting, query: "pineapple").isEmpty)
            #expect(try await store.search(.meeting, query: "lychee") == [id])
            let record = try #require(try await store.meeting(id: id))
            #expect(record.finalEngine == "parakeetUltra")
            #expect(record.finalMs == 1_400)
            let fts = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transcript_fts WHERE transcript_fts MATCH 'pineapple'")
            }
            #expect(fts == 0)

            // A redo replaces the earlier final pass.
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: [MeetingSegmentDraft(startMs: 0, endMs: 2_100, text: "The yearly roadmap.")],
                engine: "appleSpeech", ms: 900)
            #expect(
                try await store.meetingSegments(id: id).filter { $0.track == .others }.map(\.text) == [
                    "The yearly roadmap."
                ])
            #expect(try await store.search(.meeting, query: "quarterly").isEmpty)
        }
    }

    /// Spec "Spoken words are found".
    @Test func spokenWordsAreFound() async throws {
        try await withMeetingStore { store in
            let id = try await finishedMeeting(store, at: Date(), title: "Planning", state: .processing)
            let other = try await finishedMeeting(store, at: Date(), title: "Other", state: .processing)
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Let's review the quarterly roadmap")],
                engine: "parakeetUltra", ms: 300)
            #expect(try await store.search(.meeting, query: "roadmap") == [id])
            #expect(try await store.search(.meeting, query: "planning") == [id])
            #expect(try await store.search(.meeting, query: "other") == [other])
            await #expect(throws: StoreError.invalidQuery) {
                try await store.search(.meeting, query: "\"unbalanced")
            }
        }
    }
}

@Suite struct MeetingJournalFieldTests {
    /// Spec "Rename and undo".
    @Test func renameAndUndoRestoresTheTitleByteForByte() async throws {
        try await withMeetingStore { store in
            let original = "Caf\u{E9} \u{2615} sync"
            let id = try await startMeeting(store, title: original)
            let when = try meetingDate("2026-06-01T10:00:00Z")
            let set = try #require(try await store.renameMeeting(id: id, title: "Budget review", at: when))
            #expect(try await store.meeting(id: id)?.title == "Budget review")
            #expect(try await store.search(.meeting, query: "budget") == [id])
            #expect(try await store.search(.meeting, query: "sync").isEmpty)
            #expect(try await store.changeMessage(id: set) == "Renamed a meeting \"Budget review\"")
            #expect(try await store.renameMeeting(id: id, title: "Budget review", at: when) == nil)

            let undo = try await store.undoChangeSet(id: set, at: when.addingTimeInterval(1))
            #expect(undo.state == .undone)
            #expect(undo.keptFields.isEmpty)
            let title = try #require(try await store.meeting(id: id)?.title)
            #expect(Data(title.utf8) == Data(original.utf8))
            #expect(try await store.search(.meeting, query: "sync") == [id])
            #expect(try await store.search(.meeting, query: "budget").isEmpty)
            let recorded = try #require(undo.recordedChangeSetID)
            #expect(try await store.changeMessage(id: recorded) == "Undid a meeting change \"\(original)\"")
            let again = try await store.undoChangeSet(id: set, at: when.addingTimeInterval(2))
            #expect(again.state == .undone)
            #expect(again.recordedChangeSetID == nil)
        }
    }

    @Test func undoKeepsATitleThatMovedOn() async throws {
        try await withMeetingStore { store in
            let id = try await startMeeting(store, title: "One")
            let when = Date()
            let first = try #require(try await store.renameMeeting(id: id, title: "Two", at: when))
            _ = try await store.renameMeeting(id: id, title: "Three", at: when)
            let undo = try await store.undoChangeSet(id: first, at: when)
            #expect(undo.keptFields == ["title"])
            #expect(try await store.meeting(id: id)?.title == "Three")
        }
    }

    @Test func speakerLabelUndo() async throws {
        try await withMeetingStore { store in
            let id = try await startMeeting(store)
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
            let set = try #require(try await store.renameOthersSpeaker(id: id, label: "Priya", at: Date()))
            #expect(try await store.meeting(id: id)?.speakerOthers == "Priya")
            #expect(try await store.changeMessage(id: set) == "Renamed call audio in a meeting")
            _ = try await store.undoChangeSet(id: set, at: Date())
            #expect(try await store.meeting(id: id)?.speakerOthers == nil)
        }
    }

    @Test func inPersonUndo() async throws {
        try await withMeetingStore { store in
            let id = try await startMeeting(store, title: "Standup")
            try await store.insertLiveSegments(
                meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Hello")],
                onSpeakers: false)
            let set = try #require(try await store.setInPerson(id: id, true, at: Date()))
            #expect(try await store.meeting(id: id)?.inPerson == true)
            #expect(try await store.meetingSegments(id: id).map(\.taint) == [.mixed])
            #expect(try await store.changeMessage(id: set) == "Changed In person for a meeting \"Standup\"")
            _ = try await store.undoChangeSet(id: set, at: Date())
            #expect(try await store.meeting(id: id)?.inPerson == false)
            // Turning the flag off keeps the conservative label until the final pass labels it again.
            #expect(try await store.meetingSegments(id: id).map(\.taint) == [.mixed])
            let fields = try await store.withDatabase { db in
                try String.fetchAll(
                    db, sql: "SELECT DISTINCT object_kind FROM change_field WHERE object_id = ?", arguments: [id])
            }
            #expect(fields == ["meeting"])
        }
    }
}

@Suite struct MeetingTaintTests {
    /// Spec "Speakers mid-meeting": headphones until minute 5, speakers after.
    @Test func speakersMidMeeting() async throws {
        try await withMeetingStore { store in
            let id = try await startMeeting(store)
            // Live captions take the route they were heard on.
            try await store.insertLiveSegments(
                meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 60_000, endMs: 61_000, text: "a")],
                onSpeakers: false)
            try await store.insertLiveSegments(
                meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 360_000, endMs: 361_000, text: "b")],
                onSpeakers: true)
            #expect(try await store.meetingSegments(id: id).map(\.taint) == [.firstParty, .mixed])

            try await store.addSpan(
                meetingID: id, MeetingSpan(track: nil, startMs: 300_000, endMs: 600_000, reason: .speakers))
            let drafts = [
                MeetingSegmentDraft(startMs: 0, endMs: 60_000, text: "early"),
                MeetingSegmentDraft(startMs: 240_000, endMs: 299_000, text: "before"),
                MeetingSegmentDraft(startMs: 300_000, endMs: 320_000, text: "after"),
                MeetingSegmentDraft(startMs: 500_000, endMs: 520_000, text: "later"),
            ]
            try await store.replaceSegments(meetingID: id, track: .me, with: drafts, engine: "parakeetUltra", ms: 10)
            try await store.replaceSegments(
                meetingID: id, track: .others, with: drafts, engine: "parakeetUltra", ms: 10)
            let segments = try await store.meetingSegments(id: id)
            let me = segments.filter { $0.track == .me }
            #expect(me.map(\.taint) == [.firstParty, .firstParty, .mixed, .mixed])
            #expect(segments.filter { $0.track == .others }.allSatisfy { $0.taint == .mixed })
        }
    }

    @Test func inPersonMeSegmentsAreMixed() async throws {
        try await withMeetingStore { store in
            let id = try await startMeeting(store, inPerson: true)
            try await store.insertLiveSegments(
                meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 0, endMs: 1_000, text: "room")],
                onSpeakers: false)
            try await store.replaceSegments(
                meetingID: id, track: .me, with: [MeetingSegmentDraft(startMs: 0, endMs: 1_000, text: "Room.")],
                engine: "parakeetUltra", ms: 10)
            let segments = try await store.meetingSegments(id: id)
            #expect(segments.map(\.taint) == [.mixed])
            #expect(try await store.meeting(id: id)?.inPerson == true)
        }
    }
}

private func withMeetingStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

extension MeetingSegmentTests {
    @Test func blocksSurviveMigrationSplitMergeAndCompetingRevisions() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v13-notes-vault")
        try await old.open()
        let id = try await startMeeting(old)
        let original = MeetingSegmentDraft(startMs: 0, endMs: 800, text: "café time")
        try await old.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO transcript_segment (id, meeting_id, track, pass, start_ms, end_ms, text, taint)
                    VALUES (?, ?, 'me', 'live', ?, ?, ?, 'first-party')
                    """, arguments: [LocalStore.newID(), id, original.startMs, original.endMs, original.text])
        }
        let block = try #require(try await old.meetingSegments(id: id).first?.id)
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.transcriptBlockParts(meetingID: id, blockID: block) == [block])
        let split = [
            MeetingSegmentDraft(startMs: 0, endMs: 400, text: "café"),
            MeetingSegmentDraft(startMs: 400, endMs: 800, text: "time"),
        ]
        try await store.replaceSegments(meetingID: id, track: .me, with: split, engine: "test", ms: 1)
        let ids = try await store.meetingSegments(id: id).map(\.id)
        await store.close()
        let next = fixture.store()
        try await next.open()
        #expect(try await next.transcriptBlockParts(meetingID: id, blockID: block) == ids)
        async let first: Void = next.replaceSegments(meetingID: id, track: .me, with: [original], engine: "a", ms: 1)
        async let second: Void = next.replaceSegments(meetingID: id, track: .me, with: [original], engine: "b", ms: 2)
        _ = try await (first, second)
        let count = try await next.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transcript_block")
        }
        #expect(count == 4)
        let merged = try await next.meetingSegments(id: id).map(\.id)
        for anchor in ids + [block] {
            #expect(try await next.transcriptBlockParts(meetingID: id, blockID: anchor) == merged)
        }
        try await next.replaceSegments(meetingID: id, track: .me, with: [original, original], engine: "a", ms: 1)
        #expect(try await next.transcriptBlockParts(meetingID: id, blockID: block).isEmpty)
        let yes = MeetingSegmentDraft(startMs: 0, endMs: 800, text: "yes")
        let yesterday = MeetingSegmentDraft(startMs: 0, endMs: 800, text: "yesterday")
        try await next.replaceSegments(meetingID: id, track: .me, with: [yes], engine: "a", ms: 1)
        let yesID = try #require(try await next.meetingSegments(id: id).first?.id)
        try await next.replaceSegments(meetingID: id, track: .me, with: [yesterday], engine: "a", ms: 1)
        #expect(try await next.transcriptBlockParts(meetingID: id, blockID: yesID).isEmpty)
        await next.close()
    }
}
