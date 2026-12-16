import CryptoKit
import Darwin
import Foundation
import HaloData

nonisolated enum VaultJSONLWriter {
    struct Field: Encodable, Sendable {
        let name: String
        let meaning: String
    }

    struct Table: Encodable, Sendable {
        let file: String
        let count: Int
        let byteCount: Int
        let sha256: String
        let fields: [Field]
    }

    private struct Manifest: Encodable {
        let schemaVersion = 1
        let encoding = "UTF-8"
        let format = "JSON Lines"
        let tables: [Table]
    }

    /// Writes inside the private generation of the picked destination. The coordinator owns publication.
    static func writeDictations(
        from store: LocalStore, at time: Date, into staging: VaultRoot,
        waitForWork: @Sendable () async throws -> Void
    ) async throws -> Table {
        let file = "dictations.jsonl"
        try await waitForWork()
        try Task.checkCancellation()
        let output = try newHandle(file, in: staging)
        defer { try? output.close() }
        let encoder = encoder()
        var digest = SHA256()
        var byteCount = 0
        var count = 0
        var after: String?
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            let page = try await store.vaultDictationExportPage(after: after, at: time)
            guard !page.isEmpty else { break }
            for record in page {
                try await waitForWork()
                try Task.checkCancellation()
                var line = try encoder.encode(record)
                line.append(10)
                try output.write(contentsOf: line)
                digest.update(data: line)
                byteCount += line.count
                count += 1
            }
            after = page.last?.id
        }
        try output.synchronize()
        return Table(
            file: file, count: count, byteCount: byteCount,
            sha256: digest.finalize().map { String(format: "%02x", $0) }.joined(), fields: dictationFields)
    }

    static func writeManifest(for tables: [Table], in staging: VaultRoot) throws {
        try Task.checkCancellation()
        let data = try encoder().encode(Manifest(tables: tables.sorted { $0.file < $1.file }))
        let output = try newHandle("export.json", in: staging)
        defer { try? output.close() }
        try output.write(contentsOf: data)
        try output.synchronize()
    }

    private static func encoder() -> JSONEncoder {
        let result = JSONEncoder()
        result.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return result
    }

    private static func newHandle(_ name: String, in staging: VaultRoot) throws -> FileHandle {
        try staging.withNewFile(name) { descriptor in
            let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0 else { throw VaultPathError.io }
            return FileHandle(fileDescriptor: copy, closeOnDealloc: true)
        }
    }

    private static let dictationFields = [
        Field(name: "id", meaning: "Stable dictation identifier"),
        Field(name: "createdAt", meaning: "Start time in UTC"),
        Field(name: "timeZoneOffsetMinutes", meaning: "Optional original offset in minutes east of UTC"),
        Field(name: "text", meaning: "Effective displayed transcript"),
        Field(name: "correction", meaning: "Optional displayed correction when a correction is in effect"),
        Field(name: "origin", meaning: "Dictation"),
        Field(name: "taint", meaning: "Provenance classification of the text"),
    ]
}
