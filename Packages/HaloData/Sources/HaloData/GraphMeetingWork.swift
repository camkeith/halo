import Foundation
import GRDB

public protocol GraphMeetingMentionIndexing: Sendable {
    /// Matches one original final block in nonoverlapping UTF-16 source order.
    func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
}

extension LocalStore {
    func advanceGraphMeetingWork(
        indexer: any GraphMeetingMentionIndexing, mayProceed: @escaping @Sendable () -> Bool
    ) async throws -> RetrievalBackfillStep {
        do {
            if try await seedGraphMeetingWork(mayProceed: mayProceed) { return .projected }
            let session = vaultExportSession
            guard let work = try await read({ db in try GraphMeetingWork.next(db) }) else { return .idle }
            guard session == vaultExportSession else { return .stale }
            let current = try await snapshotGraphMeetingMentions(
                id: work.id, afterBlock: work.block, offset: work.offset, mayProceed: mayProceed)
            guard session == vaultExportSession else { return .stale }
            guard let snapshot = current else {
                try await finishGraphMeetingWork(work, session: session, next: nil, mayProceed: mayProceed)
                return .projected
            }
            guard String(snapshot.revision) == work.revision else { return .stale }
            let matches = try indexer.matches(in: snapshot, mayProceed: mayProceed)
                .filter { snapshot.blockID != work.block || $0.range.lowerBound >= work.offset }
            let page = Array(matches.prefix(64))
            try await publishGraphMeetingMentions(snapshot, matches: page, mayProceed: mayProceed)
            let nextOffset = matches.count > page.count ? page.last?.range.upperBound ?? 0 : 0
            try await finishGraphMeetingWork(
                work, session: session, next: (snapshot.blockID, nextOffset), mayProceed: mayProceed)
            return .projected
        } catch StoreError.conflict {
            return .stale
        }
    }

    func seedGraphMeetingWork(mayProceed: @escaping @Sendable () -> Bool) async throws -> Bool {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        return try await exclusive {
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                guard let after = try String.fetchOne(db, sql: "SELECT after_id FROM graph_meeting_seed WHERE id=1")
                else { return false }
                let ids = try String.fetchAll(
                    db, sql: "SELECT id FROM meeting WHERE id>? ORDER BY id LIMIT 32", arguments: [after])
                guard let last = ids.last else {
                    try db.execute(sql: "DELETE FROM graph_meeting_seed WHERE id=1")
                    return false
                }
                try db.execute(
                    sql: """
                        INSERT INTO graph_work(kind,source_id,revision,generation)
                        SELECT 'meeting',id,CAST(retrieval_revision AS TEXT),0 FROM meeting
                        WHERE id>? AND id<=? AND state='done' AND trashed_at IS NULL AND started_at IS NOT NULL
                        ON CONFLICT(kind,source_id) DO UPDATE SET
                          revision=excluded.revision,generation=graph_work.generation+1,cursor=0,block_id=''
                        """, arguments: [after, last])
                try db.execute(sql: "UPDATE graph_meeting_seed SET after_id=? WHERE id=1", arguments: [last])
                guard mayProceed() else { throw CancellationError() }
                return true
            }
        }
    }

    /// Publication can be replayed if the app closes before checkpointing. A new meeting revision owns its own job.
    private func finishGraphMeetingWork(
        _ work: GraphMeetingWork, session: UUID, next: (block: String, offset: Int)?,
        mayProceed: @escaping @Sendable () -> Bool
    ) async throws {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        try await exclusive {
            guard session == self.vaultExportSession else { throw StoreError.conflict }
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                let check =
                    "kind='meeting' AND source_id=?1 AND revision=?2 AND generation=?3 AND block_id=?4 AND cursor=?5"
                if let next {
                    try db.execute(
                        sql: "UPDATE graph_work SET block_id=?6,cursor=?7 WHERE \(check)",
                        arguments: [
                            work.id, work.revision, work.generation, work.block, work.offset, next.block, next.offset,
                        ])
                } else {
                    try db.execute(
                        sql: "DELETE FROM graph_work WHERE \(check)",
                        arguments: [work.id, work.revision, work.generation, work.block, work.offset])
                }
            }
        }
    }
}

private struct GraphMeetingWork: Sendable {
    let id: String
    let revision: String
    let generation: Int
    let block: String
    let offset: Int

    static func next(_ db: Database) throws -> GraphMeetingWork? {
        try Row.fetchOne(
            db,
            sql: """
                SELECT source_id,revision,generation,block_id,cursor
                FROM graph_work WHERE kind='meeting' ORDER BY source_id LIMIT 1
                """
        ).map {
            GraphMeetingWork(
                id: $0["source_id"], revision: $0["revision"], generation: $0["generation"],
                block: $0["block_id"], offset: $0["cursor"])
        }
    }
}
