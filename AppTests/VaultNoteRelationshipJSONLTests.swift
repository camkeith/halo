import Darwin
import Foundation
import HaloData
import Testing

@testable import Halo

@Suite struct VaultNoteRelationshipJSONLTests {
    @Test(arguments: [false, true])
    func writesDeclaredTablesAndExactPayloadWithPortableReferences(populated: Bool) async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let base = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-note-relationships-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        let data = Data([0xFF, 0, 0xEF, 0x0D, 0x0A, 0x20])
        var noteID: String?
        if populated {
            await store.setNoteIndexer(Indexer())
            let time = Date()
            let note = try await store.createNote(title: "Test", at: time)
            noteID = note
            let name = try await store.addAttachment(
                noteID: note, name: "original name.pdf", contentType: "application/pdf", data: data,
                taint: .thirdParty, at: time)
            _ = try await store.commitNote(
                id: note, title: "Test", body: "![[\(name)]]", author: .owner, at: time.addingTimeInterval(1))
        }
        let parent = try VaultRoot(picked: base, protecting: [library])
        let staging = try parent.makeStaging()
        let relationships = try await VaultJSONLWriter.writeNoteRelationships(from: store, into: staging.root) {}
        let notes = try await VaultJSONLWriter.writeNotes(from: store, into: staging.root) {}
        try VaultJSONLWriter.writeManifest(for: relationships + notes, in: staging.root)
        let output = base.appending(path: staging.name)
        let manifest = try dictionary(in: Data(contentsOf: output.appending(path: "export.json")))
        let tables = try #require(manifest["tables"] as? [[String: Any]])
        let links = try Data(contentsOf: output.appending(path: "note-links.jsonl"))
        let attachments = try Data(contentsOf: output.appending(path: "note-attachments.jsonl"))
        for name in ["note-links.jsonl", "note-attachments.jsonl"] {
            let entry = try #require(tables.first { $0["file"] as? String == name })
            #expect(entry["count"] as? Int == (populated ? 1 : 0))
        }
        if populated {
            let link = try dictionary(in: links)
            let attachment = try dictionary(in: attachments)
            let versionRows = try Data(contentsOf: output.appending(path: "note-versions.jsonl"))
                .split(separator: 10).map { try dictionary(in: Data($0)) }
            let version = try #require(versionRows.first { $0["body"] as? String == "![[original name.pdf]]" })
            #expect(link["versionID"] as? String == version["id"] as? String)
            #expect(link["noteID"] as? String == noteID)
            #expect(attachment["noteID"] as? String == noteID)
            #expect(link["targetAttachmentID"] as? String == attachment["id"] as? String)
            #expect(link["targetNoteID"] == nil)
            #expect(link["cursor"] == nil)
            #expect(attachment["fileKey"] == nil)
            #expect(attachment["relativePath"] == nil)
            #expect(attachment["name"] as? String == "original name.pdf")
            let path = try #require(attachment["payloadPath"] as? String)
            #expect(path.hasSuffix(".bin"))
            #expect(!path.contains("original"))
            #expect(try Data(contentsOf: output.appending(path: path)) == data)
        } else {
            #expect(links.isEmpty && attachments.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: output.appending(path: "note-attachments").path))
        }
        await store.close()
    }

    private func dictionary(in bytes: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private struct Indexer: NoteIndexing {
        func index(title: String, body: String) -> NoteIndexInput {
            guard body.hasPrefix("![["), body.hasSuffix("]]") else { return NoteIndexInput() }
            let target = String(body.dropFirst(3).dropLast(2))
            return NoteIndexInput(
                links: [
                    IndexedLink(
                        kind: .embed, targetText: target, targetKey: target, start: 0, end: body.utf16.count)
                ])
        }
    }
}
