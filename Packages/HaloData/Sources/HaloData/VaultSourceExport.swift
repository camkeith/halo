import Foundation
import GRDB

public struct VaultSourceExportRow: Encodable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let createdAt: String
}

public struct VaultSourceAssetExportRow: Encodable, Equatable, Sendable {
    public let id: String
    public let sourceID: String
    public let kind: VaultSourceAsset.Kind
    public let originalRelativeName: String
    public let byteCount: Int
    public let sha256: String
    public let payloadPath: String

    public static let payloadDirectory = "opaque-assets"
}

extension LocalStore {
    public func vaultSourceExportPage(after id: String? = nil, limit: Int = 32) async throws -> [VaultSourceExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT s.id, s.kind, s.created_at FROM source s
                    WHERE s.id > ? AND (
                        EXISTS (
                            SELECT 1 FROM source_item i JOIN note n ON n.id = i.note_id
                            WHERE i.source_id = s.id AND n.trashed_at IS NULL
                        )
                        OR EXISTS (SELECT 1 FROM source_asset a WHERE a.source_id = s.id)
                    )
                    ORDER BY s.id LIMIT ?
                    """, arguments: [id ?? "", limit]
            ).map {
                VaultSourceExportRow(id: $0["id"], kind: $0["kind"], createdAt: $0["created_at"])
            }
        }
    }

    public func vaultSourceAssetExportPage(
        after id: String? = nil, limit: Int = 32
    ) async throws -> [VaultSourceAssetExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, source_id, kind, original_relative_name, byte_count, sha256
                    FROM source_asset WHERE id > ? ORDER BY id LIMIT ?
                    """, arguments: [id ?? "", limit]
            ).map { row in
                let id: String = row["id"]
                let digest: String = row["sha256"]
                guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id,
                    let kind = VaultSourceAsset.Kind(rawValue: row["kind"]),
                    digest.utf8.count == 64,
                    digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
                else { throw StoreError.invalidAttachment }
                return VaultSourceAssetExportRow(
                    id: id, sourceID: row["source_id"], kind: kind, originalRelativeName: row["original_relative_name"],
                    byteCount: row["byte_count"], sha256: digest,
                    payloadPath: "\(VaultSourceAssetExportRow.payloadDirectory)/\(id).bin")
            }
        }
    }
}
