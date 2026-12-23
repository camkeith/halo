import GRDB

struct RetrievalProjectionParked: Error {}

enum RetrievalBackfillStep: Equatable, Sendable {
    case seeded(scanned: Int)
    case projected
    case idle
    case parked
    case stale
}

extension LocalStore {
    /// Advance one checkpoint. The coordinator supplies a synchronous admission check that is safe on the
    /// database queue. Check again there in case dictation began while waiting for the writer.
    func advanceRetrievalBackfill(mayProceed: @escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep {
        try Task.checkCancellation()
        guard mayProceed() else { return .parked }
        let session = vaultExportSession
        let work = try await read { db in try RetrievalBackfillWork.next(db) }
        try Task.checkCancellation()
        guard session == vaultExportSession else { return .stale }
        guard let work else { return .idle }
        guard mayProceed() else { return .parked }

        switch work {
        case .seed(let source, let after):
            return try await exclusive {
                guard session == self.vaultExportSession else { return .stale }
                return try await self.write { db in
                    try Task.checkCancellation()
                    guard mayProceed() else { return .parked }
                    return try source.seed(db, after: after)
                }
            }
        case .project(let job):
            let snapshot: RetrievalIndexSnapshot?
            do {
                switch job.source {
                case .note:
                    if let version = job.nextVersion {
                        snapshot = try await snapshotNoteForRetrieval(
                            id: job.id, versionID: version, mayProceed: mayProceed)
                    } else {
                        snapshot = nil
                    }
                case .meeting:
                    snapshot = try await snapshotMeetingForRetrieval(id: job.id, mayProceed: mayProceed)
                }
            } catch is RetrievalProjectionParked {
                return .parked
            }
            guard snapshot.map({ $0.sourceRevision == job.revision }) != false else { return .stale }
            try Task.checkCancellation()
            guard mayProceed() else { return .parked }
            // Page construction runs outside the store's exclusive lease and outside SQLite.
            let page = try snapshot?.page(offset: job.offset)
            return try await exclusive {
                guard session == self.vaultExportSession else { return .stale }
                return try await self.write { db in
                    try Task.checkCancellation()
                    guard mayProceed() else { return .parked }
                    guard try job.matches(db), try snapshot?.matches(db) != false else { return .stale }
                    try page?.insert(db)
                    try job.advance(db, nextOffset: page?.next)
                    return .projected
                }
            }
        }
    }
}

private enum RetrievalBackfillWork: Sendable {
    case seed(Source, after: String)
    case project(Job)

    enum Source: String, Sendable {
        case note, meeting

        var eligibility: String {
            switch self {
            case .note: "trashed_at IS NULL AND is_template=0 AND current_version_id IS NOT NULL"
            case .meeting: "trashed_at IS NULL AND state='done'"
            }
        }

        func seed(_ db: Database, after: String) throws -> RetrievalBackfillStep {
            let kind = rawValue
            guard
                try String.fetchOne(
                    db, sql: "SELECT after_id FROM retrieval_seed WHERE kind=?", arguments: [kind]) == after
            else { return .stale }
            let ids = try String.fetchAll(
                db, sql: "SELECT id FROM \(kind) WHERE id>? ORDER BY id LIMIT 32", arguments: [after])
            guard let last = ids.last else {
                try db.execute(sql: "DELETE FROM retrieval_seed WHERE kind=?", arguments: [kind])
                return .seeded(scanned: 0)
            }
            // A conversation stays out of search by meaning and Ask (add-always-on D8).
            let meetingsOnly = self == .meeting ? try LocalStore.meetingsOnly(db) : ""
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO retrieval_projection(kind,source_id,revision)
                    SELECT ?,id,retrieval_revision FROM \(kind)
                    WHERE id>? AND id<=? AND (\(eligibility)) \(meetingsOnly)
                    """, arguments: [kind, after, last])
            try db.execute(
                sql: "UPDATE retrieval_seed SET after_id=? WHERE kind=?", arguments: [last, kind])
            return .seeded(scanned: ids.count)
        }
    }

    struct Job: Sendable {
        let source: Source
        let id: String
        let revision: Int
        let version: String
        let offset: Int
        let nextVersion: String?

        func matches(_ db: Database) throws -> Bool {
            try Int.fetchOne(
                db,
                sql: """
                    SELECT 1 FROM retrieval_projection
                    WHERE kind=? AND source_id=? AND revision=? AND version_id=? AND piece_offset=?
                    """, arguments: [source.rawValue, id, revision, version, offset]) != nil
        }

        func advance(_ db: Database, nextOffset: Int?) throws {
            if let nextOffset {
                try db.execute(
                    sql: "UPDATE retrieval_projection SET version_id=?,piece_offset=? WHERE kind=? AND source_id=?",
                    arguments: [nextVersion ?? "", nextOffset, source.rawValue, id])
            } else if let nextVersion {
                try db.execute(
                    sql: "UPDATE retrieval_projection SET version_id=?,piece_offset=0 WHERE kind=? AND source_id=?",
                    arguments: [nextVersion, source.rawValue, id])
            } else {
                try db.execute(
                    sql: "DELETE FROM retrieval_projection WHERE kind=? AND source_id=?",
                    arguments: [source.rawValue, id])
            }
        }
    }

    static func next(_ db: Database) throws -> Self? {
        if let row = try Row.fetchOne(db, sql: "SELECT kind,after_id FROM retrieval_seed ORDER BY kind LIMIT 1"),
            let source = Source(rawValue: row["kind"])
        {
            return .seed(source, after: row["after_id"])
        }
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM retrieval_projection ORDER BY kind,source_id LIMIT 1"),
            let source = Source(rawValue: row["kind"])
        else { return nil }
        let id: String = row["source_id"]
        let version: String = row["version_id"]
        let offset: Int = row["piece_offset"]
        let nextVersion: String?
        switch source {
        case .meeting:
            nextVersion = nil
        case .note:
            nextVersion =
                if offset > 0 {
                    version
                } else {
                    try String.fetchOne(
                        db, sql: "SELECT id FROM note_version WHERE note_id=? AND id>? ORDER BY id LIMIT 1",
                        arguments: [id, version])
                }
        }
        return .project(
            Job(
                source: source, id: id, revision: row["revision"], version: version, offset: offset,
                nextVersion: nextVersion))
    }
}
