import Darwin
import Foundation
import GRDB

public struct VaultNoteLinkExportRow: Encodable, Equatable, Sendable {
    public let noteID: String
    public let versionID: String
    public let targetNoteID: String?
    public let targetAttachmentID: String?
    public let start: Int
    public let end: Int
    public let anchor: String?
    public let type: String
    public let taint: String
    public let cursor: String

    private enum CodingKeys: String, CodingKey {
        case noteID, versionID, targetNoteID, targetAttachmentID, start, end, anchor, type, taint
    }
}

/// The links of one note version as the library recorded them, one with an empty range or without a target too. An
/// export rewrites links by their ranges, so it first compares all of these with the links the note has.
public struct VaultRecordedLinks: Equatable, Sendable {
    public struct Link: Equatable, Sendable {
        public let range: NSRange
        /// Both targets are nil for a link to nothing, or to a note in Trash.
        public let targetNoteID: String?
        public let targetAttachmentID: String?

        public init(range: NSRange, targetNoteID: String? = nil, targetAttachmentID: String? = nil) {
            self.range = range
            self.targetNoteID = targetNoteID
            self.targetAttachmentID = targetAttachmentID
        }
    }

    public let links: [Link]
    /// The links an import reviewed. The index has no row for one that the review found no target for.
    public let reviewed: [NSRange]
}

public struct VaultNativeAttachmentExportRow: Encodable, Equatable, Sendable {
    public static let payloadDirectory = "note-attachments"

    public let id: String
    public let noteID: String
    public let name: String
    public let contentType: String
    public let byteCount: Int
    public let sha256: String
    public let taint: String
    public let payloadPath: String
}

extension LocalStore {
    private static let vaultNativeContentTypesSQL =
        attachmentContentTypes.sorted().map { "'\($0)'" }.joined(separator: ", ")

    private static let vaultNoteEvidenceJoins = """
        JOIN note_version ON note_version.id = ev.episode_id
        JOIN note n ON n.id = note_version.note_id AND e.src_key = 'note:' || n.id
        """

    private static let vaultNoteLinkTargetJoins = """
        LEFT JOIN graph_node target_node ON target_node.key = e.dst_key AND target_node.kind = 'note'
        LEFT JOIN note target ON target.id = target_node.note_id AND target.trashed_at IS NULL
        LEFT JOIN attachment a ON a.id = substr(e.dst_key, 12) AND e.dst_key GLOB 'attachment:*'
          AND e.type IN ('LINKS_TO', 'EMBEDS') AND a.content_type IN (\(vaultNativeContentTypesSQL))
        """

    private static let vaultNoteLinkTypes = "(e.type IN ('LINKS_TO', 'EMBEDS') OR e.type LIKE 'PROPERTY:%')"

    private static func vaultNoteEvidenceEligibility(currentOnly: Bool) -> String {
        let version =
            currentOnly
            ? "n.current_version_id = note_version.id"
            : "(n.current_version_id = note_version.id OR \(NoteHistory.visibleVersionSQL))"
        return """
            e.layer = 'A' AND e.status = 'accepted' AND ev.episode_kind = 'note_version'
            AND ev.span_start >= 0
            AND n.trashed_at IS NULL AND \(version)
            """
    }

    public func vaultNoteLinkExportPage(
        after: String? = nil, noteID: String? = nil, currentOnly: Bool = false, limit: Int = 32
    ) async throws -> [VaultNoteLinkExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        let eligibility = Self.vaultNoteEvidenceEligibility(currentOnly: currentOnly)
        let filter = noteID == nil ? "" : "AND n.id = ?"
        // A full export pages by the evidence primary key. The episode index would rescan and sort each page.
        let keysetIndex = noteID == nil ? "INDEXED BY sqlite_autoindex_edge_evidence_1" : ""
        var arguments: StatementArguments = [after ?? ""]
        if let noteID { arguments += [noteID] }
        arguments += [limit]
        let parameters = arguments
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT ev.id, n.id AS note_id, note_version.id AS version_id, target.id AS target_note_id,
                      a.id AS target_attachment_id, ev.span_start, ev.span_end, ev.anchor, e.type, ev.taint
                    FROM edge_evidence ev \(keysetIndex) JOIN edge e ON e.id = ev.edge_id
                    \(Self.vaultNoteEvidenceJoins)
                    \(Self.vaultNoteLinkTargetJoins)
                    WHERE ev.id > ? AND \(eligibility) \(filter)
                      AND ev.span_end > ev.span_start AND (target.id IS NOT NULL OR a.id IS NOT NULL)
                      AND \(Self.vaultNoteLinkTypes)
                    ORDER BY ev.id LIMIT ?
                    """, arguments: parameters
            ).map { row in
                VaultNoteLinkExportRow(
                    noteID: row["note_id"], versionID: row["version_id"], targetNoteID: row["target_note_id"],
                    targetAttachmentID: row["target_attachment_id"], start: row["span_start"], end: row["span_end"],
                    anchor: row["anchor"], type: row["type"], taint: row["taint"], cursor: row["id"])
            }
        }
    }

    public func vaultRecordedLinks(versionID: String) async throws -> VaultRecordedLinks {
        try await read { db in
            let links = try Row.fetchAll(
                db.cachedStatement(
                    sql: """
                        SELECT ev.span_start, ev.span_end, target.id AS target_note_id, a.id AS target_attachment_id
                        FROM edge_evidence ev JOIN edge e ON e.id = ev.edge_id
                        \(Self.vaultNoteLinkTargetJoins)
                        WHERE ev.episode_kind = 'note_version' AND ev.episode_id = ?
                          AND e.layer = 'A' AND e.src_key GLOB 'note:?*' AND \(Self.vaultNoteLinkTypes)
                        ORDER BY ev.span_start, ev.span_end, ev.rowid
                        """), arguments: [versionID]
            ).map { row in
                let start: Int = row["span_start"]
                let end: Int = row["span_end"]
                return VaultRecordedLinks.Link(
                    range: NSRange(location: start, length: end - start), targetNoteID: row["target_note_id"],
                    targetAttachmentID: row["target_attachment_id"])
            }
            let reviewed = try Row.fetchAll(
                db.cachedStatement(
                    sql: """
                        SELECT utf16_start, utf16_length FROM source_occurrence WHERE version_id = ? ORDER BY ordinal
                        """), arguments: [versionID]
            ).map { NSRange(location: $0["utf16_start"], length: $0["utf16_length"]) }
            return VaultRecordedLinks(links: links, reviewed: reviewed)
        }
    }

    public func vaultNativeAttachmentExportPage(
        after: String? = nil, currentOnly: Bool = false, limit: Int = 32
    ) async throws -> [VaultNativeAttachmentExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        let eligibility = Self.vaultNoteEvidenceEligibility(currentOnly: currentOnly)
        let types = Self.vaultNativeContentTypesSQL
        return try await read { db in
            let sidecar =
                try db.tableExists("source_attachment")
                ? """
                (SELECT MIN(source_note.id) FROM source_attachment sa
                  JOIN note source_note ON source_note.id = sa.note_id
                  WHERE sa.attachment_id = a.id AND sa.sidecar = 1 AND source_note.trashed_at IS NULL)
                """
                : "NULL"
            return try Row.fetchAll(
                db,
                sql: """
                    WITH candidates AS (
                      SELECT a.id, a.name, a.content_type, a.byte_count, a.sha256, a.taint,
                        CASE WHEN owner.trashed_at IS NULL THEN owner.id END AS owner_id,
                        \(sidecar) AS sidecar_note_id,
                        (SELECT MIN(n.id) FROM edge e JOIN edge_evidence ev ON ev.edge_id = e.id
                          \(Self.vaultNoteEvidenceJoins)
                          WHERE e.dst_key = 'attachment:' || a.id AND e.type IN ('LINKS_TO', 'EMBEDS') AND \(eligibility)
                            -- An empty legacy range still identifies the file, but cannot place a link.
                            AND ev.span_end >= ev.span_start
                        ) AS reference_id
                      FROM attachment a JOIN note owner ON owner.id = a.note_id
                      WHERE a.id > ? AND a.content_type IN (\(types))
                    )
                    SELECT c.id, c.name, c.content_type, c.byte_count, c.sha256, c.taint,
                      coalesce(c.owner_id, c.reference_id, c.sidecar_note_id) AS note_id
                    FROM candidates c
                    WHERE c.reference_id IS NOT NULL OR c.sidecar_note_id IS NOT NULL
                    ORDER BY c.id LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                let id: String = row["id"]
                return VaultNativeAttachmentExportRow(
                    id: id, noteID: row["note_id"], name: row["name"], contentType: row["content_type"],
                    byteCount: row["byte_count"], sha256: row["sha256"], taint: row["taint"],
                    payloadPath: "\(VaultNativeAttachmentExportRow.payloadDirectory)/\(id).bin")
            }
        }
    }

    /// Opens the sealed attachment under store exclusivity and decrypts outside it.
    public func vaultNativeAttachmentBytes(
        id: String, waitForWork: @Sendable () async throws -> Void = {}
    ) async throws -> Data? {
        guard Self.isNoteAttachmentName(id) else { throw StoreError.invalidPath }
        try await waitForWork()
        let input = try await exclusive {
            let row = try await self.read { db -> (Data, Int)? in
                guard
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT file_key, byte_count FROM attachment
                            WHERE id = ? AND relative_path = 'Attachments/' || id
                              AND content_type IN (\(Self.vaultNativeContentTypesSQL))
                            """, arguments: [id])
                else { return nil }
                return (row["file_key"], row["byte_count"])
            }
            guard let (key, count) = row else { return nil as (FileHandle, Data, Int)? }
            guard (0...Self.attachmentByteLimit).contains(count) else { throw StoreError.fileSystem }
            let handle = try AskAttachmentCleanup.withDirectory(at: self.root) { directory in
                let fd = openat(directory, id, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { throw StoreError.fileSystem }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                    info.st_size == count + 28
                else { throw StoreError.fileSystem }
                return file
            }
            guard let handle else { throw StoreError.fileSystem }
            return (handle, key, count)
        }
        guard let (file, key, count) = input else { return nil }
        return try await Self.readVaultFile(file, id: id, key: key, count: count, waitForWork: waitForWork)
    }
}
