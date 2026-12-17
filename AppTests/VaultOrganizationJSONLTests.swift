import Darwin
import Foundation
import HaloData
import Testing

@testable import Halo

@Suite struct VaultOrganizationJSONLTests {
    @Test(arguments: [false, true])
    func manifestDeclaresOrganizationAndPersonalizationWithValidReferences(populated: Bool) async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let base = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-organization-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let library = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: library, keys: MemoryKeyStore())
        try await store.open()
        if populated {
            let time = Date()
            await store.setNoteIndexer(Indexer())
            _ = try await store.createFolder(name: "Top", parentID: nil, at: time)
            let folder = try #require(try await store.folders().first?.id)
            _ = try await store.createFolder(name: "Child", parentID: folder, at: time)
            let child = try #require(try await store.folders().first { $0.parentID == folder }?.id)
            _ = try await store.createNote(title: "Note", body: "Owner body", folderID: child, at: time)
            let trash = try await store.createNote(title: "Trash", body: "Trash sentinel", at: time)
            _ = try await store.trashNote(id: trash, at: time)
            _ = try await store.addWord(term: "Halo", aliases: ["Haylo"], starred: true, at: time)
            _ = try await store.addSnippet(trigger: "insert date", expansion: "{date}", at: time)
        }
        let parent = try VaultRoot(picked: base, protecting: [library])
        let staging = try parent.makeStaging()
        let tables = try await VaultJSONLWriter.writeOrganization(from: store, into: staging.root) {}
        let personal = try await VaultJSONLWriter.writePersonalization(from: store, into: staging.root) {}
        let notes = try await VaultJSONLWriter.writeNotes(from: store, into: staging.root) {}
        try VaultJSONLWriter.writeManifest(for: tables + personal + notes, in: staging.root)
        let location = base.appending(path: staging.name)
        let manifestData = try Data(contentsOf: location.appending(path: "export.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let entries = try #require(manifest["tables"] as? [[String: Any]])
        let expected = [
            "folders": 2, "tags": 1, "note-tags": 1, "note-aliases": 1, "property-types": 1, "note-properties": 1,
            "dictionary-entries": 1, "dictionary-aliases": 1, "snippets": 1, "notes": 1, "note-versions": 1,
        ]
        #expect(entries.count == expected.count)
        var rows: [String: [[String: Any]]] = [:]
        for (table, populatedCount) in expected {
            let name = table + ".jsonl"
            let bytes = try Data(contentsOf: location.appending(path: name))
            let lines = bytes.split(separator: 10)
            let entry = try #require(entries.first { $0["file"] as? String == name })
            let fields = try #require(entry["fields"] as? [[String: String]])
            #expect(fields.allSatisfy { $0["meaning"]?.isEmpty == false })
            let count = populated ? populatedCount : 0
            #expect(entry["count"] as? Int == count)
            #expect(lines.count == count)
            #expect(!String(decoding: bytes, as: UTF8.self).contains("Trash sentinel"))
            rows[table] = try lines.map { try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
        }
        if populated {
            let note = try #require(rows["notes"]?.first)
            let folder = try #require(rows["folders"]?.first { $0["name"] as? String == "Child" })
            #expect(folder["id"] as? String == note["folderID"] as? String)
            #expect(
                folder["parentID"] as? String == rows["folders"]?.first { $0["name"] as? String == "Top" }?["id"]
                    as? String)
            for table in ["note-tags", "note-aliases", "note-properties"] {
                #expect(rows[table]?.first?["noteID"] as? String == note["id"] as? String)
            }
            #expect(rows["note-tags"]?.first?["tagID"] as? String == rows["tags"]?.first?["id"] as? String)
            #expect(
                rows["note-properties"]?.first?["propertyTypeID"] as? String == rows["property-types"]?.first?["id"]
                    as? String)
            #expect(
                rows["dictionary-aliases"]?.first?["entryID"] as? String == rows["dictionary-entries"]?.first?["id"]
                    as? String)
            #expect(rows["snippets"]?.first?["expansion"] as? String == "{date}")
        }
        await store.close()
    }

    private struct Indexer: NoteIndexing {
        func index(title: String, body: String) -> NoteIndexInput {
            guard title == "Note" else {
                return NoteIndexInput(tagPaths: ["Trash sentinel"], aliases: ["Trash sentinel"])
            }
            return NoteIndexInput(
                tagPaths: ["owner/nested"], aliases: ["Alternate"],
                properties: [IndexedProperty(name: "Pinned", nameKey: "pinned", inferredType: .checkbox)])
        }
    }
}
