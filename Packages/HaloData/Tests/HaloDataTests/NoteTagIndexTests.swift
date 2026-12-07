import Foundation
import GRDB
import Testing

@testable import HaloData

/// add-notes-editor D13: a note's tags are its front matter `tags` plus its body `#tags`, and `note_tag` follows
/// every body write; `createNote` files a note into a folder.
@Suite struct NoteTagIndexTests {
    @Test func bodyAndFrontMatterTagsFollowCommitUndoAndCommit() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(
                title: "Plan", body: "Start #draft", at: try storeInstant("2026-12-01T10:00:00Z"))
            #expect(try await tagPaths(store, note) == ["draft"])

            let first = try await store.commitNote(
                id: note, title: "Plan", body: "---\ntags: project/halo, Review\n---\nStart #draft and #draft",
                author: .owner, at: try storeInstant("2026-12-01T10:01:00Z"))
            #expect(try await tagPaths(store, note) == ["draft", "project/halo", "Review"])

            _ = try await store.undoChangeSet(id: first, at: try storeInstant("2026-12-01T10:02:00Z"))
            #expect(try await tagPaths(store, note) == ["draft"])

            _ = try await store.commitNote(
                id: note, title: "Plan", body: "Now #review only, not [[Plan#draft]] or #123",
                author: .owner, at: try storeInstant("2026-12-01T10:03:00Z"))
            // `#123` is all digits, which Obsidian does not treat as a tag. The undo pruned `Review`.
            #expect(try await tagPaths(store, note) == ["review"])
            #expect(try await store.tags().map(\.path) == ["review"])
        }
    }

    @Test func aTagNoNoteUsesIsPruned() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            let first = try await store.createNote(title: "One", body: "#shared #solo", at: when)
            let second = try await store.createNote(title: "Two", body: "#shared", at: when)
            #expect(try await store.tags().map(\.path) == ["shared", "solo"])

            try await store.commitNote(id: first, title: "One", body: "no tags", author: .owner, at: when)
            #expect(try await store.tags().map(\.path) == ["shared"])

            // A trashed note keeps its tags; a purged one does not.
            try await store.trashNote(id: second, at: when)
            #expect(try await store.tags().map(\.path) == ["shared"])
            try await store.deleteNoteNow(id: second)
            #expect(try await store.tags().isEmpty)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM note_tag") == 0)
        }
    }

    @Test func createNoteWithAFolderFilesTheNoteThere() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-01T10:00:00Z")
            try await store.createFolder(name: "Clients", parentID: nil, at: when)
            let folder = try #require(try await store.folders().first)
            let note = try await store.createNote(title: "Acme", folderID: folder.id, at: when)
            let row = try #require(try await store.libraryRows(.note).first { $0.id == note })
            #expect(row.folderID == folder.id)
            #expect(try await store.folders().first?.noteCount == 1)

            await #expect(throws: StoreError.invalidFolder) {
                try await store.createNote(title: "Lost", folderID: "no-such-folder", at: when)
            }
            #expect(try await store.noteID(forTitleKey: "lost") == nil)
        }
    }

    /// The note's tag paths as the `tag` table spells them, sorted.
    private func tagPaths(_ store: LocalStore, _ noteID: String) async throws -> [String] {
        try await store.withDatabase { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT tag.path FROM note_tag JOIN tag ON tag.id = note_tag.tag_id
                    WHERE note_tag.note_id = ? ORDER BY tag.path_key
                    """,
                arguments: [noteID])
        }
    }
}
