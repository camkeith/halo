import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct AskOwnerUndoBoundaryTests {
    private struct Snapshot: Equatable {
        let migrations: [String]
        let schema: [String]
        let chat: AskThread
        let journalState: String
        let journalCount: Int
        let wrappedKey: Data
        let attachment: Data
        let noteBody: String
    }

    @Test(arguments: [false, true])
    func ordinaryOwnerCannotUndoOrRedoPreviewChat(redo: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let preview = LocalStore.askPreview(root: fixture.root, keys: fixture.keys)
        try await preview.open()
        let now = Date()
        let note = try await preview.insertNote(title: "Ordinary note", body: "Keep this note", createdAt: now)
        let noteChange = try await preview.trashNote(id: note, at: now)
        let draft = askDraft("Keep this sealed attachment")
        let chat = try await askChat(preview, text: "Preview chat", drafts: [(draft, "keep.txt")], at: now)
        let trashed = try await preview.trashConversation(id: chat.id, at: now.addingTimeInterval(1))
        let change: String
        if redo {
            let undone = try await preview.undoChangeSet(id: trashed, at: now.addingTimeInterval(2))
            change = try #require(undone.recordedChangeSetID)
        } else {
            change = trashed
        }
        let file = fixture.root.appending(path: "Attachments").appending(
            path: try #require(attachmentFiles(fixture).first))

        func snapshot() async throws -> Snapshot {
            let metadata = try await preview.withDatabase { db in
                (
                    try String.fetchAll(
                        db,
                        sql:
                            "SELECT type || ':' || name || ':' || coalesce(sql, '') FROM sqlite_schema ORDER BY type, name"
                    ),
                    try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [change]),
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set"),
                    try Data.fetchOne(
                        db, sql: "SELECT wrapped_file_key FROM ask_blob WHERE hash = ?", arguments: [draft.hash])
                )
            }
            return Snapshot(
                migrations: try await preview.migrationIdentifiers(), schema: metadata.0,
                chat: try #require(try await preview.conversation(id: chat.id)),
                journalState: try #require(metadata.1), journalCount: try #require(metadata.2),
                wrappedKey: try #require(metadata.3), attachment: try Data(contentsOf: file),
                noteBody: try #require(try await preview.noteBody(id: note)))
        }

        let original = try await snapshot()
        try #require(original.migrations.last == "v6-ask" && original.journalState == "available")
        #expect(try Data(contentsOf: fixture.databaseURL).prefix(16) != Data("SQLite format 3\u{0}".utf8))
        await preview.close()

        // StoreFixture.store() opens Ask; this must use the ordinary owner initializer instead.
        let owner = LocalStore(root: fixture.root, keys: fixture.keys)
        try await owner.open()
        var rejected = false
        do {
            try await owner.undoChangeSet(id: change, at: now.addingTimeInterval(3))
        } catch StoreError.invalidChat {
            rejected = true
        } catch {
            await owner.close()
            throw error
        }
        await owner.close()
        try #require(rejected, "An ordinary owner must reject preview chat Undo and Redo with invalidChat.")

        try await preview.open()
        let preserved = try await snapshot()
        let plaintext = try await preview.blobData(hash: draft.hash)
        await preview.close()
        #expect(preserved == original)
        #expect(plaintext == Data("Keep this sealed attachment".utf8))

        try await owner.open()
        let noteUndo = try await owner.undoChangeSet(id: noteChange, at: now.addingTimeInterval(4))
        let noteBody = try await owner.noteBody(id: note)
        let noteTrashed = try await owner.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [note])
        }
        await owner.close()
        #expect(noteUndo.state == .undone && noteBody == original.noteBody && noteTrashed == nil)

        try await preview.open()
        let previewUndo = try await preview.undoChangeSet(id: change, at: now.addingTimeInterval(5))
        let chatTrashed = try await preview.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT trashed_at FROM ask_conversation WHERE id = ?", arguments: [chat.id])
                != nil
        }
        let finalAttachment = try Data(contentsOf: file)
        await preview.close()
        #expect(previewUndo.state == .undone && previewUndo.recordedChangeSetID != nil && chatTrashed == redo)
        #expect(finalAttachment == original.attachment)
    }

    @Test func ordinaryOwnerCannotPermanentlyDeleteLivePreviewChat() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let preview = LocalStore.askPreview(root: fixture.root, keys: fixture.keys)
        try await preview.open()
        let now = Date()
        let contents = "Recover this attachment"
        let draft = askDraft(contents)
        let chat = try await askChat(preview, text: "Preview chat", drafts: [(draft, "keep.txt")], at: now)
        let rename = try #require(try await preview.renameConversation(id: chat.id, title: "Keep this chat", at: now))
        let file = fixture.root.appending(path: "Attachments").appending(
            path: try #require(attachmentFiles(fixture).first))
        let sealed = try Data(contentsOf: file)
        try #require(try await preview.migrationIdentifiers().contains("v6-ask"))
        try #require(try Data(contentsOf: fixture.databaseURL).prefix(16) != Data("SQLite format 3\u{0}".utf8))
        await preview.close()

        let owner = LocalStore(root: fixture.root, keys: fixture.keys)
        try await owner.open()
        #expect(try await owner.blobData(hash: draft.hash) == Data(contents.utf8))
        // Compare all logical pages, including the schema, migration receipts, journal, chat and wrapped file key.
        let before = try await decryptedPages(owner)
        await #expect(throws: StoreError.invalidChat) { try await owner.deleteConversationNow(id: chat.id) }
        let pagesPreserved = try await decryptedPages(owner) == before
        await owner.close()
        #expect(pagesPreserved)

        try await preview.open()
        #expect(try await preview.conversation(id: chat.id) != nil)
        #expect(try await preview.blob(hash: draft.hash) != nil)
        try #require(FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: file) == sealed)
        let undo = try await preview.undoChangeSet(id: rename, at: now)
        #expect(undo.state == .undone)
        #expect(try await preview.conversation(id: chat.id) == chat)

        try await preview.deleteConversationNow(id: chat.id)
        #expect(try await preview.conversation(id: chat.id) == nil)
        #expect(try await preview.blob(hash: draft.hash) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await #expect(throws: StoreError.invalidChat) { try await preview.deleteConversationNow(id: chat.id) }
        await preview.close()
    }
}
