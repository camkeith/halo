import CryptoKit
import Foundation
import GRDB
import Testing

@testable import HaloData

/// add-trash-everywhere: dictations go to Trash through the change journal, keep their encrypted audio there, and are
/// crypto-shredded by Delete Now, Empty Trash, the 30-day purge or their own retention window.
@Suite struct DictationTrashTests {
    private static let day: TimeInterval = 86_400

    /// A transcribed dictation with one second and a half of journaled audio. Returns its id and recording id.
    private func dictation(_ store: LocalStore, _ words: String, at date: Date = Date()) async throws
        -> (id: String, recording: String)
    {
        let uuid = UUID()
        try await beginJournal(store, id: uuid, at: date)
        try await appendInChunks(store, id: uuid, samples: sineSamples(24_000))
        try await store.finishDictationJournal(id: uuid, text: textFields(words))
        let id = LocalStore.key(uuid)
        let recording = try #require(try await store.dictation(id: id)?.recordingID)
        return (id, recording)
    }

    private func audioURL(_ fixture: StoreFixture, _ recording: String) -> URL {
        fixture.root.appending(path: "Audio/\(recording).haloaudio")
    }

    private func date(_ text: String) throws -> Date { try #require(StoreTime.date(from: text)) }

    @Test func trashHidesTheDictationAndKeepsItsAudio() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let kept = try await dictation(store, "kept words")
        let gone = try await dictation(store, "marmalade sunrise\nsecond line")

        let result = try #require(try await store.trashDictations(ids: [gone.id], at: Date()))
        #expect(result.count == 1)
        #expect(try await store.dictationSummaries(before: nil, limit: 10).map(\.id) == [kept.id])
        #expect(try await store.dictationSummary(id: gone.id) == nil)
        #expect(try await store.libraryRows(.dictation).map(\.id) == [kept.id])
        #expect(try await store.search(.dictation, query: "marmalade").isEmpty)
        let found = try await store.searchLibrary(
            SearchQuery.parse("marmalade", visibleKinds: [.dictation]), kinds: [.dictation], calendar: .current)
        #expect(found.groups.isEmpty)
        let rows = try await store.trashRows()
        #expect(rows.map(\.id) == [gone.id])
        #expect(rows.first?.kind == .dictation)
        #expect(rows.first?.title == "marmalade sunrise")
        #expect(FileManager.default.fileExists(atPath: audioURL(fixture, gone.recording).path))
        #expect(try await store.readSamples(recordingID: gone.recording).count == 24_000)
        #expect(try await store.changeMessage(id: result.changeSetID) == "Moved a dictation to Trash")
        // Already in Trash: nothing changes and no second set is written.
        #expect(try await store.trashDictations(ids: [gone.id], at: Date()) == nil)
    }

    @Test func undoAndRedoMoveToTrash() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let item = try await dictation(store, "undo me")
        let trashed = try #require(try await store.trashDictations(ids: [item.id], at: Date()))

        let undo = try await store.undoChangeSet(id: trashed.changeSetID, at: Date())
        #expect(undo.state == .undone)
        #expect(undo.keptFields.isEmpty)
        #expect(try await store.dictationSummary(id: item.id) != nil)
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.search(.dictation, query: "undo") == [item.id])

        let redo = try await store.undoChangeSet(id: try #require(undo.recordedChangeSetID), at: Date())
        #expect(redo.state == .undone)
        #expect(try await store.dictationSummary(id: item.id) == nil)
        #expect(try await store.trashRows().map(\.id) == [item.id])
    }

    @Test func putBackIsJournaledAndUndoable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await dictation(store, "first")
        let second = try await dictation(store, "second")
        let trashed = try #require(try await store.trashDictations(ids: [first.id, second.id], at: Date()))
        #expect(trashed.count == 2)
        #expect(try await store.changeMessage(id: trashed.changeSetID) == "Moved 2 dictations to Trash")

        let restored = try #require(try await store.restoreDictations(ids: [first.id, second.id], at: Date()))
        #expect(restored.count == 2)
        #expect(try await store.changeMessage(id: restored.changeSetID) == "Put back 2 dictations")
        #expect(Set(try await store.dictationSummaries(before: nil, limit: 10).map(\.id)) == [first.id, second.id])
        #expect(try await store.readSamples(recordingID: first.recording).count == 24_000)
        #expect(try await store.restoreDictations(ids: [first.id], at: Date()) == nil)

        // Undo of the earlier Move to Trash now keeps the newer value instead of writing over it.
        let stale = try await store.undoChangeSet(id: trashed.changeSetID, at: Date())
        #expect(stale.keptFields == ["trashed_at"])

        let undo = try await store.undoChangeSet(id: restored.changeSetID, at: Date())
        #expect(undo.state == .undone)
        #expect(Set(try await store.trashRows().map(\.id)) == [first.id, second.id])
    }

    @Test func aRecordingDictationIsNeverTrashed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let live = UUID()
        try await beginJournal(store, id: live)
        try await appendInChunks(store, id: live, samples: sineSamples(4_000))
        #expect(try await store.trashDictations(ids: [LocalStore.key(live)], at: Date()) == nil)
        #expect(try await store.trashAllDictations(at: Date()) == nil)
        let sets = try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") }
        #expect(sets == 0)
    }

    @Test func deleteNowCryptoShredsAndTombstonesTheUndo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let kept = try await dictation(store, "kept")
        let item = try await dictation(store, "quince lantern")
        let source = audioURL(fixture, item.recording)
        let copy = fixture.support.appending(path: "trash-copy.haloaudio")
        try FileManager.default.copyItem(at: source, to: copy)
        let trashed = try #require(try await store.trashDictations(ids: [item.id], at: Date()))
        // Not in Trash: Delete Now leaves it alone.
        #expect(try await store.deleteTrashedItem(id: kept.id, kind: .dictation) == false)

        #expect(try await store.deleteTrashedItem(id: item.id, kind: .dictation))
        let counts = try await store.walTruncateCounts()
        #expect(counts.walFrameCount == 0)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try await store.dictation(id: item.id) == nil)
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.search(.dictation, query: "quince").isEmpty)
        let audioKey = try #require(await fixture.keys.audioKey())
        let wrapped = try await store.withDatabase { db in
            try Data.fetchAll(db, sql: "SELECT wrapped_file_key FROM recording")
        }
        #expect(wrapped.count == 1)
        for blob in wrapped {
            let key = try unwrapFileKey(blob, audioKey: audioKey)
            #expect(throws: (any Error).self) { try AudioFile.readSamples(from: copy, fileKey: key) }
        }
        let undo = try await store.undoChangeSet(id: trashed.changeSetID, at: Date())
        #expect(undo.state == .tombstone)
        let leftover = try await store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM change_field
                    WHERE object_kind = 'dictation' AND (before_value IS NOT NULL OR after_value IS NOT NULL)
                    """)
        }
        #expect(leftover == 0)
        #expect(try await store.deleteTrashedItem(id: item.id, kind: .dictation) == false)
        #expect(try await store.dictationSummary(id: kept.id) != nil)
    }

    @Test func emptyTrashErasesNotesAndDictations() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let kept = try await dictation(store, "stays")
        let gone = try await dictation(store, "goes")
        let note = try await store.insertNote(title: "Old", body: "body", createdAt: Date())
        try await store.trashNote(id: note, at: Date())
        try await store.trashDictations(ids: [gone.id], at: Date())
        #expect(Set(try await store.trashRows().map(\.kind)) == [.note, .dictation])

        try await store.emptyTrash()
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.dictation(id: gone.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: audioURL(fixture, gone.recording).path))
        #expect(FileManager.default.fileExists(atPath: audioURL(fixture, kept.recording).path))
        #expect(try await store.noteBody(id: note) == nil)
    }

    /// The purge on the store clock: 30 days after Move to Trash, whatever the dictation's own window.
    @Test func trashIsPurgedAfterThirtyDays() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try date("2026-01-01T00:00:00Z")
        let item = try await dictation(store, "purge me", at: created)
        // Forever: only the Trash purge can erase it.
        try await store.applyDictationRetention(
            keepSeconds: nil, audioSeconds: nil, untilTranscribed: false, at: created)
        let trashedAt = try date("2026-03-01T12:00:00Z")
        try await store.trashDictations(ids: [item.id], at: trashedAt)
        let row = try #require(try await store.trashRows().first)
        #expect(row.eraseAt == trashedAt.addingTimeInterval(30 * Self.day))

        try await store.runRetention(at: trashedAt.addingTimeInterval(30 * Self.day - 1))
        #expect(try await store.trashRows().map(\.id) == [item.id])
        #expect(FileManager.default.fileExists(atPath: audioURL(fixture, item.recording).path))

        try await store.runRetention(at: trashedAt.addingTimeInterval(30 * Self.day))
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.dictation(id: item.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: audioURL(fixture, item.recording).path))
        #expect(try await store.recordingCount(subject: .dictation, subjectID: item.id) == 0)
    }

    /// Retention expiry skips Trash: the dictation's own window still ends it, and Trash says the earlier date.
    @Test func itsOwnWindowStillEndsItInTrash() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try date("2026-01-01T00:00:00Z")
        let item = try await dictation(store, "expires in trash", at: created)
        try await store.trashDictations(ids: [item.id], at: try date("2026-01-30T00:00:00Z"))
        #expect(try await store.trashRows().first?.eraseAt == (try date("2026-01-31T00:00:00Z")))

        try await store.runRetention(at: try date("2026-01-31T00:00:00Z"))
        #expect(try await store.trashRows().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: audioURL(fixture, item.recording).path))
    }

    @Test func theAudioWindowAppliesInTrash() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let created = try date("2026-01-01T00:00:00Z")
        let item = try await dictation(store, "audio window", at: created)
        try await store.applyDictationRetention(
            keepSeconds: 30 * Self.day, audioSeconds: Self.day, untilTranscribed: false, at: created)
        try await store.trashDictations(ids: [item.id], at: created.addingTimeInterval(3600))

        try await store.runRetention(at: try date("2026-01-02T00:00:00Z"))
        #expect(try await store.trashRows().map(\.id) == [item.id])
        #expect(try await store.recordingCount(subject: .dictation, subjectID: item.id) == 0)
        #expect(!FileManager.default.fileExists(atPath: audioURL(fixture, item.recording).path))
        // Put Back returns the text the window kept.
        try await store.restoreDictations(ids: [item.id], at: try date("2026-01-02T00:00:00Z"))
        #expect(try await store.dictation(id: item.id)?.shownText == "audio window")
    }

    @Test func aTrashedRecoveredDictationIsNotTranscribed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let item = try await dictation(store, "recovered")
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    UPDATE dictation SET state = 'untranscribed', recovered = 1, raw_text = '', cleaned_text = NULL
                    WHERE id = ?
                    """,
                arguments: [item.id])
        }
        #expect(try await store.recoveredDictationIDs() == [item.id])
        try await store.trashDictations(ids: [item.id], at: Date())
        #expect(try await store.recoveredDictationIDs().isEmpty)
        // Before it is transcribed its Trash title is empty; the window words it.
        #expect(try await store.trashRows().first?.title.isEmpty == true)
    }

    @Test func trashAllAndEraseAll() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await dictation(store, "one")
        let second = try await dictation(store, "two")
        let note = try await store.insertNote(title: "Kept", body: "note", createdAt: Date())

        let all = try #require(try await store.trashAllDictations(at: Date()))
        #expect(all.count == 2)
        #expect(try await store.dictationSummaries(before: nil, limit: 10).isEmpty)
        #expect(try await store.trashAllDictations(at: Date()) == nil)
        _ = try await store.undoChangeSet(id: all.changeSetID, at: Date())
        #expect(try await store.dictationSummaries(before: nil, limit: 10).count == 2)

        try await store.trashDictations(ids: [first.id], at: Date())
        try await store.deleteAllDictations()
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.dictation(id: second.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: audioURL(fixture, first.recording).path))
        #expect(try await store.noteBody(id: note) == "note")
    }
}
