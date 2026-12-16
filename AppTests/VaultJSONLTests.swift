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
        if populated {
            let id = try await store.insertDictation(
                rawText: "hidden original", cleanedText: "hidden cleanup", bundleID: nil, createdAt: time)
            try await store.setCorrectedText(id: id, text: "first\nsecond")
        }
        let parent = try VaultRoot(picked: base, protecting: [library])
        let staging = try parent.makeStaging()
        let table = try await VaultJSONLWriter.writeDictations(from: store, at: time, into: staging.root) {}
        try VaultJSONLWriter.writeManifest(for: [table], in: staging.root)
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
        #expect(tables.count == 1)
        #expect(tables.first?["file"] as? String == table.file)
        #expect(tables.first?["count"] as? Int == table.count)
        await store.close()
    }
}
