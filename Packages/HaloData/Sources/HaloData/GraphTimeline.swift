import Foundation
import GRDB
import HaloCore

public struct GraphTimelineCursor: Sendable {
    fileprivate let query: GraphNeighborQuery
    fileprivate let generation: VaultExportGeneration
    fileprivate let stamp: String
    fileprivate let edge: String
    fileprivate let proof: String
}

public struct GraphTimelinePage: Sendable {
    public let rows: [GraphNeighbor]
    /// An empty page may still have more evidence to check.
    public let next: GraphTimelineCursor?
}

extension LocalStore {
    public func observeGraphTimelineChanges() throws -> AsyncThrowingStream<UUID, Error> {
        try observeLibrary { db in
            for table in [
                "graph_node", "edge", "edge_evidence", "graph_edge_lineage", "graph_lineage",
                "graph_membership", "graph_dependency", "entity", "graph_identity_revision",
                "change_field", "change_set", "note", "note_version", "note_version_section", "section_blob",
                "attachment", "source_item", "source_version", "source_occurrence",
                "note_tag", "tag", "folder",
                "meeting", "transcript_segment", "transcript_block", "transcript_block_part", "graph_name_choice",
                "suppression", "distinct_pair", "entity_alias", "graph_source_generation",
            ] {
                try db.registerAccess(to: Table<Row>(table))
            }
            try db.registerAccess(to: Table<Row>("recording").select(Column("subject_kind"), Column("subject_id")))
            return UUID()
        }
    }

    public func graphTimeline(_ query: GraphNeighborQuery, after cursor: GraphTimelineCursor? = nil, limit: Int = 20)
        async throws -> GraphTimelinePage
    {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        if let cursor, cursor.query != query || cursor.generation != generation { throw StoreError.conflict }
        let page = try await read { db in
            try GraphTimelinePage.read(
                db, query: query, generation: generation, after: cursor, limit: min(20, max(1, limit)))
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return page
    }
}

extension GraphTimelinePage {
    fileprivate static func read(
        _ db: Database, query: GraphNeighborQuery, generation: VaultExportGeneration,
        after cursor: GraphTimelineCursor?, limit: Int
    ) throws -> Self {
        guard let root = try GraphNeighborReader.node(db, id: query.nodeID, scope: query.scope, time: query.time)
        else { return Self(rows: [], next: nil) }
        let scopes = String(decoding: try JSONEncoder().encode(query.scope.relationScopes.sorted()), as: UTF8.self)
        let predicates = try query.predicates.map {
            String(decoding: try JSONEncoder().encode($0.map(\.rawValue).sorted()), as: UTF8.self)
        }
        // Mirror GraphEvidenceReader's anchor precedence for ordering only. The exact source,
        // dependencies, original transcript block and interval are checked again before disclosure.
        let bound = 64
        let candidates = try Row.fetchAll(
            db,
            sql: """
                WITH events AS (
                  SELECT e.id,ev.id AS proof,e.src_key,e.dst_key,e.layer,e.type,e.status,e.basis,
                    CASE
                      WHEN l.id IS NOT NULL AND (e.valid_from IS NOT NULL OR e.valid_to IS NOT NULL)
                        THEN strftime('%Y-%m-%dT%H:%M:%fZ',coalesce(e.valid_from,e.recorded_at))
                      WHEN m.kind='calendar' THEN strftime('%Y-%m-%dT%H:%M:%fZ',ev.observed_at)
                      WHEN m.kind='meeting'
                        THEN strftime('%Y-%m-%dT%H:%M:%fZ',meeting.started_at,(s.start_ms/1000.0)||' seconds')
                      ELSE strftime('%Y-%m-%dT%H:%M:%fZ',v.created_at)
                    END AS stamp
                  FROM edge e JOIN edge_evidence ev ON ev.edge_id=e.id
                  LEFT JOIN graph_edge_lineage link ON link.evidence_id=ev.id
                  LEFT JOIN graph_lineage l ON l.id=link.lineage_id
                  LEFT JOIN graph_membership m ON m.id=l.primary_member
                  LEFT JOIN note_version v ON v.id=CASE WHEN l.id IS NULL THEN ev.episode_id ELSE m.revision END
                  LEFT JOIN meeting ON m.kind='meeting' AND meeting.id=m.source_id
                  LEFT JOIN transcript_segment s ON s.id=m.block_id AND s.meeting_id=meeting.id AND s.pass='final'
                  WHERE (e.src_key=:root OR e.dst_key=:root) AND e.src_key<>e.dst_key
                    AND e.status IN ('accepted','ended','superseded')
                    AND (e.layer IN ('A','C','E') OR (:mentions AND e.layer='B'))
                    AND (e.scope_key IS NULL OR e.scope_key IN (SELECT value FROM json_each(:scopes)))
                    AND (:predicates IS NULL OR
                      (CASE WHEN e.type GLOB 'PROPERTY:*' THEN 'PROPERTY' ELSE e.type END)
                        IN (SELECT value FROM json_each(:predicates)))
                )
                SELECT * FROM events WHERE stamp IS NOT NULL AND
                  (:stamp IS NULL OR stamp<:stamp OR (stamp=:stamp AND (id,proof)>(:edge,:proof)))
                ORDER BY stamp DESC,id,proof LIMIT :bound
                """,
            arguments: [
                "root": root.id, "mentions": query.includeMentions, "scopes": scopes, "predicates": predicates,
                "stamp": cursor?.stamp, "edge": cursor?.edge, "proof": cursor?.proof, "bound": bound + 1,
            ])
        var rows: [GraphNeighbor] = []
        var next = cursor
        let mentionNames = GraphMentionValidation.ReadNames()
        for (index, row) in candidates.enumerated() {
            try Task.checkCancellation()
            if index == bound || rows.count == limit { return Self(rows: rows, next: next) }
            let proof: String = row["proof"]
            next = GraphTimelineCursor(
                query: query, generation: generation, stamp: row["stamp"], edge: row["id"], proof: proof)
            let outgoing = root.id == row["src_key"] as String
            let otherID: String = outgoing ? row["dst_key"] : row["src_key"]
            guard let layer = GraphNeighbor.Layer(rawValue: row["layer"]),
                let predicate = GraphNeighbor.Predicate(stored: row["type"]),
                let status = GraphNeighbor.Status(rawValue: row["status"]),
                let other = try GraphNeighborReader.node(db, id: otherID, scope: query.scope, time: query.time),
                let evidence = try GraphEvidenceReader.location(
                    db, id: proof, scope: query.scope, time: query.time, mentionNames: mentionNames)
            else { continue }
            rows.append(
                GraphNeighbor(
                    id: row["id"], source: outgoing ? root : other, target: outgoing ? other : root,
                    layer: layer, predicate: predicate, status: status, evidenceID: proof,
                    evidenceKind: evidence.source.kind, observedAt: evidence.observedAt, time: evidence.time,
                    taint: TaintRuns.maximum(evidence.taint, TaintRuns.maximum(root.taint, other.taint)),
                    attendance: GraphNeighbor.attendance(row["basis"], kind: evidence.source.kind)))
        }
        return Self(rows: rows, next: nil)
    }
}
