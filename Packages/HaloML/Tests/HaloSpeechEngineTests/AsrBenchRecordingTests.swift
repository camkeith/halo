import Foundation
import Testing

private struct RecordingFailure: Error, CustomStringConvertible {
    let description: String
}

/// The same identifier is used as both a JSON key and a filename on case-insensitive volumes.
func validateBenchSetName(_ set: String) throws {
    guard set.wholeMatch(of: /[a-z0-9]+(?:-[a-z0-9]+)*/) != nil else {
        throw RecordingFailure(description: "Expected a lowercase ASCII benchmark set ID")
    }
}

/// A set is complete only while its entry exists in meta.json. Make holds the writer lock across this operation.
func recordBenchSet(
    in directory: URL, set: String, mac: [String: Any],
    writeRecords: (FileHandle) async throws -> [String: Any]
) async throws {
    try validateBenchSetName(set)
    let manifest = directory.appending(path: "meta.json")
    var meta: [String: Any]
    var sets: [String: [String: Any]]
    do {
        let data = try Data(contentsOf: manifest)
        guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entries = existing["sets"] as? [String: [String: Any]]
        else { throw RecordingFailure(description: "meta.json must contain a sets object with one entry per set") }
        for (key, value) in mac {
            guard let previous = existing[key], (previous as AnyObject).isEqual(value) else {
                throw RecordingFailure(description: "meta.json has missing or different \(key); use a new BENCH_RUN")
            }
        }
        meta = existing
        sets = entries
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        meta = mac
        sets = [:]
    }

    func saveManifest() throws {
        meta["sets"] = sets
        try JSONSerialization.data(
            withJSONObject: meta, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        )
        .write(to: manifest, options: .atomic)
    }

    sets.removeValue(forKey: set)
    try saveManifest()
    let output = directory.appending(path: "\(set).jsonl")
    try Data().write(to: output)
    let file = try FileHandle(forWritingTo: output)
    var entry: [String: Any]
    do {
        entry = try await writeRecords(file)
        try file.synchronize()
    } catch {
        try? file.close()
        throw error
    }
    try file.close()
    entry["recordingID"] = UUID().uuidString
    sets[set] = entry
    try saveManifest()
}

struct AsrBenchRecordingTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test(arguments: [
        #"{"chip":"different","sets":{"a":{}}}"#,
        #"{"sets":{"a":{}}}"#,
        #"{"chip":"same","sets":{"a":false}}"#,
        #"{"chip":"same"}"#,
        "invalid JSON",
    ])
    func rejectedRunPreservesAcceptedFiles(manifest: String) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let meta = directory.appending(path: "meta.json")
        let log = directory.appending(path: "a.jsonl")
        let originalMeta = Data(manifest.utf8)
        let originalLog = Data(#"{"id":"previous"}"#.utf8)
        try originalMeta.write(to: meta)
        try originalLog.write(to: log)

        await #expect(throws: (any Error).self) {
            try await recordBenchSet(in: directory, set: "a", mac: ["chip": "same"]) { _ in
                Issue.record("Recorder opened a rejected run")
                return [:]
            }
        }
        #expect(try Data(contentsOf: meta) == originalMeta)
        #expect(try Data(contentsOf: log) == originalLog)
    }

    @Test(arguments: ["./a", "A", "nested/a", "a.", "a\n", "ａ", ""])
    func rejectsSetAliasesBeforeChangingFiles(alias: String) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = directory.appending(path: "meta.json")
        let log = directory.appending(path: "a.jsonl")
        let originalMeta = Data(#"{"chip":"same","sets":{"a":{}}}"#.utf8)
        let originalLog = Data("previous clip".utf8)
        try originalMeta.write(to: manifest)
        try originalLog.write(to: log)

        await #expect(throws: RecordingFailure.self) {
            try await recordBenchSet(in: directory, set: alias, mac: ["chip": "same"]) { _ in
                Issue.record("Recorder opened an invalid set")
                return [:]
            }
        }
        #expect(try Data(contentsOf: manifest) == originalMeta)
        #expect(try Data(contentsOf: log) == originalLog)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.sorted() == ["a.jsonl", "meta.json"])
    }

    @Test func unreadableManifestIsNotTreatedAsANewRun() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = directory.appending(path: "meta.json")
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        let log = directory.appending(path: "a.jsonl")
        let original = Data("existing clip".utf8)
        try original.write(to: log)
        await #expect(throws: (any Error).self) {
            try await recordBenchSet(in: directory, set: "a", mac: ["chip": "same"]) { _ in
                Issue.record("Recorder opened an unreadable run")
                return [:]
            }
        }
        #expect(try Data(contentsOf: log) == original)
        #expect(try manifest.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
    }

    @Test func interruptedRerunWithdrawsOnlyItsOwnEntryUntilRetry() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let meta = directory.appending(path: "meta.json")
        let siblingLog = directory.appending(path: "b.jsonl")
        let record = Data("{\"id\":\"clip\"}\n".utf8)
        func entries() throws -> [String: [String: Any]] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any]
            return try #require(object?["sets"] as? [String: [String: Any]])
        }
        func complete(_ set: String, commit: String, limit: Int) async throws {
            try await recordBenchSet(in: directory, set: set, mac: ["chip": "same"]) { file in
                try file.write(contentsOf: record)
                return ["commit": commit, "limit": limit]
            }
        }
        try await complete("b", commit: "baseline", limit: 2)
        try await complete("a", commit: "experiment", limit: 1)
        let before = try entries()
        let oldID = try #require(before["a"]?["recordingID"] as? String)
        let sibling = try #require(before["b"] as NSDictionary?)

        await #expect(throws: RecordingFailure.self) {
            try await recordBenchSet(in: directory, set: "a", mac: ["chip": "same"]) { file in
                #expect(try entries()["a"] == nil)
                try file.write(contentsOf: record)
                throw RecordingFailure(description: "interrupted after the final clip")
            }
        }
        #expect(try entries()["a"] == nil)
        #expect(try entries()["b"] as NSDictionary? == sibling)
        #expect(try Data(contentsOf: siblingLog) == record)

        try await complete("a", commit: "experiment", limit: 1)
        let after = try entries()
        let newID = try #require(after["a"]?["recordingID"] as? String)
        #expect(UUID(uuidString: newID) != nil && newID != oldID)
        #expect(after["b"] as NSDictionary? == sibling)
        #expect(try Data(contentsOf: directory.appending(path: "a.jsonl")) == record)
        #expect(try Data(contentsOf: siblingLog) == record)
    }
}
