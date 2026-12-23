import Foundation
import GRDB

/// Retires graph-owned derivatives in the same transaction that removes their source.
enum GraphLifecycle {
    static func removeNote(_ db: Database, id: String, keepingCurrent: Bool) throws {
        guard try db.tableExists("graph_membership") else { return }
        let retained =
            keepingCurrent
            ? "AND revision IS NOT (SELECT current_version_id FROM note WHERE id=?1)" : ""
        _ = try retire(
            db, members: "SELECT id FROM graph_membership WHERE note_id=?1 \(retained)", arguments: [id])
        try db.execute(
            sql: "DELETE FROM graph_work WHERE kind='note' AND source_id=?1 \(retained)", arguments: [id])
    }

    static func removeNoteVersions(_ db: Database, matching versions: String, arguments: StatementArguments) throws {
        guard try db.tableExists("graph_membership"),
            try hasRows(db, table: "graph_membership") || hasRows(db, table: "graph_work")
        else { return }
        _ = try retire(
            db, members: "SELECT id FROM graph_membership WHERE kind='note' AND revision IN (\(versions))",
            arguments: arguments)
        try db.execute(
            sql: """
                DELETE FROM graph_work WHERE kind='note' AND revision IN (\(versions))
                """, arguments: arguments)
    }

    @discardableResult
    static func removeMeeting(_ db: Database, id: String, track: String? = nil) throws -> Bool {
        guard try db.tableExists("graph_membership") else { return false }
        let trackFilter =
            track == nil
            ? ""
            : """
            AND block_id IN (SELECT id FROM transcript_block WHERE meeting_id=?1 AND track=?2)
            """
        let retired = try retire(
            db,
            members: "SELECT id FROM graph_membership WHERE kind='meeting' AND source_id=?1 \(trackFilter)",
            arguments: track.map { [id, $0] } ?? [id])
        try db.execute(sql: "DELETE FROM graph_work WHERE kind='meeting' AND source_id=?", arguments: [id])
        guard track == nil else { return retired }
        // Its place in a calendar series rests on the calendar, which stays.
        let recordings = try String.fetchAll(
            db,
            sql: """
                SELECT ev.id FROM edge_evidence ev JOIN edge e ON e.id=ev.edge_id
                WHERE e.src_key=? AND e.type='OCCURRENCE_OF' AND ev.episode_kind='calendar'
                """, arguments: ["meeting:\(id)"])
        try removeProofs(db, ids: recordings)
        return retired || !recordings.isEmpty
    }

    /// Up to `limit` calendar rows of any refresh but `generation`. Returns false when none is left.
    static func removeCalendar(_ db: Database, keeping generation: String?, limit: Int) throws -> Bool {
        try retire(
            db,
            members: "SELECT id FROM graph_membership WHERE kind='calendar' AND revision IS NOT ? LIMIT ?",
            arguments: [generation, limit], emptying: generation == nil ? "calendar" : nil)
    }

    /// Withdraws single proofs whose source no longer supports them. The rest of the relation stays.
    static func removeProofs(_ db: Database, ids: [String]) throws {
        guard !ids.isEmpty else { return }
        let proofs = try json(ids)
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT ev.edge_id,g.lineage_id FROM edge_evidence ev JOIN graph_edge_lineage g ON g.evidence_id=ev.id
                WHERE ev.id IN (SELECT value FROM json_each(?))
                """, arguments: [proofs])
        let buckets = try GraphActivity.buckets(db, evidence: proofs)
        try db.execute(
            sql: "DELETE FROM edge_evidence WHERE id IN (SELECT value FROM json_each(?))", arguments: [proofs])
        try db.execute(
            sql: """
                DELETE FROM edge WHERE id IN (SELECT value FROM json_each(?))
                  AND NOT EXISTS (SELECT 1 FROM edge_evidence ev WHERE ev.edge_id=edge.id)
                """, arguments: [try json(rows.map { $0["edge_id"] })])
        try pruneLineages(db, ids: Set(rows.map { $0["lineage_id"] as String }))
        try GraphActivity.settle(db, buckets)
    }

    static func redactMeeting(_ db: Database, id: String, span: Range<Int>) throws {
        guard try db.tableExists("graph_membership") else { return }
        _ = try retire(
            db,
            members: """
                SELECT id FROM graph_membership
                WHERE kind='meeting' AND source_id=?1 AND block_id IN (
                    SELECT b.id FROM transcript_block b
                    WHERE b.meeting_id=?1 AND b.start_ms < ?2 AND max(b.end_ms,b.start_ms+1) > ?3
                    UNION
                    SELECT part.block_id FROM transcript_block_part part
                    JOIN transcript_segment s ON s.id=part.segment_id
                    WHERE s.meeting_id=?1 AND s.start_ms < ?2 AND max(s.end_ms,s.start_ms+1) > ?3
                )
                """, arguments: [id, span.upperBound, span.lowerBound])
        try db.execute(sql: "DELETE FROM graph_work WHERE kind='meeting' AND source_id=?", arguments: [id])
    }

    /// Notes owns its authored links. Other edges incident to a deleted node must be retired with that node.
    static func removeNoteEndpoint(_ db: Database, key: String) throws {
        guard try db.tableExists("graph_membership"),
            try Int.fetchOne(
                db,
                sql: """
                    SELECT 1 FROM activity_day WHERE node_key=?1
                    UNION ALL
                    SELECT 1 FROM edge WHERE (src_key=?1 OR dst_key=?1) AND NOT (\(NoteGraph.authoredLink))
                    LIMIT 1
                    """, arguments: [key]) != nil
        else { return }
        _ = try retire(db, members: "SELECT NULL WHERE 0", arguments: [], endpoint: key)
    }

    static func removeOwner(_ db: Database, id: String, member: String, names: Set<String>) throws {
        let copies = try GraphBundleJournal.endedCopies(db, of: id, names: names)
        if !copies.answers.isEmpty {
            try db.execute(
                sql: """
                    DELETE FROM graph_name_choice
                    WHERE source_key||'|'||name_hash||'|'||entity_id IN (SELECT value FROM json_each(?))
                    """, arguments: [try json(copies.answers)])
        }
        guard
            try retire(
                db, members: "SELECT id FROM graph_membership WHERE kind='owner' AND source_id=?",
                arguments: [id], owner: (id, member), copies: copies)
        else { throw StoreError.conflict }
    }

    /// Only for edits that cancel out, so the record's current state does not depend on them.
    static func removeIdentityEdits(_ db: Database, sets: Set<String>) throws {
        guard !sets.isEmpty else { return }
        try db.execute(
            sql: """
                DELETE FROM graph_identity_revision WHERE operation='status'
                  AND change_id IN (SELECT value FROM json_each(?))
                """, arguments: [try json(sets.sorted())])
        try tombstone(db, ids: sets)
    }

    private static func retire(
        _ db: Database, members query: String, arguments: StatementArguments, endpoint: String? = nil,
        owner: (id: String, member: String)? = nil, copies: GraphBundleJournal.Copies = .init(),
        emptying kind: String? = nil
    ) throws -> Bool {
        let members = try String.fetchAll(db, sql: query, arguments: arguments)
        guard !members.isEmpty || endpoint != nil else { return false }
        let memberIDs = try json(members)
        var lineages = Set(
            try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM graph_lineage WHERE primary_member IN (SELECT value FROM json_each(?1))
                    UNION
                    SELECT lineage_id FROM graph_dependency WHERE member_id IN (SELECT value FROM json_each(?1))
                    """, arguments: [memberIDs]))
        let lineageIDs = try json(lineages.sorted())
        let entities = try Row.fetchAll(
            db, sql: "SELECT id,node_key FROM entity WHERE lineage_id IN (SELECT value FROM json_each(?))",
            arguments: [lineageIDs])
        // A shared primary or dependent identity requires an explicit split before erasure.
        if let owner {
            guard members == [owner.member], entities.map({ $0["id"] as String }) == [owner.id]
            else { throw StoreError.conflict }
        }
        let entityIDs = try json(entities.map { $0["id"] as String })
        let entityNodes = try json(entities.map { $0["node_key"] as String })
        let affectedNodes = try json(entities.map { $0["node_key"] as String } + (endpoint.map { [$0] } ?? []))

        let mentions = try json(
            String.fetchAll(
                db,
                sql: """
                    SELECT id FROM mention WHERE lineage_id IN (SELECT value FROM json_each(?))
                        OR entity_id IN (SELECT value FROM json_each(?))
                    """, arguments: [lineageIDs, entityIDs]))
        try db.execute(
            sql: """
                DELETE FROM cooccur_event WHERE lhs_mention IN (SELECT value FROM json_each(?1))
                                           OR rhs_mention IN (SELECT value FROM json_each(?1))
                """, arguments: [mentions])

        // A retiring entity can also own rows whose lineage is independent of the source being removed.
        // Collect those lineage IDs too and release them only when their last consumer is gone.
        for table in ["mention", "entity_alias", "entity_email"] {
            lineages.formUnion(
                try String.fetchAll(
                    db,
                    sql: """
                        DELETE FROM \(table) WHERE lineage_id IN (SELECT value FROM json_each(?))
                            OR entity_id IN (SELECT value FROM json_each(?)) RETURNING lineage_id
                        """, arguments: [lineageIDs, entityIDs]))
        }
        for table in ["suppression", "graph_review"] {
            try db.execute(
                sql: "DELETE FROM \(table) WHERE lineage_id IN (SELECT value FROM json_each(?))",
                arguments: [lineageIDs])
        }
        lineages.formUnion(
            try String.fetchAll(
                db,
                sql: """
                    DELETE FROM activity_day WHERE lineage_id IN (SELECT value FROM json_each(?))
                        OR node_key IN (SELECT value FROM json_each(?)) RETURNING lineage_id
                    """, arguments: [lineageIDs, affectedNodes]))
        lineages.formUnion(
            try String.fetchAll(
                db,
                sql: """
                    DELETE FROM distinct_pair WHERE lineage_id IN (SELECT value FROM json_each(?1))
                        OR lhs IN (SELECT value FROM json_each(?2)) OR rhs IN (SELECT value FROM json_each(?2))
                        RETURNING lineage_id
                    """, arguments: [lineageIDs, entityIDs]))

        let revisions = try Row.fetchAll(
            db,
            sql: """
                DELETE FROM graph_identity_revision WHERE lineage_id IN (SELECT value FROM json_each(?1))
                    OR entity_id IN (SELECT value FROM json_each(?2)) OR other_id IN (SELECT value FROM json_each(?2))
                    RETURNING lineage_id,change_id
                """, arguments: [lineageIDs, entityIDs])
        lineages.formUnion(revisions.map { $0["lineage_id"] as String })
        var changeIDs = Set(revisions.map { $0["change_id"] as String })

        changeIDs.formUnion(
            try String.fetchAll(
                db,
                sql: """
                    SELECT change_set_id FROM change_field
                    WHERE object_kind=? AND object_id IN (SELECT value FROM json_each(?))
                    """, arguments: [GraphBundleJournal.objectKind, entityIDs]))
        changeIDs.formUnion(try GraphRules.edits(db, about: entityIDs))
        if try db.tableExists("graph_alias_revision") {
            let aliases = try Row.fetchAll(
                db,
                sql: """
                    DELETE FROM graph_alias_revision WHERE lineage_id IN (SELECT value FROM json_each(?))
                        OR entity_id IN (SELECT value FROM json_each(?))
                        OR alias_id IN (SELECT value FROM json_each(?)) RETURNING lineage_id,change_id
                    """, arguments: [lineageIDs, entityIDs, try json(copies.aliases)])
            lineages.formUnion(aliases.map { $0["lineage_id"] as String })
            changeIDs.formUnion(aliases.map { $0["change_id"] as String })
        }

        let endpoints = try json(
            String.fetchAll(
                db,
                sql: """
                    SELECT id FROM edge WHERE src_key IN (SELECT value FROM json_each(?1))
                        OR dst_key IN (SELECT value FROM json_each(?1))
                        OR id IN (SELECT value FROM json_each(?3))
                        OR (?2 IS NOT NULL AND (src_key=?2 OR dst_key=?2) AND NOT (\(NoteGraph.authoredLink)))
                    """, arguments: [entityNodes, endpoint, try json(copies.workplaces)]))
        let removedEvidence = try Row.fetchAll(
            db,
            sql: """
                SELECT ev.id,ev.edge_id,g.lineage_id,
                       CASE WHEN e.layer='E' THEN e.change_set_id END AS graph_edit
                FROM edge_evidence ev JOIN edge e ON e.id=ev.edge_id
                LEFT JOIN graph_edge_lineage g ON g.evidence_id=ev.id
                WHERE g.lineage_id IN (SELECT value FROM json_each(?)) OR ev.edge_id IN (SELECT value FROM json_each(?))
                """, arguments: [lineageIDs, endpoints])
        let evidenceIDs = try json(removedEvidence.map { $0["id"] as String })
        let edges = try json(removedEvidence.map { $0["edge_id"] as String })
        let buckets = try GraphActivity.buckets(db, evidence: evidenceIDs)
        lineages.formUnion(removedEvidence.compactMap { $0["lineage_id"] as String? })
        changeIDs.formUnion(removedEvidence.compactMap { $0["graph_edit"] as String? })

        try db.execute(
            sql: "DELETE FROM edge_evidence WHERE id IN (SELECT value FROM json_each(?))", arguments: [evidenceIDs])
        let removedEdges = try Row.fetchAll(
            db,
            sql: """
                DELETE FROM edge WHERE id IN (SELECT value FROM json_each(?))
                    OR (id IN (SELECT value FROM json_each(?))
                        AND NOT EXISTS (SELECT 1 FROM edge_evidence ev WHERE ev.edge_id=edge.id))
                    RETURNING id,layer,change_set_id
                """, arguments: [endpoints, edges])
        changeIDs.formUnion(
            removedEdges.compactMap { ($0["layer"] as String) == "E" ? $0["change_set_id"] as String? : nil })
        let relationships = removedEdges.compactMap { ($0["layer"] as String) == "E" ? $0["id"] as String? : nil }
        if !relationships.isEmpty {
            let ids = try json(relationships)
            changeIDs.formUnion(
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT change_set_id FROM change_field
                        WHERE object_kind=? AND object_id IN (SELECT value FROM json_each(?))
                        """, arguments: [GraphRelationshipJournal.objectKind, ids]))
            changeIDs.subtract(try GraphRelationshipJournal.detach(db, sets: changeIDs, erased: relationships))
        }
        try tombstone(db, ids: changeIDs)

        try db.execute(sql: "DELETE FROM entity WHERE id IN (SELECT value FROM json_each(?))", arguments: [entityIDs])
        try db.execute(
            sql: "DELETE FROM graph_node WHERE key IN (SELECT value FROM json_each(?))", arguments: [entityNodes])
        try GraphActivity.settle(db, buckets, emptied: kind)
        try pruneLineages(db, ids: lineages)
        if !relationships.isEmpty {
            try db.execute(
                sql: """
                        DELETE FROM graph_membership WHERE kind='owner' AND scope='owner'
                          AND occurrence=source_id AND source_id IN (SELECT value FROM json_each(?))
                          AND NOT EXISTS (SELECT 1 FROM graph_lineage WHERE primary_member=graph_membership.id)
                          AND NOT EXISTS (SELECT 1 FROM graph_dependency WHERE member_id=graph_membership.id)
                    """, arguments: [try json(relationships)])
        }
        try db.execute(
            sql: "DELETE FROM graph_membership WHERE id IN (SELECT value FROM json_each(?))", arguments: [memberIDs])
        return !members.isEmpty
    }

    static func pruneLineages(_ db: Database, ids: Set<String>) throws {
        let consumers = [
            "entity", "entity_alias", "entity_email", "mention", "activity_day", "distinct_pair",
            "suppression", "graph_review", "graph_identity_revision", "graph_edge_lineage",
        ]
        let unused = consumers.map {
            "AND NOT EXISTS (SELECT 1 FROM \($0) WHERE \($0).lineage_id=graph_lineage.id)"
        }.joined(separator: "\n")
        try db.execute(
            sql: "DELETE FROM graph_lineage WHERE id IN (SELECT value FROM json_each(?)) \(unused)",
            arguments: [try json(ids.sorted())])
    }

    private static func tombstone(_ db: Database, ids: Set<String>) throws {
        guard !ids.isEmpty else { return }
        let targets = try json(ids.sorted())
        try db.execute(
            sql: """
                UPDATE change_set SET undo_state='tombstone',message_refs='[]',pin_until=NULL
                WHERE id IN (SELECT value FROM json_each(?))
                """, arguments: [targets])
        try db.execute(
            sql: "DELETE FROM change_field WHERE change_set_id IN (SELECT value FROM json_each(?))",
            arguments: [targets])
    }

    private static func hasRows(_ db: Database, table: String) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT 1 FROM \(table) LIMIT 1") != nil
    }

    static func json(_ ids: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
    }
}
