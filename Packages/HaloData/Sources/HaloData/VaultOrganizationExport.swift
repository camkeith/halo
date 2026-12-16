import GRDB

public struct VaultNoteMembershipCursor: Sendable {
    let noteID: String
    let key: String
}

public enum VaultOrganizationExport {
    public struct Folder: Encodable, Sendable {
        public let id: String
        public let parentID: String?
        public let name: String
        public let createdAt: String
    }

    public struct Tag: Encodable, Sendable {
        public let id: String
        public let path: String
        public let createdAt: String
    }

    public struct NoteTag: Encodable, Sendable {
        public let noteID: String
        public let tagID: String

        public var cursor: VaultNoteMembershipCursor { VaultNoteMembershipCursor(noteID: noteID, key: tagID) }
    }

    public struct NoteAlias: Encodable, Sendable {
        public let noteID: String
        public let alias: String
        let aliasKey: String

        private enum CodingKeys: String, CodingKey { case noteID, alias }

        public var cursor: VaultNoteMembershipCursor { VaultNoteMembershipCursor(noteID: noteID, key: aliasKey) }
    }

    public struct PropertyType: Encodable, Sendable {
        public let id: String
        public let name: String
        public let type: String
    }

    public struct NoteProperty: Encodable, Sendable {
        public let noteID: String
        public let propertyTypeID: String

        public var cursor: VaultNoteMembershipCursor { VaultNoteMembershipCursor(noteID: noteID, key: propertyTypeID) }
    }

}

public enum VaultPersonalizationExport {
    public struct DictionaryEntry: Encodable, Sendable {
        public let id: String
        public let term: String
        public let origin: String
        public let starred: Bool
        public let createdAt: String
    }

    public struct DictionaryAlias: Encodable, Sendable {
        public let id: String
        public let entryID: String
        public let text: String
        public let origin: String
    }

    public struct Snippet: Encodable, Sendable {
        public let id: String
        public let trigger: String
        public let expansion: String
        public let createdAt: String
        public let updatedAt: String
    }

}

extension LocalStore {
    public func vaultFolderExportPage(
        after: String? = nil, limit: Int = 32
    ) async throws -> [VaultOrganizationExport.Folder] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, parent_id, name, created_at
                    FROM folder WHERE id > ?
                    ORDER BY id LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                VaultOrganizationExport.Folder(
                    id: row["id"], parentID: row["parent_id"], name: row["name"], createdAt: row["created_at"])
            }
        }
    }

    public func vaultTagExportPage(
        after: String? = nil, limit: Int = 32
    ) async throws -> [VaultOrganizationExport.Tag] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT t.id, t.path, t.created_at
                    FROM tag t WHERE t.id > ? AND EXISTS (
                      SELECT 1 FROM note_tag m JOIN note n ON n.id = m.note_id
                      WHERE m.tag_id = t.id AND n.trashed_at IS NULL
                    )
                    ORDER BY t.id LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                VaultOrganizationExport.Tag(id: row["id"], path: row["path"], createdAt: row["created_at"])
            }
        }
    }

    public func vaultNoteTagExportPage(
        after: VaultNoteMembershipCursor? = nil, limit: Int = 32
    ) async throws -> [VaultOrganizationExport.NoteTag] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT m.note_id, m.tag_id
                    FROM note_tag m JOIN note n ON n.id = m.note_id
                    WHERE (m.note_id, m.tag_id) > (?, ?) AND n.trashed_at IS NULL
                    ORDER BY m.note_id, m.tag_id LIMIT ?
                    """, arguments: [after?.noteID ?? "", after?.key ?? "", limit]
            ).map { row in
                VaultOrganizationExport.NoteTag(noteID: row["note_id"], tagID: row["tag_id"])
            }
        }
    }

    public func vaultNoteAliasExportPage(
        after: VaultNoteMembershipCursor? = nil, limit: Int = 32
    ) async throws -> [VaultOrganizationExport.NoteAlias] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT a.note_id, a.alias_key, a.alias
                    FROM note_alias a JOIN note n ON n.id = a.note_id
                    WHERE (a.note_id, a.alias_key) > (?, ?) AND n.trashed_at IS NULL
                    ORDER BY a.note_id, a.alias_key LIMIT ?
                    """, arguments: [after?.noteID ?? "", after?.key ?? "", limit]
            ).map { row in
                VaultOrganizationExport.NoteAlias(
                    noteID: row["note_id"], alias: row["alias"], aliasKey: row["alias_key"])
            }
        }
    }

    public func vaultPropertyTypeExportPage(
        after: String? = nil, limit: Int = 32
    ) async throws -> [VaultOrganizationExport.PropertyType] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT p.name_key, p.name, p.type
                    FROM property_type p WHERE p.name_key > ? AND EXISTS (
                      SELECT 1 FROM note_property m JOIN note n ON n.id = m.note_id
                      WHERE m.name_key = p.name_key AND n.trashed_at IS NULL
                    )
                    ORDER BY p.name_key LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                VaultOrganizationExport.PropertyType(id: row["name_key"], name: row["name"], type: row["type"])
            }
        }
    }

    public func vaultNotePropertyExportPage(
        after: VaultNoteMembershipCursor? = nil, limit: Int = 32
    ) async throws -> [VaultOrganizationExport.NoteProperty] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT m.note_id, m.name_key
                    FROM note_property m JOIN note n ON n.id = m.note_id
                    JOIN property_type p ON p.name_key = m.name_key
                    WHERE (m.note_id, m.name_key) > (?, ?) AND n.trashed_at IS NULL
                    ORDER BY m.note_id, m.name_key LIMIT ?
                    """, arguments: [after?.noteID ?? "", after?.key ?? "", limit]
            ).map { row in
                VaultOrganizationExport.NoteProperty(noteID: row["note_id"], propertyTypeID: row["name_key"])
            }
        }
    }

    public func vaultDictionaryEntryExportPage(
        after: String? = nil, limit: Int = 32
    ) async throws -> [VaultPersonalizationExport.DictionaryEntry] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, term, source, starred, created_at
                    FROM dictionary_entry
                    WHERE id > ? AND trashed_at IS NULL AND source IN ('manual', 'imported')
                    ORDER BY id LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                VaultPersonalizationExport.DictionaryEntry(
                    id: row["id"], term: row["term"], origin: row["source"], starred: row["starred"],
                    createdAt: row["created_at"])
            }
        }
    }

    public func vaultDictionaryAliasExportPage(
        after: String? = nil, limit: Int = 32
    ) async throws -> [VaultPersonalizationExport.DictionaryAlias] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT a.id, a.entry_id, a.text,
                      CASE WHEN a.source = 'learned' THEN 'taught' ELSE a.source END AS origin
                    FROM dictionary_alias a JOIN dictionary_entry e ON e.id = a.entry_id
                    WHERE a.id > ? AND a.trashed_at IS NULL AND e.trashed_at IS NULL
                      AND e.source IN ('manual', 'imported')
                      AND (a.source IN ('manual', 'imported') OR (a.source = 'learned' AND a.learned_via = 'teach'))
                    ORDER BY a.id LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                VaultPersonalizationExport.DictionaryAlias(
                    id: row["id"], entryID: row["entry_id"], text: row["text"], origin: row["origin"])
            }
        }
    }

    public func vaultSnippetExportPage(
        after: String? = nil, limit: Int = 32
    ) async throws -> [VaultPersonalizationExport.Snippet] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, trigger_phrase, expansion, created_at, updated_at
                    FROM snippet WHERE id > ? AND trashed_at IS NULL
                    ORDER BY id LIMIT ?
                    """, arguments: [after ?? "", limit]
            ).map { row in
                VaultPersonalizationExport.Snippet(
                    id: row["id"], trigger: row["trigger_phrase"], expansion: row["expansion"],
                    createdAt: row["created_at"], updatedAt: row["updated_at"])
            }
        }
    }

}
