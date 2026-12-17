import GRDB

/// Why a derived-data handler is being asked to drop its copy of a note.
public enum DerivedDataEvent: Equatable, Sendable {
    /// The note row is about to be deleted. Pins do not keep a version.
    case purge
    /// Older versions are being removed. The current body stays.
    case removeHistory
}

/// A later feature registers one of these so a purge can clear its copy of a note.
/// `apply` runs inside the caller's transaction and must not open another database connection.
public protocol DerivedDataHandler: Sendable {
    var kind: String { get }
    func apply(event: DerivedDataEvent, noteID: String, db: Database) throws
}

/// Drops note versions. Registered when the store opens, ahead of any handler a caller adds after that.
struct JournalDerivedData: DerivedDataHandler {
    let kind = "journal"

    func apply(event: DerivedDataEvent, noteID: String, db: Database) throws {
        try GraphLifecycle.removeNote(db, id: noteID, keepingCurrent: event == .removeHistory)
        switch event {
        case .purge:
            try db.execute(sql: "DELETE FROM note_version WHERE note_id = ?", arguments: [noteID])
        case .removeHistory:
            // `IS NOT` keeps the current version when the id is set, and drops every version when it is null.
            try db.execute(
                sql: """
                    DELETE FROM note_version
                    WHERE note_id = ?
                      AND id IS NOT (
                        SELECT current_version_id FROM note WHERE id = ?
                      )
                    """,
                arguments: [noteID, noteID]
            )
        }
    }
}
