import Foundation
import GRDB
import Testing

@testable import HaloData

/// add-notes-editor D12 and D9: encrypted attachment files, their names and limits, and their deletion with the
/// note, with Remove from History and with thinning.
@Suite struct AttachmentTests {
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    @Test func aMegabyteRoundTripsAndIsEncryptedOnDisk() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            var bytes = Self.pngSignature
            bytes.append(Data((0..<1_000_000).map { _ in UInt8.random(in: 0...255) }))
            let name = try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: bytes, taint: .thirdParty,
                at: Date())
            #expect(name == "photo.png")
            let read = try #require(try await store.attachmentData(name: "Photo.PNG"))
            #expect(read.data == bytes)
            #expect(read.contentType == "image/png")
            #expect(read.name == "photo.png")

            let file = try #require(try await attachmentFiles(store).first)
            let onDisk = try Data(contentsOf: file)
            #expect(onDisk != bytes)
            #expect(!onDisk.starts(with: Self.pngSignature))
            #expect(onDisk.range(of: bytes.subdata(in: 100..<132)) == nil)
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func attachmentsAreBackedUp() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            try await store.addAttachment(
                noteID: note, name: "a.pdf", contentType: "application/pdf", data: Data("%PDF-1.7".utf8),
                taint: .thirdParty, at: Date())
            let directory = await store.attachmentsURL
            let file = try #require(try await attachmentFiles(store).first)
            #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == false)
            #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == false)
            let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
            #expect(mode == 0o700)
        }
    }

    @Test func duplicateNamesGetANumberAndOddCharactersAreReplaced() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            var names: [String] = []
            for name in ["photo.png", "Photo.png", "photo.png", "a[b]|c#d^e.png", "   "] {
                names.append(
                    try await store.addAttachment(
                        noteID: note, name: name, contentType: "image/png", data: Self.pngSignature,
                        taint: .thirdParty, at: Date()))
            }
            #expect(names == ["photo.png", "Photo 2.png", "photo 3.png", "a-b--c-d-e.png", "Attachment"])
        }
    }

    @Test func typeAndSizeAreRefusedBeforeAnythingIsWritten() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            await #expect(throws: StoreError.attachmentType) {
                try await store.addAttachment(
                    noteID: note, name: "notes.txt", contentType: "text/plain", data: Data("x".utf8),
                    taint: .thirdParty, at: Date())
            }
            await #expect(throws: StoreError.attachmentTooLarge) {
                try await store.addAttachment(
                    noteID: note, name: "big.png", contentType: "image/png",
                    data: Data(count: LocalStore.attachmentByteLimit + 1), taint: .thirdParty, at: Date())
            }
            #expect(try await attachmentFiles(store).isEmpty)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM attachment") == 0)
        }
    }

    @Test func purgeRemovesTheRowAndTheFile() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            let name = try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: Self.pngSignature,
                taint: .thirdParty, at: Date())
            try await store.commitNote(id: note, title: "N", body: "![[\(name)]]", author: .owner, at: Date())
            #expect(try await store.outgoingLinks(noteID: note).map(\.type) == ["EMBEDS"])
            #expect(try await store.outgoingLinks(noteID: note).map(\.targetIsAttachment) == [true])
            #expect(try await attachmentFiles(store).count == 1)

            try await store.deleteNoteNow(id: note)
            #expect(try await attachmentFiles(store).isEmpty)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM attachment") == 0)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE kind = 'attachment'") == 0)
        }
    }

    /// Delete Now and Empty Trash erase a trashed note's attachment files at once, and never an Ask attachment file
    /// that shares the folder (`<id>.haloatt`, swept only by Ask).
    @Test(arguments: [false, true])
    func trashPurgesSweepNoteFilesAndKeepAskFiles(emptyTrash: Bool) async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            let name = try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: Self.pngSignature,
                taint: .thirdParty, at: Date())
            try await store.commitNote(id: note, title: "N", body: "![[\(name)]]", author: .owner, at: Date())
            let askFile = await store.attachmentsURL.appending(path: "\(UUID().uuidString.lowercased()).haloatt")
            try Data("not a note attachment".utf8).write(to: askFile)
            #expect(try await attachmentFiles(store).count == 2)

            _ = try await store.trashNote(id: note, at: Date())
            if emptyTrash {
                try await store.emptyTrash()
            } else {
                #expect(try await store.deleteTrashedItem(id: note, kind: .note))
            }
            #expect(try await attachmentFiles(store).map(\.lastPathComponent) == [askFile.lastPathComponent])
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM attachment") == 0)
        }
    }

    /// notes-links "Removed image after Remove from History".
    @Test func anImageOnlyRemovedVersionsEmbeddedGoesWithRemoveFromHistory() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            let name = try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: Self.pngSignature,
                taint: .thirdParty, at: Date())
            try await store.commitNote(id: note, title: "N", body: "![[\(name)]]", author: .owner, at: Date())
            try await store.commitNote(id: note, title: "N", body: "no image", author: .owner, at: Date())
            // A retained version still embeds it, so Undo and As of can show it.
            #expect(try await store.attachmentData(name: name) != nil)

            try await store.removeNoteHistory(id: note)
            #expect(try await store.attachmentData(name: name) == nil)
            #expect(try await attachmentFiles(store).isEmpty)
        }
    }

    @Test func anImageTheCurrentBodyEmbedsSurvivesRemoveFromHistory() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: Date())
            let name = try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: Self.pngSignature,
                taint: .thirdParty, at: Date())
            try await store.commitNote(id: note, title: "N", body: "![[\(name)]]", author: .owner, at: Date())
            try await store.commitNote(id: note, title: "N", body: "![[\(name)]] again", author: .owner, at: Date())

            try await store.removeNoteHistory(id: note)
            #expect(try await store.attachmentData(name: name)?.data == Self.pngSignature)
            #expect(try await attachmentFiles(store).count == 1)
        }
    }

    @Test func thinningTheOnlyVersionsThatEmbeddedAnImageDeletesIt() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", at: try storeInstant("2026-09-01T10:00:00Z"))
            let name = try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: Self.pngSignature,
                taint: .thirdParty, at: try storeInstant("2026-09-01T10:05:00Z"))
            try await store.commitNote(
                id: note, title: "N", body: "![[\(name)]]", author: .owner,
                at: try storeInstant("2026-09-01T10:10:00Z"))
            try await store.commitNote(
                id: note, title: "N", body: "no image", author: .owner, at: try storeInstant("2026-09-01T10:20:00Z"))
            #expect(try await store.attachmentData(name: name) != nil)

            _ = try await store.thinHistory(at: try storeInstant("2026-11-30T10:00:00Z"))
            #expect(try await store.attachmentData(name: name) == nil)
            #expect(try await attachmentFiles(store).isEmpty)
        }
    }

    @Test func anEmbedWrittenBeforeTheFileResolvesOnceItArrives() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "N", body: "![[photo.png]]", at: Date())
            #expect(try await store.outgoingLinks(noteID: note).first?.targetNoteID == nil)
            #expect(try await store.outgoingLinks(noteID: note).first?.targetIsAttachment == false)
            try await store.addAttachment(
                noteID: note, name: "photo.png", contentType: "image/png", data: Self.pngSignature,
                taint: .thirdParty, at: Date())
            let node = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT dst_key FROM edge WHERE type = 'EMBEDS'")
            }
            #expect(node?.hasPrefix("attachment:") == true)
            #expect(try await store.outgoingLinks(noteID: note).first?.targetIsAttachment == true)
            #expect(try await rowCount(store, "SELECT COUNT(*) FROM graph_node WHERE kind = 'ghost'") == 0)
        }
    }

    private func attachmentFiles(_ store: LocalStore) async throws -> [URL] {
        let directory = await store.attachmentsURL
        // The folder exists only once an attachment was written.
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }
}
