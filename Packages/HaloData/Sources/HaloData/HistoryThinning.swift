import Foundation
import GRDB

/// Bytes of referenced section blobs against the history cap. A nil cap is `defaultCap`.
public struct StorageReport: Equatable, Sendable {
    public var referencedBlobBytes: Int
    public var capBytes: Int
    public var overCap: Bool
    public var pinnedBlobBytes: Int
    public var unpinnedBlobBytes: Int
}

/// Horizon, then the storage cap. Pins are `pin_until` on a change set, not a fake section reference.
enum HistoryThinning {
    /// 2 GiB. `2 << 30` is 2147483648.
    static let defaultCap = 2 << 30

    struct Outcome {
        var report: StorageReport
        var dropped: Int
        var pinnedVersions: Int
    }

    /// Deletes unpinned versions outside the horizon, then oldest unpinned non-current versions while over the cap.
    /// Versions the horizon keeps can still be dropped by the cap. The current version and a pinned version stay.
    static func apply(_ db: Database, at instant: String, capBytes: Int) throws -> Outcome {
        guard let date = StoreTime.date(from: instant) else { throw StoreError.invalidJournal }
        let day: TimeInterval = 86_400
        let cutoff24 = StoreTime.string(from: date.addingTimeInterval(-day))
        let cutoff30 = StoreTime.string(from: date.addingTimeInterval(-30 * day))
        let before = try count(db, "SELECT COUNT(*) FROM note_version")
        // Arguments: young cutoff, hourly cutoff, daily cutoff, pin instant.
        let horizonArguments: StatementArguments = [cutoff24, cutoff30, cutoff30, instant]
        try GraphLifecycle.removeNoteVersions(db, matching: horizonVictimsSQL, arguments: horizonArguments)
        try db.execute(sql: "DELETE FROM note_version WHERE id IN (\(horizonVictimsSQL))", arguments: horizonArguments)
        var dropped = before - (try count(db, "SELECT COUNT(*) FROM note_version"))
        while try referencedBytes(db) > capBytes {
            guard let victim = try String.fetchOne(db, sql: victimSQL, arguments: [instant]) else { break }
            try GraphLifecycle.removeNoteVersions(db, matching: "SELECT ?", arguments: [victim])
            try db.execute(sql: "DELETE FROM note_version WHERE id = ?", arguments: [victim])
            dropped += 1
        }
        try expireMissing(db)
        try MemorySources.dropPlaces(db)
        let report = try report(db, at: instant, capBytes: capBytes)
        let pinnedVersions = try count(
            db,
            "SELECT COUNT(*) FROM note_version WHERE \(pinnedExists(versionColumn: "note_version.id"))",
            arguments: [instant]
        )
        return Outcome(report: report, dropped: dropped, pinnedVersions: pinnedVersions)
    }

    static func report(_ db: Database, at instant: String, capBytes: Int) throws -> StorageReport {
        let referenced = try referencedBytes(db)
        let pinned = try pinnedBytes(db, at: instant)
        return StorageReport(
            referencedBlobBytes: referenced,
            capBytes: capBytes,
            overCap: referenced > capBytes,
            pinnedBlobBytes: pinned,
            unpinnedBlobBytes: referenced - pinned
        )
    }

    /// Latest version at or before `instant`. Does not read `note.body`. No such version returns nil.
    static func noteText(_ db: Database, noteID: String, asOf instant: String) throws -> String? {
        guard
            let versionID = try String.fetchOne(
                db,
                sql: """
                    SELECT id FROM note_version
                    WHERE note_id = ? AND created_at <= ?
                    ORDER BY created_at DESC, id DESC
                    LIMIT 1
                    """,
                arguments: [noteID, instant]
            )
        else { return nil }
        return try SectionManifest.body(db, versionID: versionID)
    }

    private static let horizonVictimsSQL = """
        SELECT id FROM note_version
        WHERE NOT (
          id IN (SELECT current_version_id FROM note WHERE current_version_id IS NOT NULL)
          OR created_at > ?
          OR id IN (
            SELECT id FROM (
              SELECT id,
                ROW_NUMBER() OVER (
                  PARTITION BY note_id, substr(created_at, 1, 13)
                  ORDER BY created_at DESC, id DESC
                ) AS nth
              FROM note_version
              WHERE created_at > ?
            )
            WHERE nth = 1
          )
          OR id IN (
            SELECT id FROM (
              SELECT id,
                ROW_NUMBER() OVER (
                  PARTITION BY note_id, substr(created_at, 1, 10)
                  ORDER BY created_at DESC, id DESC
                ) AS nth
              FROM note_version
              WHERE created_at <= ?
            )
            WHERE nth = 1
          )
          OR \(pinnedExists(versionColumn: "note_version.id"))
        )
        """

    private static let victimSQL = """
        SELECT id FROM note_version
        WHERE NOT EXISTS (
          SELECT 1 FROM note WHERE note.current_version_id = note_version.id
        )
        AND NOT \(pinnedExists(versionColumn: "note_version.id"))
        ORDER BY created_at, id
        LIMIT 1
        """

    /// A change set that is not a tombstone and whose pin is still after the instant.
    private static func pinnedExists(versionColumn: String) -> String {
        """
        EXISTS (
          SELECT 1 FROM change_field
          JOIN change_set ON change_set.id = change_field.change_set_id
          WHERE change_set.undo_state != 'tombstone'
            AND change_set.pin_until > ?
            AND (
              change_field.before_version_id = \(versionColumn)
              OR change_field.after_version_id = \(versionColumn)
            )
        )
        """
    }

    private static func expireMissing(_ db: Database) throws {
        try db.execute(
            sql: """
                UPDATE change_set
                SET undo_state = 'expired'
                WHERE undo_state = 'available'
                  AND id IN (
                    SELECT change_set_id FROM change_field
                    WHERE (
                      before_version_id IS NOT NULL
                      AND NOT EXISTS (
                        SELECT 1 FROM note_version WHERE note_version.id = change_field.before_version_id
                      )
                    ) OR (
                      after_version_id IS NOT NULL
                      AND NOT EXISTS (
                        SELECT 1 FROM note_version WHERE note_version.id = change_field.after_version_id
                      )
                    )
                  )
                """
        )
    }

    private static func referencedBytes(_ db: Database) throws -> Int {
        try count(
            db,
            """
            SELECT COALESCE(SUM(stored_bytes), 0) FROM section_blob
            WHERE EXISTS (
              SELECT 1 FROM note_version_section WHERE section_hash = section_blob.hash
            )
            """
        )
    }

    private static func pinnedBytes(_ db: Database, at instant: String) throws -> Int {
        try count(
            db,
            """
            SELECT COALESCE(SUM(stored_bytes), 0) FROM section_blob
            WHERE hash IN (
              SELECT section_hash FROM note_version_section
              WHERE version_id IN (
                SELECT id FROM note_version
                WHERE \(pinnedExists(versionColumn: "note_version.id"))
              )
            )
            """,
            arguments: [instant]
        )
    }

    private static func count(_ db: Database, _ sql: String, arguments: StatementArguments = []) throws -> Int {
        try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0
    }
}
