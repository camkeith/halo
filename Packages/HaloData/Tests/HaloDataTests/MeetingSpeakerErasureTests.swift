import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// A name typed for a meeting speaker leaves no trace once the meeting is gone for good, or once the person it was
/// linked to is forgotten (add-meeting-speakers task 1.7). The link itself is slice 2's; here it is written the way
/// `linkMeetingSpeaker` will write it: one set that clears the typed name and records the person's id.
@Suite struct MeetingSpeakerErasureTests {
    enum Ending: CaseIterable { case deleteNow, trashThenThirtyDays }

    @Test(arguments: Ending.allCases)
    func aPurgedMeetingLeavesNoSpeakerName(_ ending: Ending) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let token = "halospeaker\(UUID().uuidString.prefix(8).lowercased())"
        let start = try meetingDate("2026-04-01T09:00:00Z")
        let id = try await finishedMeeting(store, at: start, state: .processing)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Hi", speaker: 0)],
            engine: "ultra", ms: 1)
        try await store.setMeetingState(id: id, .done)
        let speaker = try #require(try await store.meetingSpeakers(id: id).first).id
        let set = try #require(try await store.nameMeetingSpeakers(meetingID: id, names: [speaker: token], at: start))
        #expect(contains(Data(token.utf8), in: try await decryptedPages(store)))

        switch ending {
        case .deleteNow:
            try await store.deleteMeetingNow(id: id)
        case .trashThenThirtyDays:
            try await store.trashMeeting(id: id, at: start)
            try await store.runRetention(at: start.addingTimeInterval(30 * 86_400))
        }
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meeting(id: id) == nil)
        #expect(try await textHit(reopened, token: token) == nil)
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(reopened)))
        #expect(try await reopened.undoChangeSet(set).state == .tombstone)
        await reopened.close()
    }

    enum Erasing: CaseIterable { case forget, deleteNow, thirtyDays }

    @Test(arguments: Erasing.allCases, [false, true])
    func forgettingThePersonTakesTheTypedName(_ erasing: Erasing, unlinkedAgain: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let token = "Quillspeaker"
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon \(token)", at: f.start)
        let entity = String(person.identity.id.dropFirst("entity:".count))
        let meeting = try await startMeeting(store, at: f.start)
        try await store.setMeetingState(id: meeting, .processing)
        try await store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "Hello there", speaker: 0)], engine: "ultra",
            ms: 1)
        try await store.markFinalDone(id: meeting)
        let speaker = try #require(try await store.meetingSpeakers(id: meeting).first).id
        try await store.nameMeetingSpeakers(meetingID: meeting, names: [speaker: token], at: f.start)
        try await link(store, speaker: speaker, meeting: meeting, from: (token, nil), to: (nil, entity))
        #expect(try await store.meetingSpeakers(id: meeting).first?.personName == "Jon \(token)")
        if unlinkedAgain {
            try await link(store, speaker: speaker, meeting: meeting, from: (nil, entity), to: (nil, nil))
        }

        let now = try #require(try await store.ownerGraphIdentity(id: person.identity.id))
        switch erasing {
        case .forget:
            try await store.forgetGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
        case .deleteNow:
            let hidden = try await store.trashGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
            try await store.deleteGraphIdentityNow(id: now.id, expectedRevision: hidden.identity.revision)
        case .thirtyDays:
            _ = try await store.trashGraphIdentity(id: now.id, expectedRevision: now.revision, at: f.start)
            try await store.runRetention(at: f.start.addingTimeInterval(31 * 86_400))
        }

        let label = "\(erasing) unlinkedAgain=\(unlinkedAgain)"
        #expect(try await f.leftover(token) == nil, "\(label)")
        #expect(try await f.leftover(entity) == nil, "\(label)")
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(store)), "\(label)")
        // The speaker and its line stay; only the name and the link went.
        let kept = try #require(try await store.meetingSpeakers(id: meeting).first)
        #expect(kept.id == speaker && kept.name == nil && kept.personID == nil, "\(label)")
        #expect(try await store.meetingSegments(id: meeting).map(\.speakerID) == [speaker], "\(label)")
    }

    /// One set as slice 2's `linkMeetingSpeaker` writes it: the name and the person's id, before and after.
    private func link(
        _ store: LocalStore, speaker: String, meeting: String, from: (String?, String?), to: (String?, String?)
    ) async throws {
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE meeting_speaker SET name = ?, person_id = ?, named_by = 'owner' WHERE id = ?",
                arguments: [to.0, to.1, speaker])
            let set = LocalStore.newID()
            try db.execute(
                sql: """
                    INSERT INTO change_set(id,seq,created_at,author,turn_id,message_key,message_refs,undo_state,pin_until)
                    VALUES (?,(SELECT COALESCE(MAX(seq),0)+1 FROM change_set),?,'owner',NULL,'meeting.linkSpeaker',?,
                      'available',NULL)
                    """,
                arguments: [
                    set, StoreTime.string(from: Date()), "[{\"kind\":\"meeting\",\"id\":\"\(meeting)\"}]",
                ])
            for (field, before, after) in [("name", from.0, to.0), ("person", from.1, to.1)] {
                try db.execute(
                    sql: """
                        INSERT INTO change_field(
                          id,change_set_id,object_kind,object_id,field_name,before_value,after_value
                        ) VALUES (?,?,'meetingSpeaker',?,?,?,?)
                        """, arguments: [LocalStore.newID(), set, speaker, field, before, after])
            }
        }
    }
}
