import Foundation
import GRDB

/// On which days a person, company or event appears, per kind of source: a rebuildable count of the notes, meetings
/// and calendar occurrences behind its relations. Days are UTC. A hint for drawing, never proof that a source may be
/// read: it still counts a source in Trash, whose relations a reader hides.
enum GraphActivity {
    struct Bucket: Hashable {
        let node: String
        let kind: String
        let day: String
    }

    private static let counted = "count(DISTINCT m.source_id||' '||coalesce(m.occurrence,''))"

    /// Asks the background pass to count these again. Called in the transaction that changed their evidence.
    static func mark(_ db: Database, _ nodes: some Collection<String>) throws {
        guard !nodes.isEmpty else { return }
        try db.execute(
            sql: """
                INSERT INTO graph_activity_dirty(node_key)
                SELECT node_key FROM entity WHERE node_key IN (SELECT value FROM json_each(?))
                ON CONFLICT(node_key) DO UPDATE SET generation=graph_activity_dirty.generation+1
                """, arguments: [String(decoding: try JSONEncoder().encode(Array(nodes)), as: UTF8.self)])
    }

    /// The buckets that lose evidence when these proofs go. Read before they are deleted.
    static func buckets(_ db: Database, evidence ids: String) throws -> Set<Bucket> {
        guard try db.tableExists("graph_activity_dirty") else { return [] }
        return Set(
            try Row.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT n.node_key,m.kind,substr(m.observed_at,1,10) AS day
                    FROM edge_evidence ev JOIN edge e ON e.id=ev.edge_id
                    JOIN graph_edge_lineage g ON g.evidence_id=ev.id JOIN graph_lineage l ON l.id=g.lineage_id
                    JOIN graph_membership m ON m.id=l.primary_member JOIN entity n ON n.node_key IN (e.src_key,e.dst_key)
                    WHERE ev.id IN (SELECT value FROM json_each(?))
                    """, arguments: [ids]
            ).map { Bucket(node: $0["node_key"], kind: $0["kind"], day: $0["day"]) })
    }

    /// Counts a bucket again after its evidence was erased, in the same transaction, so no day outlives its source.
    /// `emptied` is a kind whose every source is going. Its days are deleted without counting what is left of them.
    static func settle(_ db: Database, _ buckets: Set<Bucket>, emptied: String? = nil) throws {
        if let emptied {
            let nodes = Set(buckets.map(\.node))
            try db.execute(
                sql: "DELETE FROM activity_day WHERE source_kind=? AND node_key IN (SELECT value FROM json_each(?))",
                arguments: [emptied, GraphLifecycle.json(Array(nodes))])
            // A new refresh can renew what is not erased yet, and its days with it.
            try mark(db, nodes)
        }
        for bucket in buckets where bucket.kind != emptied {
            // The memberships of one day are few, whatever the person's history, so the day comes first.
            let count =
                try Int.fetchOne(
                    db.cachedStatement(
                        sql: """
                            SELECT \(counted) FROM graph_membership m CROSS JOIN graph_lineage l ON l.primary_member=m.id
                            CROSS JOIN graph_edge_lineage g ON g.lineage_id=l.id
                            CROSS JOIN edge_evidence ev ON ev.id=g.evidence_id CROSS JOIN edge e ON e.id=ev.edge_id
                            WHERE m.observed_at>=?1 AND m.observed_at<?1||'~' AND m.kind=?2
                              AND (e.src_key=?3 OR e.dst_key=?3) AND e.expired_at IS NULL AND e.status<>'suggested'
                            """), arguments: [bucket.day, bucket.kind, bucket.node]) ?? 0
            let key: StatementArguments = [bucket.node, bucket.kind, bucket.day]
            if count == 0 {
                try db.execute(
                    sql: "DELETE FROM activity_day WHERE node_key=? AND source_kind=? AND day=?", arguments: key)
            } else {
                try db.execute(
                    sql: "UPDATE activity_day SET evidence_count=? WHERE node_key=? AND source_kind=? AND day=?",
                    arguments: [count] + key)
            }
        }
        // A count read before this change must not be written after it.
        guard !buckets.isEmpty else { return }
        try db.execute(
            sql: """
                UPDATE graph_activity_dirty SET generation=generation+1
                WHERE node_key IN (SELECT value FROM json_each(?))
                """, arguments: [String(decoding: try JSONEncoder().encode(buckets.map(\.node)), as: UTF8.self)])
    }

    struct Days: Sendable {
        let node: String
        let generation: Int
        let rows: [(kind: String, day: String, count: Int)]

        static func next(_ db: Database) throws -> Self? {
            guard try db.tableExists("graph_activity_dirty"),
                let row = try Row.fetchOne(
                    db, sql: "SELECT node_key,generation FROM graph_activity_dirty ORDER BY node_key LIMIT 1")
            else { return nil }
            let node: String = row["node_key"]
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT m.kind,substr(m.observed_at,1,10) AS day,\(counted) AS count
                    FROM edge e JOIN edge_evidence ev ON ev.edge_id=e.id JOIN graph_edge_lineage g ON g.evidence_id=ev.id
                    JOIN graph_lineage l ON l.id=g.lineage_id JOIN graph_membership m ON m.id=l.primary_member
                    WHERE (e.src_key=?1 OR e.dst_key=?1) AND e.expired_at IS NULL AND e.status<>'suggested'
                      AND m.kind IN ('note','meeting','calendar') GROUP BY m.kind,day
                    """, arguments: [node])
            return Self(
                node: node, generation: row["generation"],
                rows: rows.map { ($0["kind"], $0["day"], $0["count"]) })
        }

        /// Changes only rows whose count changed, and removes a day only once nothing is left on it: deleting a row can
        /// take the owner's pinned position with it, which no Undo brings back.
        func write(_ db: Database) throws -> Bool {
            guard
                try Int.fetchOne(
                    db, sql: "SELECT generation FROM graph_activity_dirty WHERE node_key=?", arguments: [node])
                    == generation
            else { return false }
            for row in rows {
                try db.execute(
                    sql: """
                        INSERT INTO activity_day(node_key,source_kind,day,evidence_count,lineage_id)
                        SELECT node_key,?2,?3,?4,lineage_id FROM entity WHERE node_key=?1
                        ON CONFLICT(node_key,source_kind,day) DO UPDATE SET evidence_count=excluded.evidence_count
                          WHERE evidence_count<>excluded.evidence_count
                        """, arguments: [node, row.kind, row.day, row.count])
            }
            let kept = rows.map { "\($0.kind) \($0.day)" }
            try db.execute(
                sql: """
                    DELETE FROM activity_day WHERE node_key=?
                      AND source_kind||' '||day NOT IN (SELECT value FROM json_each(?))
                    """, arguments: [node, String(decoding: try JSONEncoder().encode(kept), as: UTF8.self)])
            try db.execute(sql: "DELETE FROM graph_activity_dirty WHERE node_key=?", arguments: [node])
            return true
        }
    }
}

extension LocalStore {
    /// Counts one person, company or event. The count is read outside the store's write, and dropped if its evidence
    /// changed meanwhile.
    func advanceGraphActivityWork(mayProceed: @escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep {
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        guard let days = try await read({ db in try GraphActivity.Days.next(db) }) else { return .idle }
        try Task.checkCancellation()
        return try await exclusive {
            try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                return try days.write(db) ? .projected : .stale
            }
        }
    }
}
