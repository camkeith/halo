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
    private static let vaultDictationScope =
        "d.id > ? AND d.state = 'done' AND d.trashed_at IS NULL AND d.expires_at > ?"

    /// Take a finite snapshot before the export generation. A session awaiting its outcome
    /// may still be discarded for a secure field, so never export it before settlement.
    public func prepareVaultDictationExport() async throws {
        guard let journal = dictationJournalDatabase else { return }
        let ids = try await journalExclusive("exportFence") {
            try await journal.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM dictation WHERE state = 'untranscribed'
                        OR (state = 'done' AND outcome IS NOT NULL) ORDER BY rowid
                        """)
            }
        }
        for id in ids {
            try Task.checkCancellation()
            try await publishDictation(id: id, expected: journal)
        }
    }

    /// Time alone can invalidate a snapshot before the next retention sweep.
    public func vaultDictationExportExpiry(at time: Date) async throws -> Date? {
        try await read { db in
            guard
                let expiry = try String.fetchOne(
                    db, sql: "SELECT MIN(d.expires_at) FROM dictation d WHERE \(Self.vaultDictationScope)",
                    arguments: ["", StoreTime.string(from: time)])
            else { return nil }
            guard let date = StoreTime.date(from: expiry) else { throw StoreError.invalidQuery }
            return date
        }
    }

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
                    WHERE \(Self.vaultDictationScope)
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
