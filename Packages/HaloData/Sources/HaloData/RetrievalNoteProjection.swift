import Foundation
import GRDB

/// One retained version, read in the caller's transaction. Identical hashes can have different spans and provenance.
struct RetrievalNoteProjection: Sendable {
    struct Piece: Sendable {
        let ordinal: Int
        let hash: String
        let text: String
        let firstWrittenAt: String
        let bodyRange: Range<Int>
        /// Piece-relative UTF-16 offsets. Unmarked units are first-party.
        let runs: [TaintRun]

        var taint: TaintLabel {
            if runs.contains(where: { $0.label == .thirdParty }) { return .thirdParty }
            return runs.isEmpty ? .firstParty : .mixed
        }
    }

    let noteID: String
    let versionID: String
    let sourceRevision: Int
    let createdAt: String
    let isCurrent: Bool
    let pieces: [Piece]

    static func read(
        _ db: Database, noteID: String, versionID: String, mayProceed: () -> Bool = { true }
    ) throws -> Self? {
        guard let version = try source(db, noteID: noteID, versionID: versionID) else { return nil }
        let current: String? = version["current_version_id"]
        let runs = try TaintRuns.load(db, versionID: versionID).sorted { $0.start < $1.start }
        var previousEnd = 0
        for run in runs {
            guard run.start >= previousEnd, run.end > run.start, run.label != .firstParty else {
                throw StoreError.invalidJournal
            }
            previousEnd = run.end
        }

        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT s.ordinal, s.section_hash, seen.first_written_at
                FROM note_version_section s
                LEFT JOIN section_seen seen ON seen.note_id = s.note_id AND seen.section_hash = s.section_hash
                  AND seen.note_id = ?
                WHERE s.version_id = ? ORDER BY s.ordinal
                """, arguments: [noteID, versionID])
        var pieces: [Piece] = []
        var offset = 0
        var runIndex = 0
        while let row = try rows.next() {
            try Task.checkCancellation()
            guard mayProceed() else { throw RetrievalProjectionParked() }
            let ordinal: Int = row["ordinal"]
            guard ordinal == pieces.count, let firstWrittenAt: String = row["first_written_at"] else {
                throw StoreError.invalidJournal
            }
            let hash: String = row["section_hash"]
            let text = try SectionManifest.pieceText(db, hash: hash)
            let end = offset + text.utf16.count
            var clipped: [TaintRun] = []
            while runIndex < runs.count, runs[runIndex].start < end {
                let run = runs[runIndex]
                clipped.append(
                    TaintRun(start: max(run.start, offset) - offset, end: min(run.end, end) - offset, label: run.label))
                if run.end > end { break }
                runIndex += 1
            }
            pieces.append(
                Piece(
                    ordinal: ordinal, hash: hash, text: text, firstWrittenAt: firstWrittenAt,
                    bodyRange: offset..<end, runs: clipped))
            offset = end
        }
        guard previousEnd <= offset else { throw StoreError.invalidJournal }
        return Self(
            noteID: noteID, versionID: versionID, sourceRevision: version["retrieval_revision"],
            createdAt: version["created_at"], isCurrent: current == versionID,
            pieces: pieces)
    }

    /// Recheck the exact retained source inside the writer or reader's transaction before using a projection.
    func matchesSource(_ db: Database) throws -> Bool {
        guard let current = try Self.source(db, noteID: noteID, versionID: versionID) else { return false }
        return current["retrieval_revision"] as Int == sourceRevision
    }

    static func source(_ db: Database, noteID: String, versionID: String) throws -> Row? {
        try Row.fetchOne(
            db.cachedStatement(
                sql: """
                    SELECT note_version.created_at, n.current_version_id, n.retrieval_revision
                    FROM note_version JOIN note n ON n.id = note_version.note_id
                    WHERE note_version.id = +? AND n.id = +? AND n.trashed_at IS NULL AND n.is_template = 0
                      AND (n.current_version_id = note_version.id OR \(NoteHistory.visibleVersionSQL))
                    """),
            arguments: [versionID, noteID])
    }
}
