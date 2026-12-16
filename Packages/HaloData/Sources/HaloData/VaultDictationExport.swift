import Foundation
import GRDB

/// The fields approved for one retained dictation in the v1 portable JSONL export.
public struct VaultDictationExportRow: Encodable, Equatable, Sendable {
    public let id: String
    public let createdAt: String
    public let timeZoneOffsetMinutes: Int?
    public let text: String
    public let correction: String?
    public let origin = "dictation"
    public let taint = TaintLabel.firstParty.rawValue
}

extension LocalStore {
    /// Reads one page of eligible rows. The caller serializes final publication with source invalidation.
    public func vaultDictationExportPage(
        after id: String? = nil, limit: Int = 128, at time: Date
    ) async throws -> [VaultDictationExportRow] {
        guard (1...128).contains(limit) else { throw StoreError.invalidQuery }
        let now = StoreTime.string(from: time)
        return try await read { db in
            let shownText = LibrarySearch.copyTextSQL("d")
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT d.id, d.created_at, d.created_at_fraction, d.tz_offset_min,
                      \(shownText) AS shown_text, d.corrected_text IS NOT NULL AS corrected
                    FROM dictation d
                    WHERE d.id > ? AND d.state = 'done' AND d.trashed_at IS NULL AND d.expires_at > ?
                    ORDER BY d.id
                    LIMIT ?
                    """, arguments: [id ?? "", now, limit])
            return try rows.map { row in
                let started = try Self.dictationStartDate(row)
                let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                let text: String = row["shown_text"]
                let corrected: Bool = row["corrected"]
                return VaultDictationExportRow(
                    id: row["id"], createdAt: format.format(started),
                    timeZoneOffsetMinutes: row["tz_offset_min"], text: text, correction: corrected ? text : nil)
            }
        }
    }
}
