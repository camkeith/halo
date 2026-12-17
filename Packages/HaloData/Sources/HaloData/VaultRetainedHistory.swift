import GRDB

public struct VaultRetainedVersion: Sendable {
    public let id: String
    public let noteID: String
    public let createdAt: String
    /// An in-memory grouping key. The pack never writes journal IDs or messages.
    public let changeSequence: Int64?
}

public struct VaultRetainedSidecar: Sendable {
    public let noteID: String
    public let attachmentID: String
}

extension LocalStore {
    public func vaultRetainedVersionPage(
        after id: String? = nil, limit: Int = 128
    ) async throws -> [VaultRetainedVersion] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT note_version.id, note_version.note_id, note_version.created_at,
                      (SELECT MIN(s.seq) FROM change_field f JOIN change_set s ON s.id = f.change_set_id
                       WHERE f.field_name = 'body' AND f.after_version_id = note_version.id) AS change_seq
                    FROM note_version JOIN note n ON n.id = note_version.note_id
                    WHERE note_version.id > ? AND n.trashed_at IS NULL
                      AND (n.current_version_id = note_version.id OR \(NoteHistory.visibleVersionSQL))
                    ORDER BY note_version.id LIMIT ?
                    """, arguments: [id ?? "", limit]
            ).map { row in
                VaultRetainedVersion(
                    id: row["id"], noteID: row["note_id"], createdAt: row["created_at"],
                    changeSequence: row["change_seq"])
            }
        }
    }

    /// An adjacent Apple Notes file without body markup belongs to each retained version of its live note.
    public func vaultRetainedSidecarPage(
        after sidecar: VaultRetainedSidecar? = nil, limit: Int = 128
    ) async throws -> [VaultRetainedSidecar] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT sa.note_id, sa.attachment_id FROM source_attachment sa
                    JOIN note n ON n.id = sa.note_id
                    WHERE sa.sidecar = 1 AND n.trashed_at IS NULL AND (sa.note_id, sa.attachment_id) > (?, ?)
                    ORDER BY sa.note_id, sa.attachment_id LIMIT ?
                    """, arguments: [sidecar?.noteID ?? "", sidecar?.attachmentID ?? "", limit]
            ).map { row in VaultRetainedSidecar(noteID: row["note_id"], attachmentID: row["attachment_id"]) }
        }
    }
}
