import Foundation
import Testing

@testable import HaloData

@Suite struct RetentionTests {
    @Test func dictationExpiresAtThirtyDays() async throws {
        let removed = try await retained(created: "2026-01-01T00:00:00Z", at: "2026-01-31T00:00:00Z")
        #expect(removed.text == nil)
        #expect(removed.recordings == 0)
        #expect(removed.audioExists == false)
        #expect(removed.fts == 0)
        let kept = try await retained(created: "2026-01-01T00:00:00Z", at: "2026-01-30T23:59:59Z")
        #expect(kept.text == "expire-me")
        #expect(kept.recordings == 1)
        #expect(kept.audioExists == true)
        #expect(kept.fts == 1)
    }

    @Test func meetingAudioExpiresAndTheTextStays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        let meeting = try await store.insertMeeting(title: "stand up", createdAt: created)
        let recording = try await store.writeRecording(
            subject: .meeting, subjectID: meeting, samples: [0.5], createdAt: created)
        let instant = try #require(StoreTime.date(from: "2026-01-31T00:00:00Z"))
        try await store.runRetention(at: instant)
        #expect(try await store.meetingTitle(id: meeting) == "stand up")
        #expect(try await store.search(.meeting, query: "stand") == [meeting])
        #expect(try await store.recordingCount(subject: .meeting, subjectID: meeting) == 0)
        #expect(
            !FileManager.default.fileExists(atPath: fixture.root.appending(path: "Audio/\(recording).haloaudio").path))
    }

    @Test func aNoteIsKept() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try #require(StoreTime.date(from: "2025-01-01T00:00:00Z"))
        let note = try await store.insertNote(title: "old", body: "still here", createdAt: created)
        let instant = try #require(StoreTime.date(from: "2026-06-01T00:00:00Z"))
        try await store.runRetention(at: instant)
        #expect(try await store.noteBody(id: note) == "still here")
    }

    @Test func aDeletedFolderNameExpiresAtThirtyDays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let deleted = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        let created = try await store.createFolder(name: "FirstFolderToken", parentID: nil, at: deleted)
        let folder = try #require(try await store.folders().first).id
        let renamed = try await store.renameFolder(id: folder, name: "SecondFolderToken", at: deleted)
        let deletion = try await store.deleteFolder(id: folder, at: deleted)

        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-30T23:59:59Z")))
        #expect(try await undoState(store, id: deletion) == "available")
        #expect(try await storedValues(store, objectID: folder).contains("SecondFolderToken"))

        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-31T00:00:00Z")))
        for set in [created, renamed, deletion] {
            #expect(try await undoState(store, id: set) == "expired")
        }
        #expect(try await storedValues(store, objectID: folder).isEmpty)
        let undo = try await store.undoChangeSet(
            id: deletion, at: try #require(StoreTime.date(from: "2026-01-31T00:00:01Z")))
        #expect(undo.state == .expired)
        #expect(try await store.folders().isEmpty)
    }

    @Test func aDeletedTagPathExpiresAtThirtyDays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let deleted = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        let note = try await store.insertNote(title: nil, body: "b", createdAt: deleted)
        try await store.tagNotes(ids: [note], path: "tagtoken", at: deleted)
        let tag = try #require(try await store.tags().first).id
        let deletion = try await store.deleteTag(id: tag, at: deleted)
        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-31T00:00:00Z")))
        #expect(try await undoState(store, id: deletion) == "expired")
        #expect(try await storedValues(store, objectID: tag).isEmpty)
    }

    @Test func aFolderBroughtBackKeepsItsName() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let deleted = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
        try await store.createFolder(name: "Kept", parentID: nil, at: deleted)
        let folder = try #require(try await store.folders().first).id
        let deletion = try await store.deleteFolder(id: folder, at: deleted)
        _ = try await store.undoChangeSet(id: deletion, at: deleted)
        try await store.runRetention(at: try #require(StoreTime.date(from: "2026-03-01T00:00:00Z")))
        #expect(try await storedValues(store, objectID: folder).contains("Kept"))
        #expect(try await store.folders().map(\.name) == ["Kept"])
    }
}

private func undoState(_ store: LocalStore, id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [id])
    }
}

/// Every non-null before or after value the journal holds for one object.
private func storedValues(_ store: LocalStore, objectID: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: """
                SELECT before_value FROM change_field WHERE object_id = ? AND before_value IS NOT NULL
                UNION ALL
                SELECT after_value FROM change_field WHERE object_id = ? AND after_value IS NOT NULL
                """,
            arguments: [objectID, objectID])
    }
}

private struct Retained {
    var text: String?
    var recordings: Int
    var audioExists: Bool
    var fts: Int
}

private func retained(created: String, at instant: String) async throws -> Retained {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    let createdAt = try #require(StoreTime.date(from: created))
    let id = try await store.insertDictation(
        rawText: "expire-me", cleanedText: nil, bundleID: nil, createdAt: createdAt)
    let recording = try await store.writeRecording(
        subject: .dictation, subjectID: id, samples: [0.1], createdAt: createdAt)
    let when = try #require(StoreTime.date(from: instant))
    try await store.runRetention(at: when)
    let fts = try await store.withDatabase { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM dictation_fts WHERE dictation_fts MATCH ?",
            arguments: ["expire"]
        ) ?? 0
    }
    let audio = fixture.root.appending(path: "Audio/\(recording).haloaudio")
    return Retained(
        text: try await store.dictationRawText(id: id),
        recordings: try await store.recordingCount(subject: .dictation, subjectID: id),
        audioExists: FileManager.default.fileExists(atPath: audio.path),
        fts: fts
    )
}
