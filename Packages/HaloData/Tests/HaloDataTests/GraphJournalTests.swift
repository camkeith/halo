import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Saying who a meeting's speaker is (add-knowledge-graph 3.4, row 16c): one journaled link between two rows the owner
/// can see, and nothing about a voice.
@Suite struct GraphJournalTests {
    private struct Setup {
        let f: GraphNameFixture
        let jon: GraphOwnerIdentity
        let meeting: String
        let speaker: String
        var store: LocalStore { f.store }

        init() async throws {
            f = try await GraphNameFixture()
            jon = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: f.start).identity
            meeting = try await startMeeting(f.store, at: f.start)
            try await f.store.setMeetingState(id: meeting, .processing)
            try await f.store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [
                    MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Hello there", speaker: 0),
                    MeetingSegmentDraft(startMs: 1_000, endMs: 1_900, text: "Hello back", speaker: 1),
                ], engine: "ultra", ms: 1)
            try await f.store.markFinalDone(id: meeting)
            speaker = try #require(try await f.store.meetingSpeakers(id: meeting).first).id
        }

        func label() async throws -> MeetingSpeakerLabel {
            try #require(try await store.meetingSpeakerLabel(id: speaker))
        }

        /// The name the transcript would show.
        func shown() async throws -> (typed: String?, person: String?) {
            let record = try #require(try await store.meetingSpeakers(id: meeting).first { $0.id == speaker })
            return (record.name, record.personName)
        }

        /// Rows in every table.
        func counts() async throws -> [String: Int] {
            try await store.withDatabase { db in
                var counts: [String: Int] = [:]
                for table in try String.fetchAll(
                    db, sql: "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
                {
                    counts[table] = try Int.fetchOne(db, sql: "SELECT count(*) FROM \"\(table)\"")
                }
                return counts
            }
        }
    }

    @Test func aConfirmedPersonIsBoundAndUndoReturnsTheTypedName() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.nameMeetingSpeakers(meetingID: s.meeting, names: [s.speaker: "Jonny"], at: s.f.start)
        guard case .confirmed(let person) = try await s.store.confirmedPerson(name: "jon reed") else {
            Issue.record("one Jon Reed is confirmed")
            return
        }
        let before = try await s.counts()
        let set = try await s.store.bindIdentity(s.label(), to: person, at: s.f.start)
        #expect(try await s.shown() == (nil, "Jon Reed"))
        // One edit of two fields. No row about a voice, a recording, a mention or a relation.
        let after = try await s.counts()
        #expect(
            after.filter { before[$0.key] != $0.value } == [
                "change_set": (before["change_set"] ?? 0) + 1, "change_field": (before["change_field"] ?? 0) + 2,
            ])
        let undone = try await s.store.undoChangeSet(id: set, at: s.f.start)
        #expect(undone.state == .undone && undone.keptFields.isEmpty)
        #expect(try await s.shown() == ("Jonny", nil))
        _ = try await s.store.undoChangeSet(id: #require(undone.recordedChangeSetID), at: s.f.start)
        #expect(try await s.shown() == (nil, "Jon Reed"))
    }

    @Test func anAmbiguousOrUnknownPersonCannotBeBound() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        #expect(try await s.store.confirmedPerson(name: "Jon") == .unavailable)
        #expect(try await s.store.confirmedPerson(name: "Cameron Park") == .unavailable)
        _ = try await s.store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: s.f.start)
        #expect(try await s.store.confirmedPerson(name: "Jon Reed") == .ambiguous)
        // Only a confirmed record is a value to bind, and it is checked again at the write.
        let company = try await s.store.createGraphIdentity(kind: .company, displayName: "Oak", at: s.f.start).identity
        await #expect(throws: StoreError.conflict) {
            try await s.store.bindIdentity(s.label(), to: company, at: s.f.start)
        }
        let renamed = try #require(
            try await s.store.renameGraphIdentity(
                id: s.jon.id, expectedRevision: s.jon.revision, to: "Jon Hale", at: s.f.start))
        await #expect(throws: StoreError.conflict) {
            try await s.store.bindIdentity(s.label(), to: s.jon, at: s.f.start)
        }
        _ = try await s.store.trashGraphIdentity(
            id: s.jon.id, expectedRevision: renamed.identity.revision, at: s.f.start)
        await #expect(throws: StoreError.conflict) {
            try await s.store.bindIdentity(s.label(), to: renamed.identity, at: s.f.start)
        }
        #expect(try await s.shown() == (nil, nil))
    }

    /// The label is what the owner looked at. A name typed since, another link, or the owner's own mark wins.
    @Test func aSpeakerThatChangedIsNotBound() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let stale = try await s.label()
        try await s.store.nameMeetingSpeakers(meetingID: s.meeting, names: [s.speaker: "Cam"], at: s.f.start)
        await #expect(throws: StoreError.conflict) {
            try await s.store.bindIdentity(stale, to: s.jon, at: s.f.start)
        }
        #expect(try await s.shown() == ("Cam", nil))
        _ = try await s.store.bindIdentity(s.label(), to: s.jon, at: s.f.start)
        let cameron = try await s.store.createGraphIdentity(
            kind: .person, displayName: "Cameron Park", at: s.f.start
        ).identity
        for person in [s.jon, cameron] {
            await #expect(throws: StoreError.conflict) {
                try await s.store.bindIdentity(s.label(), to: person, at: s.f.start)
            }
        }
        #expect(try await s.shown() == (nil, "Jon Reed"))
        let other = try #require(try await s.store.meetingSpeakers(id: s.meeting).last).id
        try await s.store.withWrite { db in
            try db.execute(sql: "UPDATE meeting_speaker SET is_owner=1 WHERE id=?", arguments: [other])
        }
        let mine = try #require(try await s.store.meetingSpeakerLabel(id: other))
        await #expect(throws: StoreError.conflict) {
            try await s.store.bindIdentity(mine, to: cameron, at: s.f.start)
        }
        let kept = try await s.label()
        _ = try await s.store.trashMeeting(id: s.meeting, at: s.f.start)
        #expect(try await s.store.meetingSpeakerLabel(id: s.speaker) == nil)
        await #expect(throws: StoreError.conflict) {
            try await s.store.bindIdentity(kept, to: s.jon, at: s.f.start)
        }
    }

    /// A name typed after the link was taken off elsewhere stays: Undo returns both fields or neither.
    @Test func undoKeepsWhatTheOwnerWroteSince() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.nameMeetingSpeakers(meetingID: s.meeting, names: [s.speaker: "Jonny"], at: s.f.start)
        let set = try await s.store.bindIdentity(s.label(), to: s.jon, at: s.f.start)
        // Another window undoes it, then types a new name.
        let first = try #require(try await s.store.undoChangeSet(id: set, at: s.f.start).recordedChangeSetID)
        try await s.store.nameMeetingSpeakers(meetingID: s.meeting, names: [s.speaker: "Cam"], at: s.f.start)
        #expect(try await s.store.undoChangeSet(id: first, at: s.f.start).keptFields == [s.speaker])
        #expect(try await s.shown() == ("Cam", nil))
    }

    @Test(arguments: [false, true]) func forgettingThePersonClearsTheLinkAndItsHistory(undone: Bool) async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.nameMeetingSpeakers(meetingID: s.meeting, names: [s.speaker: "Quillfeather"], at: s.f.start)
        let set = try await s.store.bindIdentity(s.label(), to: s.jon, at: s.f.start)
        var sets = [set]
        if undone {
            sets.append(try #require(try await s.store.undoChangeSet(id: set, at: s.f.start).recordedChangeSetID))
        }
        try await s.store.forgetGraphIdentity(id: s.jon.id, expectedRevision: s.jon.revision, at: s.f.start)
        for set in sets { #expect(try await s.store.undoChangeSet(id: set, at: s.f.start).state == .tombstone) }
        #expect(try await s.shown().person == nil)
        #expect(try await s.f.leftover(String(s.jon.id.dropFirst("entity:".count))) == nil)
        // The transcript stays, with its speaker.
        #expect(try await s.store.meetingSegments(id: s.meeting).count == 2)
        #expect(try await s.store.meetingSpeakerLabel(id: s.speaker) != nil)
    }
}
