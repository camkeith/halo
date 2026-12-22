import Foundation
import GRDB
import HaloCore

extension LocalStore {
    /// Projects tasks the owner added and decisions the owner rewrote onto the graph, as suggestions. Off until the
    /// owner's structured items have a reader and layer C has its own quality gate (add-knowledge-graph O5). Off
    /// removes what was projected.
    public func setProjectsGraphClaims(_ on: Bool) async throws {
        try await exclusive {
            self.projectsGraphClaims = on
            try await self.write { db in
                if on {
                    try GraphClaims.enqueueAll(db)
                } else {
                    try GraphClaims.removeAll(db)
                }
            }
        }
    }

    func advanceGraphClaimWork(mayProceed: @escaping @Sendable () -> Bool) async throws -> RetrievalBackfillStep {
        guard projectsGraphClaims else { return .idle }
        try Task.checkCancellation()
        guard mayProceed() else { throw CancellationError() }
        guard try await read({ db in try GraphClaims.next(db) }) != nil else { return .idle }
        return try await exclusive {
            guard self.projectsGraphClaims else { return .idle }
            return try await self.write { db in
                guard mayProceed() else { throw CancellationError() }
                guard let work = try GraphClaims.next(db) else { return .idle }
                try GraphClaims.project(db, meeting: work.meeting, mayProceed: mayProceed)
                try db.execute(
                    sql: "DELETE FROM graph_claim_work WHERE meeting_id=? AND generation=?",
                    arguments: [work.meeting, work.generation])
                return .projected
            }
        }
    }
}

/// Relations of the owner's own structured items: who a task was given to, when it is due, how it stands, and which
/// meeting a decision was made in. Every value is copied from the item's fields. No text is read for a claim, nothing
/// is written back, and every edge stays `suggested`, which no reader, card or walk accepts.
enum GraphClaims {
    /// An item cites a few lines at most. More than this many adds no claim.
    private static let evidenceLimit = 4

    static func next(_ db: Database) throws -> (meeting: String, generation: Int)? {
        try Row.fetchOne(db, sql: "SELECT meeting_id,generation FROM graph_claim_work ORDER BY meeting_id LIMIT 1")
            .map { ($0["meeting_id"], $0["generation"]) }
    }

    static func enqueueAll(_ db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO graph_claim_work(meeting_id) SELECT meeting_id FROM meeting_summary WHERE is_current=1
                ON CONFLICT(meeting_id) DO UPDATE SET generation=graph_claim_work.generation+1
                """)
    }

    static func removeAll(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM graph_claim_work")
        try remove(db, items: String.fetchAll(db, sql: "SELECT key FROM graph_node WHERE key GLOB 'item:*'"))
    }

    private struct Claim: Hashable {
        let type: GraphNeighbor.Predicate
        let node: String?
        let literal: String?
        let block: String
    }

    static func project(_ db: Database, meeting: String, mayProceed: () -> Bool) throws {
        let known = Set(
            try String.fetchAll(
                db,
                sql: """
                    SELECT n.key FROM graph_node n JOIN meeting_summary_line l ON n.key='item:'||l.id
                    JOIN meeting_summary s ON s.id=l.summary_id WHERE s.meeting_id=?
                    """, arguments: [meeting]))
        // A task counts once the owner added it. A decision counts once the owner put it in their own words: a line
        // the model wrote and nobody touched is a draft.
        let items = try Row.fetchAll(
            db,
            sql: """
                SELECT l.id,l.kind,l.owner,l.due_day,l.status,l.taint,m.started_at,m.retrieval_revision
                FROM meeting_summary_line l JOIN meeting_summary s ON s.id=l.summary_id JOIN meeting m ON m.id=s.meeting_id
                WHERE s.meeting_id=? AND s.is_current=1 AND m.state='done' AND m.trashed_at IS NULL
                  AND s.redaction_generation=m.redaction_generation AND l.removed=0 AND l.replaced_by IS NULL
                  AND ((l.kind='action' AND l.status IN ('open','waiting','done'))
                    OR (l.kind='decision' AND l.touched=1 AND l.text<>l.machine_text))
                ORDER BY l.position,l.rowid
                """, arguments: [meeting])
        let roster = items.isEmpty ? nil : try GraphMentionRoster.load(db, mayProceed: mayProceed)
        let answers = try GraphNameAnswers.load(db, source: "meeting:\(meeting)")
        var standing: Set<String> = []
        for item in items {
            guard mayProceed() else { throw CancellationError() }
            let id: String = item["id"]
            let spans = try spans(db, item: id, meeting: meeting, revision: item["retrieval_revision"])
            guard let label = TaintLabel(rawValue: item["taint"]), let first = spans.first else { continue }
            var values: [(GraphNeighbor.Predicate, node: String?, literal: String?)] = []
            if item["kind"] as String == "decision" {
                values.append((.decidedIn, "meeting:\(meeting)", nil))
            } else {
                if let name: String = item["owner"] {
                    // The name stays a word unless it can only mean one person here.
                    if case .owner(let person)? = roster?.resolve(name, answers: answers, source: "meeting:\(meeting)"),
                        roster?.owners[person]?.kind == .person
                    {
                        values.append((.assignedTo, person, nil))
                    } else {
                        values.append((.assignedTo, nil, name))
                    }
                }
                if let day: String = item["due_day"] { values.append((.dueOn, nil, day)) }
                values.append((.status, nil, item["status"]))
            }
            let wanted = Set(
                values.flatMap { value in
                    spans.map { Claim(type: value.0, node: value.node, literal: value.literal, block: $0.block) }
                })
            let node = "item:\(id)"
            standing.insert(node)
            if known.contains(node) {
                if try stored(db, item: node, taint: label, spans: spans) == wanted {
                    try renew(db, item: node, revision: item["retrieval_revision"])
                    continue
                }
                try remove(db, items: [node])
            }
            try db.execute(
                sql: "INSERT INTO graph_node(key,kind,created_at) VALUES (?,?,?)",
                arguments: [node, item["kind"] as String, first.span.stamp])
            for value in values {
                try insert(db, item: node, value, spans: spans.map(\.span), taint: label, roster: roster)
            }
        }
        try remove(db, items: known.subtracting(standing).sorted())
    }

    /// The transcript lines the item cites that are still there word for word.
    private static func spans(_ db: Database, item: String, meeting: String, revision: Int) throws
        -> [(block: String, span: GraphSourceSpan)]
    {
        try String.fetchAll(
            db, sql: "SELECT block_id FROM meeting_summary_evidence WHERE line_id=? ORDER BY ordinal LIMIT ?",
            arguments: [item, evidenceLimit]
        ).compactMap { block in
            guard
                let length = try GraphInboxJournal.text(
                    db, of: .meeting(id: meeting, revision: revision, block: block, range: 0..<0))?.utf16.count,
                length > 0,
                let span = try GraphSourceSpan.current(
                    db, .meeting(id: meeting, revision: revision, block: block, range: 0..<length))
            else { return nil }
            return (block, span)
        }
    }

    /// What the item's node says now, or nil when a cited line or a label changed under it.
    private static func stored(
        _ db: Database, item: String, taint: TaintLabel, spans: [(block: String, span: GraphSourceSpan)]
    ) throws -> Set<Claim>? {
        var claims: Set<Claim> = []
        let hashes = Dictionary(spans.map { ($0.block, $0.span) }, uniquingKeysWith: { first, _ in first })
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT e.type,e.dst_key,e.literal,ev.chunk_id,ev.quote_hash,ev.taint FROM edge e
                JOIN edge_evidence ev ON ev.edge_id=e.id WHERE e.src_key=? AND e.layer='C'
                """, arguments: [item])
        {
            guard let type = GraphNeighbor.Predicate(rawValue: row["type"]), let block: String = row["chunk_id"],
                let span = hashes[block], span.hash == row["quote_hash"] as String?,
                TaintRuns.maximum(span.taint, taint).rawValue == row["taint"] as String
            else { return nil }
            claims.insert(Claim(type: type, node: row["dst_key"], literal: row["literal"], block: block))
        }
        return claims
    }

    private static func renew(_ db: Database, item: String, revision: Int) throws {
        try db.execute(
            sql: """
                UPDATE graph_membership SET revision=?1 WHERE revision<>?1 AND id IN (
                  SELECT l.primary_member FROM graph_lineage l JOIN graph_edge_lineage g ON g.lineage_id=l.id
                  JOIN edge_evidence ev ON ev.id=g.evidence_id JOIN edge e ON e.id=ev.edge_id
                  WHERE e.src_key=?2 AND e.layer='C')
                """, arguments: [String(revision), item])
    }

    private static func insert(
        _ db: Database, item: String, _ value: (GraphNeighbor.Predicate, node: String?, literal: String?),
        spans: [GraphSourceSpan], taint: TaintLabel, roster: GraphMentionRoster?
    ) throws {
        guard let first = spans.first else { return }
        let edge = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,literal,type,layer,recorded_at,status,author)
                VALUES (?,?,?,?,?,'C',?,'suggested','system')
                """, arguments: [edge, item, value.node, value.literal, value.0.rawValue, first.stamp])
        var dependencies: [String] = []
        if let node = value.node, roster?.owners[node] != nil {
            guard let member = try GraphIdentityJournal.endpointMember(db, key: node, kind: .person)
            else { throw StoreError.conflict }
            dependencies = [member]
        }
        for span in spans {
            let labelled = GraphSourceSpan(
                source: span.source, stamp: span.stamp, taint: TaintRuns.maximum(span.taint, taint), text: span.text)
            try labelled.insertEvidence(
                db, edge: edge, lineage: labelled.insertLineage(db, dependencies: dependencies))
        }
    }

    /// Removes items with everything only they used.
    private static func remove(_ db: Database, items: [String]) throws {
        for item in items {
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT ev.id,l.primary_member FROM edge e JOIN edge_evidence ev ON ev.edge_id=e.id
                    JOIN graph_edge_lineage g ON g.evidence_id=ev.id JOIN graph_lineage l ON l.id=g.lineage_id
                    WHERE e.src_key=? AND e.layer='C'
                    """, arguments: [item])
            try GraphLifecycle.removeProofs(db, ids: rows.map { $0["id"] })
            for row in rows {
                try db.execute(
                    sql: """
                        DELETE FROM graph_membership WHERE id=?1
                          AND NOT EXISTS (SELECT 1 FROM graph_lineage WHERE primary_member=?1)
                          AND NOT EXISTS (SELECT 1 FROM graph_dependency WHERE member_id=?1)
                        """, arguments: [row["primary_member"] as String])
            }
            try db.execute(sql: "DELETE FROM graph_node WHERE key=?", arguments: [item])
        }
    }
}
