import CryptoKit
import Darwin
import Foundation
import HaloCore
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
        try await writeTable(
            "dictations.jsonl", fields: dictationFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultDictationExportPage(after: after, at: time) })
    }

    static func writeNotes(
        from store: LocalStore, into staging: VaultRoot, waitForWork: @Sendable () async throws -> Void
    ) async throws -> [Table] {
        let notes = try await writeTable(
            "notes.jsonl", fields: noteFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultNoteExportPage(after: after) })
        let versions = try await writeTable(
            "note-versions.jsonl", fields: versionFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultNoteVersionExportPage(after: after) })
        return [notes, versions]
    }

    static func writeNoteRelationships(
        from store: LocalStore, into staging: VaultRoot, waitForWork: @Sendable () async throws -> Void
    ) async throws -> [Table] {
        let links = try await writeTable(
            "note-links.jsonl", fields: noteLinkFields, into: staging, waitForWork: waitForWork, id: { $0.cursor },
            readPage: { after in try await store.vaultNoteLinkExportPage(after: after) })
        var madePayloadDirectory = false
        let attachments = try await writeTable(
            "note-attachments.jsonl", fields: nativeAttachmentFields, into: staging, waitForWork: waitForWork,
            id: { $0.id }, readPage: { after in try await store.vaultNativeAttachmentExportPage(after: after) },
            beforeRecord: { attachment in
                if !madePayloadDirectory {
                    try staging.makeDirectory(VaultNativeAttachmentExportRow.payloadDirectory)
                    madePayloadDirectory = true
                }
                guard
                    let bytes = try await store.vaultNativeAttachmentBytes(id: attachment.id, waitForWork: waitForWork)
                else {
                    throw VaultPathError.io
                }
                try await writePayload(
                    bytes, path: attachment.payloadPath, byteCount: attachment.byteCount,
                    sha256: attachment.sha256, into: staging, waitForWork: waitForWork)
            })
        return [links, attachments]
    }

    static func writeSources(
        from store: LocalStore, into staging: VaultRoot, waitForWork: @Sendable () async throws -> Void
    ) async throws -> [Table] {
        let sources = try await writeTable(
            "sources.jsonl", fields: sourceFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultSourceExportPage(after: after) })
        var madePayloadDirectory = false
        let assets = try await writeTable(
            "source-assets.jsonl", fields: sourceAssetFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultSourceAssetExportPage(after: after) },
            beforeRecord: { asset in
                if !madePayloadDirectory {
                    try staging.makeDirectory(VaultSourceAssetExportRow.payloadDirectory)
                    madePayloadDirectory = true
                }
                try await writeSourceAsset(asset, from: store, into: staging, waitForWork: waitForWork)
            })
        return [sources, assets]
    }

    private static func writeSourceAsset(
        _ asset: VaultSourceAssetExportRow, from store: LocalStore, into staging: VaultRoot,
        waitForWork: @Sendable () async throws -> Void
    ) async throws {
        let components = try VaultPathPolicy.components(asset.originalRelativeName)
        guard !components.contains(where: VaultPathPolicy.isPackage),
            let name = components.last, (name as NSString).pathExtension.lowercased() == asset.kind.rawValue,
            let id = UUID(uuidString: asset.id),
            let bytes = try await store.vaultSourceAssetBytes(id: id, waitForWork: waitForWork)
        else { throw VaultPathError.io }

        try await writePayload(
            bytes, path: asset.payloadPath, byteCount: asset.byteCount, sha256: asset.sha256, into: staging,
            waitForWork: waitForWork)
    }

    private static func writePayload(
        _ bytes: Data, path: String, byteCount: Int, sha256: String, into staging: VaultRoot,
        waitForWork: @Sendable () async throws -> Void
    ) async throws {
        guard bytes.count == byteCount else { throw VaultPathError.io }
        let output = try newHandle(path, in: staging)
        defer { try? output.close() }
        var hash = SHA256()
        for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: 65_536) {
            try await waitForWork()
            try Task.checkCancellation()
            let chunk = bytes[start..<min(start + 65_536, bytes.endIndex)]
            try output.write(contentsOf: chunk)
            hash.update(data: chunk)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw VaultPathError.io
        }
        try await waitForWork()
        try Task.checkCancellation()
        try output.synchronize()
    }

    static func writeOrganization(
        from store: LocalStore, into staging: VaultRoot, waitForWork: @Sendable () async throws -> Void
    ) async throws -> [Table] {
        let folder = try await writeTable(
            "folders.jsonl", fields: folderFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultFolderExportPage(after: after) })
        let tag = try await writeTable(
            "tags.jsonl", fields: tagFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultTagExportPage(after: after) })
        let noteTag = try await writeTable(
            "note-tags.jsonl", fields: noteTagFields, into: staging, waitForWork: waitForWork, id: { $0.cursor },
            readPage: { after in try await store.vaultNoteTagExportPage(after: after) })
        let noteAlias = try await writeTable(
            "note-aliases.jsonl", fields: noteAliasFields, into: staging, waitForWork: waitForWork, id: { $0.cursor },
            readPage: { after in try await store.vaultNoteAliasExportPage(after: after) })
        let propertyType = try await writeTable(
            "property-types.jsonl", fields: propertyTypeFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultPropertyTypeExportPage(after: after) })
        let noteProperty = try await writeTable(
            "note-properties.jsonl", fields: notePropertyFields, into: staging, waitForWork: waitForWork,
            id: { $0.cursor },
            readPage: { after in try await store.vaultNotePropertyExportPage(after: after) })
        return [folder, tag, noteTag, noteAlias, propertyType, noteProperty]
    }

    static func writePersonalization(
        from store: LocalStore, into staging: VaultRoot, waitForWork: @Sendable () async throws -> Void
    ) async throws -> [Table] {
        let dictionaryEntry = try await writeTable(
            "dictionary-entries.jsonl", fields: dictionaryEntryFields, into: staging, waitForWork: waitForWork,
            id: { $0.id },
            readPage: { after in try await store.vaultDictionaryEntryExportPage(after: after) })
        let dictionaryAlias = try await writeTable(
            "dictionary-aliases.jsonl", fields: dictionaryAliasFields, into: staging, waitForWork: waitForWork,
            id: { $0.id },
            readPage: { after in try await store.vaultDictionaryAliasExportPage(after: after) })
        let snippet = try await writeTable(
            "snippets.jsonl", fields: snippetFields, into: staging, waitForWork: waitForWork, id: { $0.id },
            readPage: { after in try await store.vaultSnippetExportPage(after: after) })
        return [dictionaryEntry, dictionaryAlias, snippet]
    }

    private static func writeTable<Record: Encodable, Cursor>(
        _ file: String, fields: [Field], into staging: VaultRoot,
        waitForWork: @Sendable () async throws -> Void, id: (Record) -> Cursor,
        readPage: (Cursor?) async throws -> [Record],
        beforeRecord: (Record) async throws -> Void = { _ in }
    ) async throws -> Table {
        try await waitForWork()
        try Task.checkCancellation()
        let output = try newHandle(file, in: staging)
        defer { try? output.close() }
        let encoder = encoder()
        var digest = SHA256()
        var byteCount = 0
        var count = 0
        var after: Cursor?
        while true {
            try await waitForWork()
            try Task.checkCancellation()
            let page = try await readPage(after)
            guard !page.isEmpty else { break }
            for record in page {
                try await waitForWork()
                try Task.checkCancellation()
                try await beforeRecord(record)
                let length = try await VaultWorkTrace.exportUnit(waitForWork: waitForWork) {
                    var line = try encoder.encode(record)
                    line.append(10)
                    try output.write(contentsOf: line)
                    digest.update(data: line)
                    return line.count
                }
                byteCount += length
                count += 1
                VaultWorkTrace.count(.records)
                VaultWorkTrace.count(.jsonlBytes, by: length)
            }
            after = page.last.map(id)
        }
        try output.synchronize()
        return Table(
            file: file, count: count, byteCount: byteCount,
            sha256: digest.finalize().map { String(format: "%02x", $0) }.joined(), fields: fields)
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

    private static let noteFields = [
        Field(name: "id", meaning: "Stable note identifier"),
        Field(name: "title", meaning: "Optional current title"),
        Field(name: "body", meaning: "Current Markdown body"),
        Field(name: "createdAt", meaning: "Creation time in UTC"),
        Field(name: "currentVersionID", meaning: "Optional identifier in note-versions.jsonl"),
        Field(name: "folderID", meaning: "Optional identifier in folders.jsonl"),
        Field(name: "dailyDate", meaning: "Optional local date of a daily note in YYYY-MM-DD form"),
        Field(name: "template", meaning: "Whether the note is a template"),
        Field(name: "sourceID", meaning: "Optional import source identifier"),
        Field(name: "sourceEntryID", meaning: "Optional source membership identifier"),
        Field(name: "origin", meaning: "Note, import, or clipping"),
        Field(name: "taint", meaning: "Provenance runs with half-open UTF-16 ranges"),
    ]

    private static let versionFields = [
        Field(name: "id", meaning: "Stable retained version identifier"),
        Field(name: "noteID", meaning: "Owning identifier in notes.jsonl"),
        Field(name: "createdAt", meaning: "Version time in UTC"),
        Field(name: "name", meaning: "Optional owner-assigned version name"),
        Field(name: "body", meaning: "Retained Markdown body"),
        Field(name: "sourceID", meaning: "Optional import source identifier of the note"),
        Field(name: "provenance", meaning: "Optional import provenance of this version"),
        Field(name: "taint", meaning: "Provenance runs with half-open UTF-16 ranges"),
    ]

    private static let noteLinkFields = [
        Field(name: "noteID", meaning: "Source identifier in notes.jsonl"),
        Field(name: "versionID", meaning: "Source identifier in note-versions.jsonl"),
        Field(name: "targetNoteID", meaning: "Target identifier in notes.jsonl for a note link"),
        Field(
            name: "targetAttachmentID", meaning: "Target identifier in note-attachments.jsonl for an attachment embed"),
        Field(name: "start", meaning: "Start of the complete occurrence in the version body, in UTF-16 units"),
        Field(name: "end", meaning: "Exclusive end of the complete occurrence in the version body, in UTF-16 units"),
        Field(name: "anchor", meaning: "Optional authored target anchor"),
        Field(name: "type", meaning: "Link, embed, or link-valued property relationship type"),
        Field(name: "taint", meaning: "Provenance classification of this occurrence"),
    ]

    private static let nativeAttachmentFields = [
        Field(name: "id", meaning: "Stable attachment identifier"),
        Field(name: "noteID", meaning: "Canonical owner or referencing identifier in notes.jsonl"),
        Field(name: "name", meaning: "Stored attachment display name"),
        Field(name: "contentType", meaning: "Supported MIME type of the original bytes"),
        Field(name: "byteCount", meaning: "Exact original payload size in bytes"),
        Field(name: "sha256", meaning: "SHA-256 of the exact original payload"),
        Field(name: "taint", meaning: "Provenance classification of the attachment"),
        Field(name: "payloadPath", meaning: "Bundle-relative path to the attachment payload"),
    ]

    private static let sourceFields = [
        Field(name: "id", meaning: "Stable import source identifier"),
        Field(name: "kind", meaning: "Import kind"),
        Field(name: "createdAt", meaning: "Import creation time in UTC"),
    ]

    private static let sourceAssetFields = [
        Field(name: "id", meaning: "Stable opaque asset identifier"),
        Field(name: "sourceID", meaning: "Owning identifier in sources.jsonl"),
        Field(name: "kind", meaning: "Original format, canvas or base"),
        Field(name: "originalRelativeName", meaning: "Validated original name for manual restoration"),
        Field(name: "byteCount", meaning: "Exact original payload size in bytes"),
        Field(name: "sha256", meaning: "SHA-256 of the exact original payload"),
        Field(name: "payloadPath", meaning: "Bundle-relative path to the inert payload file"),
    ]

    private static let folderFields = [
        Field(name: "id", meaning: "Stable folder identifier"),
        Field(name: "parentID", meaning: "Optional parent identifier in folders.jsonl"),
        Field(name: "name", meaning: "Folder name"),
        Field(name: "createdAt", meaning: "Creation time in UTC"),
    ]

    private static let tagFields = [
        Field(name: "id", meaning: "Stable tag identifier"),
        Field(name: "path", meaning: "Canonical nested tag path"),
        Field(name: "createdAt", meaning: "Creation time in UTC"),
    ]

    private static let noteTagFields = [
        Field(name: "noteID", meaning: "Identifier in notes.jsonl"),
        Field(name: "tagID", meaning: "Identifier in tags.jsonl"),
    ]

    private static let noteAliasFields = [
        Field(name: "noteID", meaning: "Identifier in notes.jsonl"),
        Field(name: "alias", meaning: "Current note alias"),
    ]

    private static let propertyTypeFields = [
        Field(name: "id", meaning: "Stable canonical property identifier"),
        Field(name: "name", meaning: "Registered property name"),
        Field(name: "type", meaning: "Declared property value type"),
    ]

    private static let notePropertyFields = [
        Field(name: "noteID", meaning: "Identifier in notes.jsonl"),
        Field(name: "propertyTypeID", meaning: "Identifier in property-types.jsonl; the value stays in the note body"),
    ]

    private static let dictionaryEntryFields = [
        Field(name: "id", meaning: "Stable dictionary entry identifier"),
        Field(name: "term", meaning: "Owner-managed term"),
        Field(name: "origin", meaning: "Manual or imported"),
        Field(name: "starred", meaning: "Whether the owner starred this term"),
        Field(name: "createdAt", meaning: "Creation time in UTC"),
    ]

    private static let dictionaryAliasFields = [
        Field(name: "id", meaning: "Stable dictionary alias identifier"),
        Field(name: "entryID", meaning: "Identifier in dictionary-entries.jsonl"),
        Field(name: "text", meaning: "Owner-managed alias"),
        Field(name: "origin", meaning: "Manual, imported or explicitly taught"),
    ]

    private static let snippetFields = [
        Field(name: "id", meaning: "Stable snippet identifier"),
        Field(name: "trigger", meaning: "Spoken trigger phrase"),
        Field(name: "expansion", meaning: "Saved snippet template, including unexpanded variables"),
        Field(name: "createdAt", meaning: "Creation time in UTC"),
        Field(name: "updatedAt", meaning: "Last edit time in UTC"),
    ]
}
