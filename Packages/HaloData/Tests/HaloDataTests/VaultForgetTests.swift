import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultForgetTests {
    @Test func laterEditsRequireNewConfirmationEvenWithRecoveryUnconfirmed() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        await first.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        try await first.beginVaultImport(sourceID: "source", at: time)
        try await importNote("imported", to: first, at: time)
        try await importNote("trashed", to: first, at: time)
        _ = try await first.trashNote(id: "trashed", at: time)
        try await first.finishVaultImport(sourceID: "source")
        let original = fixture.root.deletingLastPathComponent().appending(path: UUID().uuidString + ".md")
        let originalData = Data("original outside Halo".utf8)
        try originalData.write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }

        let second = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await second.open()
        let preview = try #require(try await second.vaultForgetPreview(sourceID: "source"))
        #expect(preview.noteCount == 2)
        #expect(preview.earlierVersionCount == 0)
        _ = try await first.commitNote(
            id: "imported", title: "Imported edit", body: "later edit sentinel", author: .owner,
            at: time.addingTimeInterval(1))
        let stale = try await second.forgetVaultSource(confirming: preview)
        let renewed = try #require(try await second.vaultForgetPreview(sourceID: "source"))
        #expect(stale == .changed(renewed))
        #expect(renewed.earlierVersionCount == 1)
        #expect(try await second.noteBody(id: "imported") == "later edit sentinel")
        #expect(
            try await second.forgetVaultSource(confirming: renewed)
                == .forgotten(noteIDs: ["imported", "trashed"], cleanupPending: false))
        #expect(try await second.forgetVaultSource(confirming: renewed) == .missing)
        #expect(try await second.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        #expect(try Data(contentsOf: original) == originalData)
        let counts = try await second.withDatabase { db in
            try [
                Int.fetchOne(db, sql: "SELECT count(*) FROM source"),
                Int.fetchOne(db, sql: "SELECT count(*) FROM source_item"),
                Int.fetchOne(db, sql: "SELECT count(*) FROM source_version"),
                Int.fetchOne(db, sql: "SELECT count(*) FROM note_fts WHERE note_fts MATCH 'sentinel'"),
                Int.fetchOne(db, sql: "SELECT count(*) FROM change_set WHERE undo_state != 'tombstone'"),
            ]
        }
        #expect(counts == [0, 0, 0, 0, 0])
    }

    @Test(arguments: [false, true])
    func retainedReferencesKeepAttachmentIdentityUntilTheLastVersionIsRemoved(batch: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        try await store.beginVaultImport(sourceID: "source", at: time)
        try await importNote("imported", to: store, at: time)
        let native = try await store.createNote(title: "Native history", at: time)
        let current = try await store.createNote(title: "Native current", at: time)
        let payload = Data([0, 1, 0xFF, 0xEE])
        let name = try await store.addAttachment(
            noteID: "imported", name: "retained.png", contentType: "image/png", data: payload,
            taint: .thirdParty, at: time)
        for (id, title) in [(native, "Native history"), (current, "Native current")] {
            _ = try await store.commitNote(
                id: id, title: title, body: "![[\(name)]]", author: .owner, at: time.addingTimeInterval(1))
        }
        _ = try await store.commitNote(
            id: native, title: "Native history", body: "history has the embed", author: .owner,
            at: time.addingTimeInterval(2))
        if batch {
            try await importNote("also imported", to: store, at: time)
            _ = try await store.commitNote(
                id: "also imported", title: "Other imported edit", body: "![[\(name)]]", author: .owner,
                at: time.addingTimeInterval(2))
        }
        let asset = VaultSourceAsset(
            id: UUID(), sourceID: "source", entryID: "board", originalRelativeName: "Board.canvas", kind: .canvas)
        try await store.importVaultSourceAsset(asset, bytes: payload)
        let identity = try await attachmentID(store, name: name)
        let directory = await store.attachmentsURL
        let sealed = directory.appending(path: identity)
        let ciphertext = try Data(contentsOf: sealed)
        let opaque = directory.appending(path: asset.id.uuidString.lowercased())
        if batch {
            let preview = try #require(try await store.vaultForgetPreview(sourceID: "source"))
            #expect(preview.opaqueAssetCount == 1)
            #expect(
                try await store.forgetVaultSource(confirming: preview)
                    == .forgotten(noteIDs: ["also imported", "imported"], cleanupPending: false))
        } else {
            try await store.deleteNoteNow(id: "imported")
        }
        #expect(FileManager.default.fileExists(atPath: opaque.path) == !batch)
        #expect(try Data(contentsOf: sealed) == ciphertext)
        await store.close()
        try await store.open()
        #expect(try await attachmentID(store, name: name) == identity)
        #expect(try await store.attachmentData(name: name)?.data == payload)
        #expect(try await store.vaultSourceAssetBytes(id: asset.id) == (batch ? nil : payload))
        try await store.deleteNoteNow(id: current)
        #expect(try await store.attachmentData(name: name)?.data == payload)
        try await store.removeNoteHistory(id: native)
        #expect(try await store.attachmentData(name: name) == nil)
        #expect(!FileManager.default.fileExists(atPath: sealed.path))
        #expect(try await store.noteBody(id: native) == "history has the embed")
    }

    @Test func committedForgetReportsDeferredCiphertextSweepWhenPublicationHoldsTheLease() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.beginVaultImport(sourceID: "source", at: Date())
        let asset = VaultSourceAsset(
            id: UUID(), sourceID: "source", entryID: "board", originalRelativeName: "Board.canvas", kind: .canvas)
        try await store.importVaultSourceAsset(asset, bytes: Data([0xFF]))
        let path = await store.attachmentsURL.appending(path: asset.id.uuidString.lowercased())
        let preview = try #require(try await store.vaultForgetPreview(sourceID: "source"))
        let lease = try await store.attachmentPublicationLease()
        defer { try? lease.close() }
        #expect(try await store.forgetVaultSource(confirming: preview) == .forgotten(noteIDs: [], cleanupPending: true))
        #expect(try await store.vaultSourceAssetBytes(id: asset.id) == nil)
        #expect(FileManager.default.fileExists(atPath: path.path))
        try lease.close()
        await store.close()
        try await store.open()
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    private func importNote(_ id: String, to store: LocalStore, at time: Date) async throws {
        try await store.importVaultNote(
            VaultImportNote(
                sourceID: "source", entryID: id, noteID: id, title: "Imported \(id)", body: "import original",
                folders: [], clipping: false, occurrences: []), at: time)
    }

    private func attachmentID(_ store: LocalStore, name: String) async throws -> String {
        let id = try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT id FROM attachment WHERE name = ?", arguments: [name])
        }
        return try #require(id)
    }
}
