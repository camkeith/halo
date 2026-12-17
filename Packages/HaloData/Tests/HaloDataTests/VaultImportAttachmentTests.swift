import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultImportAttachmentTests {
    private func note(_ id: String, target: UUID? = nil, embed: Bool = true) -> VaultImportNote {
        let body = (embed ? "!" : "") + "[[map.png]]"
        return VaultImportNote(
            sourceID: "batch", entryID: "entry-" + id, noteID: id, title: id, body: body, folders: [],
            clipping: false, trustedText: true,
            occurrences: [
                .init(
                    targetRange: (body as NSString).range(of: "map.png"), targetNoteID: nil, targetAttachmentID: target)
            ])
    }

    private func attachment(_ id: UUID = UUID(), type: String = "image/png", data: Data = Data([1, 2, 3]))
        -> VaultImportAttachment
    {
        VaultImportAttachment(id: id, name: "map.png", contentType: type, bytes: data)
    }

    @Test func shareOnlyReviewedOccurrencesAcrossReopen() async throws {
        try await withIndexedStore { store, indexer in
            try await store.beginVaultImport(sourceID: "batch", displayLabel: "Atlas", at: Date())
            let file = attachment()
            let first = note("first", target: file.id)
            try await store.importVaultNote(first, attachments: [file], at: Date())
            let path = await store.attachmentsURL.appending(path: file.id.uuidString.lowercased())
            let sealed = try Data(contentsOf: path)
            #expect(sealed != file.bytes)
            await store.close()
            try await store.open()
            await store.setNoteIndexer(indexer)
            try await store.importVaultNote(first, attachments: [file], at: Date())
            await #expect(throws: StoreError.conflict) {
                try await store.importVaultNote(
                    first, attachments: [attachment(file.id, data: Data([3, 2, 1]))], at: Date())
            }
            try await store.importVaultNote(
                note("second", target: file.id, embed: false), attachments: [file], at: Date())
            try await store.importVaultNote(note("unknown"), at: Date())
            #expect(try await store.vaultImportStatuses().first?.displayLabel == "Atlas")
            #expect(try await store.vaultImportTitleKeys() == ["first", "second", "unknown"])
            #expect(try await rowCount(store, "SELECT count(*) FROM note") == 3)
            #expect(try await rowCount(store, "SELECT count(*) FROM attachment WHERE taint = 'third-party'") == 1)
            #expect(try await rowCount(store, "SELECT count(*) FROM edge WHERE dst_key LIKE 'attachment:%'") == 2)
            #expect(try Data(contentsOf: path) == sealed)
            for id in ["first", "second"] {
                #expect(try await store.attachmentData(name: file.name)?.data == file.bytes)
                _ = try await store.trashNote(id: id, at: Date())
                try await store.deleteTrashedNoteNow(id: id)
            }
            #expect(try await store.attachmentData(name: file.name) == nil)
        }
    }

    @Test func sidecarSurvivesCollectionWithoutResolvingUnreviewedEmbed() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let file = attachment()
            try await store.importVaultNote(note("first"), attachments: [file], at: Date())
            try await store.withWrite { db in
                _ = try NoteGraph.deleteUnusedAttachments(db, noteID: nil)
            }
            try await store.discardUnreferencedAttachment(noteID: "first", name: file.name)
            #expect(try await rowCount(store, "SELECT count(*) FROM edge WHERE dst_key LIKE 'attachment:%'") == 0)
            #expect(try await store.attachmentData(name: file.name)?.data == file.bytes)
            _ = try await store.trashNote(id: "first", at: Date())
            try await store.deleteTrashedNoteNow(id: "first")
            #expect(try await store.attachmentData(name: file.name) == nil)
        }
    }

    @Test func invalidInputsAndLateSQLFailureLeaveNoFilesOrNote() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let first = note("first")
            await #expect(throws: StoreError.attachmentType) {
                try await store.importVaultNote(first, attachments: [attachment(type: "text/plain")], at: Date())
            }
            await #expect(throws: StoreError.attachmentTooLarge) {
                try await store.importVaultNote(
                    first, attachments: [attachment(data: Data(count: LocalStore.attachmentByteLimit + 1))], at: Date())
            }
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER reject_occurrence BEFORE INSERT ON source_occurrence
                        BEGIN SELECT RAISE(ABORT, 'late failure'); END
                        """)
            }
            let file = attachment()
            await #expect(throws: (any Error).self) {
                try await store.importVaultNote(first, attachments: [file], at: Date())
            }
            #expect(try await rowCount(store, "SELECT count(*) FROM note") == 0)
            #expect(try await rowCount(store, "SELECT count(*) FROM attachment") == 0)
            #expect(try await rowCount(store, "SELECT count(*) FROM source_item") == 0)
            let path = await store.attachmentsURL.appending(path: file.id.uuidString.lowercased())
            #expect(!FileManager.default.fileExists(atPath: path.path))
            try await store.withWrite { db in try db.execute(sql: "DROP TRIGGER reject_occurrence") }
            try await store.importVaultNote(first, attachments: [file], at: Date())
            #expect(try await store.attachmentData(name: file.name)?.data == file.bytes)
        }
    }
}
