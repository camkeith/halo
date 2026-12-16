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
        let sourceTables = try await VaultJSONLWriter.writeSources(from: store, into: staging.root) {}
        let reported = [table] + noteTables + sourceTables
        try VaultJSONLWriter.writeManifest(for: reported, in: staging.root)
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
            tables.compactMap { $0["file"] as? String }
                == ["dictations.jsonl", "note-versions.jsonl", "notes.jsonl", "source-assets.jsonl", "sources.jsonl"])
        #expect(sourceTables.allSatisfy { $0.count == 0 && $0.byteCount == 0 })
        #expect(!FileManager.default.fileExists(atPath: location.appending(path: "opaque-assets").path))
        for expected in reported {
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

    @Test func opaqueAssetsUseGeneratedSidecarsAndExactOriginalMetadata() async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let base = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-jsonl-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(EmptyIndexer())
        let time = Date()
        try await store.beginVaultImport(sourceID: "asset-source", at: time)
        try await store.beginVaultImport(sourceID: "note-source", at: time)
        try await store.beginVaultImport(sourceID: "trash-source", at: time)
        try await store.beginVaultImport(sourceID: "empty-source", at: time)
        for sourceID in ["note-source", "trash-source"] {
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: sourceID, entryID: "entry-\(sourceID)", noteID: sourceID, title: sourceID, body: "text",
                    folders: [], clipping: false, occurrences: []), at: time)
        }
        _ = try await store.trashNote(id: "trash-source", at: time)

        let canvas = VaultSourceAsset(
            id: UUID(), sourceID: "asset-source", entryID: "secret-review-id",
            originalRelativeName: "Papers/U\u{0308}ber/Map.canvas", kind: .canvas)
        let binary = Data([0xEF, 0xBB, 0xBF, 0, 0xFF, 0x0D, 0x0A]) + Data(repeating: 0xA3, count: 131_072)
        let baseAsset = VaultSourceAsset(
            id: UUID(), sourceID: "asset-source", entryID: "empty-review-id",
            originalRelativeName: "Empty.base", kind: .base)
        try await store.importVaultSourceAsset(canvas, bytes: binary)
        try await store.importVaultSourceAsset(baseAsset, bytes: Data())
        try await store.finishVaultImport(sourceID: "asset-source")

        let parent = try VaultRoot(picked: base, protecting: [library])
        let staging = try parent.makeStaging()
        let tables = try await VaultJSONLWriter.writeSources(from: store, into: staging.root) {}
        let noteTables = try await VaultJSONLWriter.writeNotes(from: store, into: staging.root) {}
        let dictations = try await VaultJSONLWriter.writeDictations(from: store, at: time, into: staging.root) {}
        try VaultJSONLWriter.writeManifest(for: [dictations] + noteTables + tables, in: staging.root)

        let location = base.appending(path: staging.name)
        #expect(tables.map(\.count) == [2, 2])
        let sources = try records("sources.jsonl", in: location)
        #expect(sources.compactMap { $0["id"] as? String } == ["asset-source", "note-source"])
        #expect(sources.allSatisfy { Set($0.keys) == ["id", "kind", "createdAt"] })
        #expect(sources.allSatisfy { $0["kind"] as? String == "markdown" })
        let exportedAssets = try records("source-assets.jsonl", in: location)
        let expectedKeys: Set<String> = [
            "id", "sourceID", "kind", "originalRelativeName", "byteCount", "sha256", "payloadPath",
        ]
        for (asset, bytes) in [(canvas, binary), (baseAsset, Data())] {
            let id = asset.id.uuidString.lowercased()
            let metadata = try #require(exportedAssets.first { $0["id"] as? String == id })
            #expect(Set(metadata.keys) == expectedKeys)
            #expect(metadata["sourceID"] as? String == "asset-source")
            #expect(metadata["kind"] as? String == asset.kind.rawValue)
            let name = try #require(metadata["originalRelativeName"] as? String)
            #expect(Data(name.utf8) == Data(asset.originalRelativeName.utf8))
            let relative = try #require(metadata["payloadPath"] as? String)
            #expect(relative == "opaque-assets/\(id).bin")
            #expect(try Data(contentsOf: location.appending(path: relative)) == bytes)
            #expect(
                metadata["sha256"] as? String == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
            #expect(metadata["byteCount"] as? Int == bytes.count)
            #expect(!FileManager.default.fileExists(atPath: location.appending(path: name).path))
        }
        let notes = try records("notes.jsonl", in: location)
        #expect(notes.compactMap { $0["sourceID"] as? String } == ["note-source"])
        #expect(try records("dictations.jsonl", in: location).isEmpty)
        await store.close()
    }

    private struct EmptyIndexer: NoteIndexing {
        func index(title: String, body: String) -> NoteIndexInput { NoteIndexInput() }
    }

    private func records(_ file: String, in location: URL) throws -> [[String: Any]] {
        try Data(contentsOf: location.appending(path: file)).split(separator: 10).map {
            try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
    }
}
