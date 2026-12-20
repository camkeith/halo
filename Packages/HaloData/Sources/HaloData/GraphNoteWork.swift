import Foundation
import GRDB

extension LocalStore {
    /// Stages at most one page of existing notes. Editing a note queues its new revision in the save transaction.
    /// Returns false once there is no seed work left. The reader advances only with a committed page.
    func seedGraphNoteWork(mayProceed: @escaping @Sendable () -> Bool) async throws -> Bool {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        return try await exclusive {
            try await self.write { db in
                try Task.checkCancellation()
                guard mayProceed() else { throw CancellationError() }
                guard let after = try String.fetchOne(db, sql: "SELECT after_id FROM graph_note_seed WHERE id=1")
                else { return false }
                let ids = try String.fetchAll(
                    db, sql: "SELECT id FROM note WHERE id>? ORDER BY id LIMIT 32", arguments: [after])
                guard let last = ids.last else {
                    try db.execute(sql: "DELETE FROM graph_note_seed WHERE id=1")
                    return false
                }
                try db.execute(
                    sql: """
                        INSERT INTO graph_work(kind,source_id,revision,generation)
                        SELECT 'note',id,current_version_id,0 FROM note
                        WHERE id>? AND id<=? AND trashed_at IS NULL AND is_template=0 AND current_version_id IS NOT NULL
                        ON CONFLICT(kind,source_id) DO UPDATE SET
                          revision=excluded.revision,generation=graph_work.generation+1,cursor=0
                        """, arguments: [after, last])
                try db.execute(sql: "UPDATE graph_note_seed SET after_id=? WHERE id=1", arguments: [last])
                try Task.checkCancellation()
                guard mayProceed() else { throw CancellationError() }
                return true
            }
        }
    }
}

public protocol GraphNoteMentionIndexing: Sendable {
    /// Returns nonoverlapping matches in UTF-16 source order.
    func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    /// Names the note's own words hold, known or not, for suggestions the owner reviews.
    func detectedNames(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
}

extension GraphNoteMentionIndexing {
    public func detectedNames(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    { [] }
}

/// Reading a long text for names takes seconds. It runs here, off the store, so a dictation can save meanwhile.
/// What it finds is checked against the live text again before anything is written.
@concurrent func readingNames<T: Sendable>(_ body: @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    return try body()
}

extension LocalStore {
    func advanceGraphNoteWork(
        indexer: any GraphNoteMentionIndexing, mayProceed: @escaping @Sendable () -> Bool
    ) async throws -> RetrievalBackfillStep {
        do {
            let session = vaultExportSession
            var work = try await read { db in try GraphNoteWork.next(db, waiting: true) }
            if work == nil {
                if try await seedGraphNoteWork(mayProceed: mayProceed) { return .projected }
                work = try await read { db in try GraphNoteWork.next(db) }
            }
            guard let work else { return .idle }
            guard session == vaultExportSession else { return .stale }
            let onlyCurrent = try await graphNoteSnapshot(id: work.id, includeTies: true, mayProceed: mayProceed)
            guard session == vaultExportSession else { return .stale }
            guard let snapshot = onlyCurrent else {
                try await finishGraphNoteWork(work, session: session, through: nil, mayProceed: mayProceed)
                return .projected
            }
            guard snapshot.versionID == work.version else { return .stale }
            let matches = try await readingNames {
                try indexer.matches(in: snapshot, mayProceed: mayProceed).filter { $0.range.lowerBound >= work.offset }
            }
            let page = Array(matches.prefix(64))
            try await publishGraphNoteMentions(snapshot, matches: page, mayProceed: mayProceed)
            let next = matches.count > page.count ? page.last?.range.upperBound : nil
            let source = NoteGraph.noteKey(work.id)
            if next == nil, try await needsGraphNameScan(source: source, revision: work.version) {
                let names = try await readingNames {
                    GraphSuggestionJournal.group(
                        try indexer.detectedNames(in: snapshot, mayProceed: mayProceed), in: snapshot.body)
                }
                try await publishGraphNames(
                    names, in: .note(id: work.id, version: work.version, range: 0..<0), text: snapshot.body,
                    mayProceed: mayProceed)
                try await finishGraphNameScan(source: source, revision: work.version, mayProceed: mayProceed)
            }
            try await finishGraphNoteWork(work, session: session, through: next, mayProceed: mayProceed)
            return .projected
        } catch StoreError.conflict {
            return .stale
        }
    }

    /// A crash between publishing and checkpointing replays the same exact occurrences. A concurrent note edit
    /// replaces this job with its own revision and offset, which the old publication cannot advance or erase.
    private func finishGraphNoteWork(
        _ work: GraphNoteWork, session: UUID, through next: Int?, mayProceed: @escaping @Sendable () -> Bool
    ) async throws {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        try await exclusive {
            guard session == self.vaultExportSession else { throw StoreError.conflict }
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                let job = "kind='note' AND source_id=?1 AND revision=?2 AND generation=?3 AND cursor=?4"
                if let next {
                    try db.execute(
                        sql: "UPDATE graph_work SET cursor=?5 WHERE \(job)",
                        arguments: [work.id, work.version, work.generation, work.offset, next])
                } else {
                    try db.execute(
                        sql: "DELETE FROM graph_work WHERE \(job)",
                        arguments: [work.id, work.version, work.generation, work.offset])
                }
            }
        }
    }
}

private struct GraphNoteWork: Sendable {
    let id: String
    let version: String
    let generation: Int
    let offset: Int

    static func next(_ db: Database, waiting: Bool = false) throws -> GraphNoteWork? {
        try Row.fetchOne(
            db,
            sql: """
                SELECT source_id,revision,generation,cursor FROM graph_work
                WHERE kind='note' AND priority>=? ORDER BY priority DESC,source_id LIMIT 1
                """, arguments: [waiting ? 1 : 0]
        ).map {
            GraphNoteWork(
                id: $0["source_id"], version: $0["revision"], generation: $0["generation"], offset: $0["cursor"])
        }
    }
}
