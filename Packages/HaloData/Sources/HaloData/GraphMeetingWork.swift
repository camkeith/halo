import Foundation
import GRDB

public protocol GraphMeetingMentionIndexing: Sendable {
    /// Matches one original final block in nonoverlapping UTF-16 source order.
    func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    /// Names this block's own words hold, known or not, for suggestions the owner reviews.
    func detectedNames(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
}

extension GraphMeetingMentionIndexing {
    public func detectedNames(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    { [] }
}

extension LocalStore {
    func advanceGraphMeetingWork(
        indexer: any GraphMeetingMentionIndexing, mayProceed: @escaping @Sendable () -> Bool
    ) async throws -> RetrievalBackfillStep {
        do {
            let session = vaultExportSession
            var work = try await read { db in try GraphMeetingWork.next(db, waiting: true) }
            if work == nil {
                if try await seedGraphMeetingWork(mayProceed: mayProceed) { return .projected }
                work = try await read { db in try GraphMeetingWork.next(db) }
            }
            guard let work else { return .idle }
            guard session == vaultExportSession else { return .stale }
            let current = try await graphMeetingSnapshot(
                id: work.id, afterBlock: work.block, offset: work.offset, includeTies: true, mayProceed: mayProceed)
            guard session == vaultExportSession else { return .stale }
            let source = "meeting:\(work.id)"
            guard let snapshot = current else {
                try await finishGraphNameScan(source: source, revision: work.revision, mayProceed: mayProceed)
                try await settleGraphMeetingPairs(work, session: session, mayProceed: mayProceed)
                try await finishGraphMeetingWork(work, session: session, next: nil, mayProceed: mayProceed)
                return .projected
            }
            guard String(snapshot.revision) == work.revision else { return .stale }
            let matches = try await readingNames {
                try indexer.matches(in: snapshot, mayProceed: mayProceed)
                    .filter { snapshot.blockID != work.block || $0.range.lowerBound >= work.offset }
            }
            let page = Array(matches.prefix(64))
            try await publishGraphMeetingMentions(snapshot, matches: page, mayProceed: mayProceed)
            let nextOffset = matches.count > page.count ? page.last?.range.upperBound ?? 0 : 0
            if nextOffset == 0, try await needsGraphNameScan(source: source, revision: work.revision) {
                let names = try await readingNames {
                    GraphSuggestionJournal.group(
                        try indexer.detectedNames(in: snapshot, mayProceed: mayProceed), in: snapshot.text)
                }
                try await publishGraphNames(
                    names,
                    in: .meeting(
                        id: work.id, revision: snapshot.revision, block: snapshot.blockID, range: 0..<0),
                    text: snapshot.text, mayProceed: mayProceed)
            }
            try await finishGraphMeetingWork(
                work, session: session, next: (snapshot.blockID, nextOffset), mayProceed: mayProceed)
            return .projected
        } catch StoreError.conflict {
            return .stale
        }
    }

    /// Pairs the people of a meeting once, after its last block: each rebuild reads every mention of the meeting.
    private func settleGraphMeetingPairs(
        _ work: GraphMeetingWork, session: UUID, mayProceed: @escaping @Sendable () -> Bool
    ) async throws {
        guard let revision = Int(work.revision) else { throw StoreError.invalidJournal }
        try await exclusive {
            guard session == self.vaultExportSession else { throw StoreError.conflict }
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                guard
                    try Int.fetchOne(
                        db, sql: "SELECT 1 FROM graph_membership WHERE kind='meeting' AND source_id=? LIMIT 1",
                        arguments: [work.id]) != nil,
                    try Int.fetchOne(db, sql: "SELECT retrieval_revision FROM meeting WHERE id=?", arguments: [work.id])
                        == revision
                else { return }
                try GraphCooccurrence.rebuild(
                    db, source: .meeting(id: work.id, revision: revision, block: "", range: 0..<0),
                    roster: GraphMentionRoster.load(db, mayProceed: mayProceed),
                    answers: GraphNameAnswers.load(db, source: "meeting:\(work.id)"))
            }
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

    static func next(_ db: Database, waiting: Bool = false) throws -> GraphMeetingWork? {
        try Row.fetchOne(
            db,
            sql: """
                SELECT source_id,revision,generation,block_id,cursor
                FROM graph_work WHERE kind='meeting' AND priority>=? ORDER BY priority DESC,source_id LIMIT 1
                """, arguments: [waiting ? 1 : 0]
        ).map {
            GraphMeetingWork(
                id: $0["source_id"], revision: $0["revision"], generation: $0["generation"],
                block: $0["block_id"], offset: $0["cursor"])
        }
    }
}
