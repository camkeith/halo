import CryptoKit
import Darwin
import Foundation
import HaloData
import Testing

@testable import Halo

@Suite struct VaultJSONLTests {
    @Test(arguments: [false, true])
    func manifestDescribesOnlyProducedTablesAndCountsTheirJSONLines(populated: Bool) async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let base = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-jsonl-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        let time = Date()
        var noteID: String?
        if populated {
            let id = try await store.insertDictation(
                rawText: "hidden original", cleanedText: "hidden cleanup", bundleID: nil, createdAt: time)
            try await store.setCorrectedText(id: id, text: "first\nsecond")
            let note = try await store.createNote(title: "Draft", body: "Original", at: time)
            let version = try #require(try await store.noteVersionID(id: note))
            _ = try await store.nameNoteVersion(id: note, versionID: version, name: "First draft", at: time)
            _ = try await store.commitNote(
                id: note, title: "Draft", body: "Updated", author: .owner, at: time.addingTimeInterval(1))
            noteID = note
        }
        let parent = try VaultRoot(picked: base, protecting: [library])
        let staging = try parent.makeStaging()
        let table = try await VaultJSONLWriter.writeDictations(from: store, at: time, into: staging.root) {}
        let noteTables = try await VaultJSONLWriter.writeNotes(from: store, into: staging.root) {}
        try VaultJSONLWriter.writeManifest(for: [table] + noteTables, in: staging.root)
        let location = base.appending(path: staging.name)
        let data = try Data(contentsOf: location.appending(path: "dictations.jsonl"))
        let lines = data.split(separator: 10)
        #expect(table.count == (populated ? 1 : 0))
        #expect(lines.count == table.count)
        #expect(table.byteCount == data.count)
        #expect(table.sha256 == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        if let line = lines.first {
            #expect(data.last == 10)
            let record = try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
            #expect(record["text"] as? String == "first\nsecond")
            #expect(record["correction"] as? String == "first\nsecond")
            #expect(!String(decoding: data, as: UTF8.self).contains("hidden"))
        }
        let manifestData = try Data(contentsOf: location.appending(path: "export.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let tables = try #require(manifest["tables"] as? [[String: Any]])
        #expect(manifest["schemaVersion"] as? Int == 1)
        #expect(manifest["encoding"] as? String == "UTF-8")
        #expect(
            tables.compactMap { $0["file"] as? String } == ["dictations.jsonl", "note-versions.jsonl", "notes.jsonl"])
        for expected in [table] + noteTables {
            let entry = try #require(tables.first { $0["file"] as? String == expected.file })
            let bytes = try Data(contentsOf: location.appending(path: expected.file))
            #expect(entry["count"] as? Int == expected.count)
            #expect(bytes.split(separator: 10).count == expected.count)
            #expect(entry["byteCount"] as? Int == bytes.count)
            #expect(entry["sha256"] as? String == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        }
        let notes = try records("notes.jsonl", in: location)
        let versions = try records("note-versions.jsonl", in: location)
        #expect(notes.count == (populated ? 1 : 0))
        #expect(versions.count == (populated ? 2 : 0))
        if populated {
            let note = try #require(notes.first)
            #expect(note["id"] as? String == noteID)
            #expect(note["body"] as? String == "Updated")
            let version = try #require(versions.first { $0["id"] as? String == note["currentVersionID"] as? String })
            #expect(version["body"] as? String == "Updated")
            #expect(versions.allSatisfy { $0["noteID"] as? String == noteID })
            #expect(versions.first { $0["name"] as? String == "First draft" }?["body"] as? String == "Original")
        }
        await store.close()
    }

    private func records(_ file: String, in location: URL) throws -> [[String: Any]] {
        try Data(contentsOf: location.appending(path: file)).split(separator: 10).map {
            try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
    }
}
