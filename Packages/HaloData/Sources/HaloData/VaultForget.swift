import GRDB

public struct VaultForgetPreview: Equatable, Sendable {
    fileprivate struct Member: Equatable, Sendable {
        let id: String
        let currentVersionID: String?
        let title: String?
        let trashedAt: String?
    }

    public let sourceID: String
    fileprivate let status: String
    fileprivate let createdAt: String
    fileprivate let members: [Member]
    fileprivate let versionIDs: [String]
    fileprivate let assetIDs: [String]

    public var noteIDs: [String] { members.map(\.id) }
    public var noteCount: Int { members.count }
    /// Without the current version of each note.
    public var earlierVersionCount: Int { Set(versionIDs).subtracting(members.compactMap(\.currentVersionID)).count }
    public var opaqueAssetCount: Int { assetIDs.count }
}

public enum VaultForgetResult: Equatable, Sendable {
    case missing
    case changed(VaultForgetPreview)
    case forgotten(noteIDs: [String], cleanupPending: Bool)
}

extension LocalStore {
    public func vaultForgetPreview(sourceID: String) async throws -> VaultForgetPreview? {
        try await read { db in try Self.vaultForgetPreview(db, sourceID: sourceID) }
    }

    public func forgetVaultSource(confirming preview: VaultForgetPreview) async throws -> VaultForgetResult {
        let handlers = derivedHandlers
        return try await exclusiveWithGraphWithdrawal {
            let result = try await self.write { db -> VaultForgetResult in
                guard let current = try Self.vaultForgetPreview(db, sourceID: preview.sourceID) else {
                    return .missing
                }
                guard current == preview else { return .changed(current) }
                let ids = current.members.map(\.id)
                try ChangeJournal.purgeNotes(db, noteIDs: ids, handlers: handlers)
                try db.execute(sql: "DELETE FROM source WHERE id = ?", arguments: [preview.sourceID])
                return .forgotten(noteIDs: ids, cleanupPending: false)
            }
            guard case .forgotten(let ids, _) = result else { return result }
            do {
                try await self.requireFullTruncate()
                try await self.sweepAttachmentFiles(requireLease: true)
                return result
            } catch {
                return .forgotten(noteIDs: ids, cleanupPending: true)
            }
        }
    }

    private static func vaultForgetPreview(_ db: Database, sourceID: String) throws -> VaultForgetPreview? {
        guard
            let source = try Row.fetchOne(
                db, sql: "SELECT status, created_at FROM source WHERE id = ?", arguments: [sourceID])
        else { return nil }
        let members = try Row.fetchAll(
            db,
            sql: """
                SELECT n.id, n.current_version_id, n.title, n.trashed_at FROM source_item i JOIN note n ON n.id = i.note_id
                WHERE i.source_id = ? ORDER BY n.id
                """, arguments: [sourceID]
        ).map {
            VaultForgetPreview.Member(
                id: $0["id"], currentVersionID: $0["current_version_id"], title: $0["title"],
                trashedAt: $0["trashed_at"])
        }
        let versions = try String.fetchAll(
            db,
            sql: """
                SELECT note_version.id FROM source_item i
                JOIN note_version ON note_version.note_id = i.note_id
                JOIN note n ON n.id = i.note_id
                WHERE i.source_id = ? AND (n.current_version_id = note_version.id OR \(NoteHistory.visibleVersionSQL))
                ORDER BY note_version.id
                """, arguments: [sourceID])
        let assets = try String.fetchAll(
            db, sql: "SELECT id FROM source_asset WHERE source_id = ? ORDER BY id", arguments: [sourceID])
        return VaultForgetPreview(
            sourceID: sourceID, status: source["status"], createdAt: source["created_at"], members: members,
            versionIDs: versions, assetIDs: assets)
    }
}
