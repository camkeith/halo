import Foundation
import GRDB
import Testing

@testable import HaloData

/// K5: every public API that writes a note body leaves the index current. Each case clears `indexed_at` first (where
/// the note already exists), calls the API, and expects `indexed_at` to equal the current version's time.
///
/// A change that adds a body-writing API adds a case to `BodyWrite` and runs this suite in its verify step
/// (tasks 7.3 `commitNotes`, 7.4 `restoreNoteVersion`, 7.5 `createNote` with `dailyDate` and `isTemplate`, 15.4 tag
/// writes through `commitNotes`).
@Suite struct IndexCoverageTests {
    enum BodyWrite: String, CaseIterable {
        case createNote
        case createDailyNote
        case createTemplate
        case insertNote
        case commitNote
        case markNoteAsOwn
        case undoChangeSet
        case undoTurn
        case restoreNote
        case commitNotes
        case restoreNoteVersion
        /// A library tag action (Remove Tag) as `NotesCoordinator` commits it: `TagEditor`'s body edit, one change
        /// set with the tag subject (D13).
        case tagAction
    }

    @Test(arguments: BodyWrite.allCases)
    func indexFollowsTheBodyWrite(_ api: BodyWrite) async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "Target", at: try storeInstant("2026-12-01T08:00:00Z"))
            let later = try storeInstant("2026-12-01T09:00:00Z")
            let note: String
            switch api {
            case .createNote:
                note = try await store.createNote(title: "N", body: "[[Target]]", at: later)
            case .createDailyNote:
                note = try await store.createNote(title: "N", body: "[[Target]]", dailyDate: "2026-12-01", at: later)
            case .createTemplate:
                note = try await store.createNote(title: "N", body: "[[Target]]", isTemplate: true, at: later)
            case .insertNote:
                note = try await store.insertNote(title: "N", body: "[[Target]]", createdAt: later)
            case .commitNote:
                note = try await existing(store)
                try await clearIndexed(store, note)
                try await store.commitNote(id: note, title: "N", body: "two [[Target]]", author: .owner, at: later)
            case .markNoteAsOwn:
                note = try await store.createNote(
                    title: "N", body: "[[Target]]", runs: [TaintRun(start: 0, end: 10, label: .thirdParty)],
                    at: try storeInstant("2026-12-01T08:30:00Z"))
                try await clearIndexed(store, note)
                try await store.markNoteAsOwn(id: note, start: 0, end: 10, at: later)
            case .undoChangeSet:
                note = try await existing(store)
                let set = try await store.commitNote(
                    id: note, title: "N", body: "two [[Target]]", author: .owner,
                    at: try storeInstant("2026-12-01T08:45:00Z"))
                try await clearIndexed(store, note)
                _ = try await store.undoChangeSet(id: set, at: later)
            case .undoTurn:
                note = try await existing(store)
                try await store.commitNote(
                    id: note, title: "N", body: "agent [[Target]]", author: .agent, turnID: "turn-1",
                    at: try storeInstant("2026-12-01T08:45:00Z"))
                try await clearIndexed(store, note)
                _ = try await store.undoTurn(id: "turn-1", at: later)
            case .commitNotes:
                note = try await existing(store)
                try await clearIndexed(store, note)
                let edit = NoteEdit(
                    id: note, expectedVersionID: try await store.noteVersionID(id: note), title: "N",
                    body: "two [[Target]]")
                try await store.commitNotes(
                    [edit], messageKey: "linked-mention", refs: .note(id: note), author: .owner, at: later)
            case .restoreNoteVersion:
                note = try await existing(store)
                let first = try #require(try await store.noteVersions(id: note).first)
                try await store.commitNote(
                    id: note, title: "N", body: "two", author: .owner, at: try storeInstant("2026-12-01T08:45:00Z"))
                try await clearIndexed(store, note)
                try await store.restoreNoteVersion(id: note, versionID: first.versionID, at: later)
            case .tagAction:
                note = try await store.createNote(
                    title: "N", body: "please #review [[Target]]", at: try storeInstant("2026-12-01T08:30:00Z"))
                #expect(try await store.noteTagPaths(id: note) == ["review"])
                try await clearIndexed(store, note)
                let edit = NoteEdit(
                    id: note, expectedVersionID: try await store.noteVersionID(id: note), title: "N",
                    body: "please review [[Target]]")
                let set = try await store.commitNotes(
                    [edit], messageKey: "untagged-notes", refs: .tag(path: "review", count: 1), author: .owner,
                    at: later)
                #expect(try await store.noteTagPaths(id: note).isEmpty)
                #expect(try await store.tags().isEmpty)
                // Messages name tags by their live rows; no note uses `review` any more, so its row is gone.
                #expect(try await store.changeMessage(id: set) == "Removed a tag from 1 note")
            case .restoreNote:
                note = try await existing(store)
                try await store.trashNote(id: note, at: try storeInstant("2026-12-01T08:45:00Z"))
                try await clearIndexed(store, note)
                try await store.restoreNote(id: note, at: later)
            }
            let stamps = try await indexStamps(store, noteID: note)
            #expect(stamps.indexedAt != nil)
            #expect(stamps.indexedAt == stamps.versionAt)
            #expect(try await store.notesNeedingIndex(limit: 10).contains(note) == false)
        }
    }
}

private func existing(_ store: LocalStore) async throws -> String {
    try await store.createNote(title: "N", body: "one [[Target]]", at: try storeInstant("2026-12-01T08:30:00Z"))
}

private func clearIndexed(_ store: LocalStore, _ note: String) async throws {
    try await store.withWrite { db in
        try db.execute(sql: "UPDATE note SET indexed_at = NULL WHERE id = ?", arguments: [note])
    }
    #expect(try await indexStamps(store, noteID: note).indexedAt == nil)
}
