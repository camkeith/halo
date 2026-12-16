import Foundation
import GRDB

public enum VaultReviewedLinkTarget: Equatable, Sendable {
    case unresolved
    case note(String)
    case attachment(id: String, name: String, contentType: String)
}

public struct VaultReviewedLinks: Equatable, Sendable {
    public let isImported: Bool
    public let occurrences: [NSRange: VaultReviewedLinkTarget]
}

extension LocalStore {
    /// A nil result means the editor's exact UTF-8 bytes are stale, or the note is unavailable.
    public func vaultReviewedLinks(noteID: String, matching body: String) async throws -> VaultReviewedLinks? {
        let bytes = Data(body.utf8)
        return try await read { db -> VaultReviewedLinks? in
            guard
                let note = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT current_version_id FROM note
                        WHERE id = ? AND trashed_at IS NULL AND CAST(body AS BLOB) = ?
                        """, arguments: [noteID, bytes])
            else { return nil }
            guard try db.tableExists("source_item"),
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM source_item WHERE note_id = ?)", arguments: [noteID]
                ) == true
            else { return VaultReviewedLinks(isImported: false, occurrences: [:]) }

            guard let versionID: String = note["current_version_id"] else {
                return VaultReviewedLinks(isImported: true, occurrences: [:])
            }
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT o.utf16_start, o.utf16_length, target.id AS target_note_id,
                      a.id AS target_attachment_id, a.name, a.content_type
                    FROM source_occurrence o
                    JOIN source_version v ON v.version_id = o.version_id AND v.note_id = ?
                    LEFT JOIN note target ON target.id = o.target_note_id AND target.trashed_at IS NULL
                    LEFT JOIN attachment a ON a.id = o.target_attachment_id
                    WHERE o.version_id = ? ORDER BY o.ordinal
                    """, arguments: [noteID, versionID])
            var occurrences: [NSRange: VaultReviewedLinkTarget] = [:]
            for row in rows {
                let range = NSRange(location: row["utf16_start"], length: row["utf16_length"])
                let note: String? = row["target_note_id"]
                if let note {
                    occurrences[range] = .note(note)
                } else if let id: String = row["target_attachment_id"] {
                    occurrences[range] = .attachment(id: id, name: row["name"], contentType: row["content_type"])
                } else {
                    occurrences[range] = .unresolved
                }
            }
            return VaultReviewedLinks(isImported: true, occurrences: occurrences)
        }
    }
}
