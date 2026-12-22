import Foundation
import GRDB
import HaloCore

public struct GraphNodeSummary: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case note, meeting, person, organization, project, topic, place, event
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let taint: TaintLabel

    public init(id: String, kind: Kind, title: String, taint: TaintLabel) {
        self.id = id
        self.kind = kind
        self.title = title
        self.taint = taint
    }
}

public struct GraphNeighborQuery: Equatable, Sendable {
    public let nodeID: String
    public let scope: GraphEvidenceScope
    public let time: GraphTimeFilter
    public let includeMentions: Bool
    public let predicates: Set<GraphNeighbor.Predicate>?

    public init(
        nodeID: String, scope: GraphEvidenceScope, time: GraphTimeFilter, includeMentions: Bool = false,
        predicates: Set<GraphNeighbor.Predicate>? = nil
    ) {
        self.nodeID = nodeID
        self.scope = scope
        self.time = time
        self.includeMentions = includeMentions
        self.predicates = predicates
    }
}

public struct GraphNeighbor: Equatable, Sendable {
    public enum Layer: String, Sendable {
        case authored = "A"
        case mention = "B"
        case meeting = "C"
        case owner = "E"
    }

    public enum Predicate: String, Hashable, Sendable {
        case linksTo = "LINKS_TO"
        case embeds = "EMBEDS"
        case tagged = "TAGGED"
        case inFolder = "IN_FOLDER"
        case property = "PROPERTY"
        case attended = "ATTENDED"
        case occurrenceOf = "OCCURRENCE_OF"
        case memberOf = "MEMBER_OF"
        case mentions = "MENTIONS"
        case coOccurs = "CO_OCCURS"
        case decidedIn = "DECIDED_IN"
        case assignedTo = "ASSIGNED_TO"
        case dueOn = "DUE_ON"
        case status = "STATUS"
        case about = "ABOUT"
        case worksAt = "WORKS_AT"
        case hasRole = "HAS_ROLE"
        case owns = "OWNS"
        case contactFor = "CONTACT_FOR"
        case dependsOn = "DEPENDS_ON"
        case locatedIn = "LOCATED_IN"
        case scheduledFor = "SCHEDULED_FOR"
        case reportsTo = "REPORTS_TO"

        init?(stored: String) {
            self.init(rawValue: stored.hasPrefix("PROPERTY:") ? "PROPERTY" : stored)
        }
    }

    public enum Status: String, Sendable {
        case accepted, superseded, ended
    }

    public let id: String
    public let source: GraphNodeSummary
    public let target: GraphNodeSummary
    public let layer: Layer
    public let predicate: Predicate
    public let status: Status
    public let evidenceID: String
    public let evidenceKind: GraphEvidenceLocation.Source.Kind
    public let observedAt: Date
    public let time: GraphEvidenceTime
    public let taint: TaintLabel
    /// Set for an ATTENDED relation only. Calendar evidence never reads as presence, whatever the edge says.
    public let attendance: GraphAttendanceBasis?

    static func attendance(_ stored: String?, kind: GraphEvidenceLocation.Source.Kind) -> GraphAttendanceBasis? {
        guard let basis = stored.flatMap(GraphAttendanceBasis.init) else { return nil }
        return kind == .calendar ? .invited : basis
    }
}

public struct GraphNeighborCursor: Sendable {
    fileprivate let query: GraphNeighborQuery
    fileprivate let generation: VaultExportGeneration
    fileprivate let position: GraphNeighborReader.Position
}

public struct GraphNeighborPage: Sendable {
    public let neighbors: [GraphNeighbor]
    /// A page can be empty while the bounded scan has more candidates to check.
    public let next: GraphNeighborCursor?
}

extension LocalStore {
    public func graphNode(
        id: String, scope: GraphEvidenceScope, time: GraphTimeFilter
    ) async throws -> GraphNodeSummary? {
        let generation = try await vaultExportGeneration()
        let node = try await read { db in
            try GraphNeighborReader.node(db, id: id, scope: scope, time: time)
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return node
    }

    public func graphNeighbors(_ query: GraphNeighborQuery, after cursor: GraphNeighborCursor? = nil, limit: Int = 20)
        async throws -> GraphNeighborPage
    {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        if let cursor, cursor.query != query || cursor.generation != generation { throw StoreError.conflict }
        let page = try await read { db in
            try GraphNeighborReader.page(db, query: query, after: cursor?.position, limit: min(20, max(1, limit)))
        }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return GraphNeighborPage(
            neighbors: page.0,
            next: page.1.map { GraphNeighborCursor(query: query, generation: generation, position: $0) })
    }
}

enum GraphNeighborReader {
    struct Position: Sendable {
        let edge: String
        /// Nil when the edge was returned or has no remaining evidence.
        let evidence: String?
    }

    private static let edgeLimit = 64
    private static let proofLimit = 64

    static func page(_ db: Database, query: GraphNeighborQuery, after cursor: Position?, limit: Int) throws
        -> ([GraphNeighbor], Position?)
    {
        guard let root = try node(db, id: query.nodeID, scope: query.scope, time: query.time) else { return ([], nil) }
        let scopes = String(decoding: try JSONEncoder().encode(query.scope.relationScopes.sorted()), as: UTF8.self)
        let predicates = try query.predicates.map {
            String(decoding: try JSONEncoder().encode($0.map(\.rawValue).sorted()), as: UTF8.self)
        }
        let candidates = try Row.fetchAll(
            db,
            sql: """
                SELECT id,src_key,dst_key,layer,type,status,basis FROM edge
                WHERE (src_key=:root OR dst_key=:root) AND src_key<>dst_key
                  AND status IN ('accepted','ended','superseded')
                  AND (layer IN ('A','C','E') OR (:mentions AND layer='B'))
                  AND (scope_key IS NULL OR scope_key IN (SELECT value FROM json_each(:scopes)))
                  AND (:predicates IS NULL OR
                    (CASE WHEN type GLOB 'PROPERTY:*' THEN 'PROPERTY' ELSE type END)
                      IN (SELECT value FROM json_each(:predicates)))
                  AND (:previous IS NULL OR id>:previous OR (id=:previous AND :partial))
                ORDER BY id LIMIT :bound
                """,
            arguments: [
                "root": root.id, "mentions": query.includeMentions, "scopes": scopes, "predicates": predicates,
                "previous": cursor?.edge, "partial": cursor?.evidence != nil, "bound": edgeLimit + 1,
            ])
        var result: [GraphNeighbor] = []
        var remaining = proofLimit
        var position = cursor
        let mentionNames = GraphMentionValidation.ReadNames()
        for (index, edge) in candidates.enumerated() {
            try Task.checkCancellation()
            if index == edgeLimit || remaining == 0 || result.count == limit { return (result, position) }
            let id: String = edge["id"]
            position = Position(edge: id, evidence: nil)
            let sourceID: String = edge["src_key"]
            let targetID: String = edge["dst_key"]
            let otherID = root.id == sourceID ? targetID : sourceID
            guard let other = try node(db, id: otherID, scope: query.scope, time: query.time),
                let layer = GraphNeighbor.Layer(rawValue: edge["layer"]),
                let predicate = GraphNeighbor.Predicate(stored: edge["type"]),
                let status = GraphNeighbor.Status(rawValue: edge["status"])
            else { continue }

            let previous = cursor?.edge == id ? cursor?.evidence : nil
            let proofs = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM edge_evidence WHERE edge_id=?1 AND (?2 IS NULL OR id>?2)
                    ORDER BY id LIMIT ?3
                    """, arguments: [id, previous, min(remaining, 12) + 1])

            let count = min(remaining, 12)
            var found = false
            for evidenceID in proofs.prefix(count) {
                remaining -= 1
                try Task.checkCancellation()
                guard
                    let evidence = try GraphEvidenceReader.location(
                        db, id: evidenceID, scope: query.scope, time: query.time, mentionNames: mentionNames)
                else { continue }
                let source = root.id == sourceID ? root : other
                let target = root.id == targetID ? root : other
                result.append(
                    GraphNeighbor(
                        id: id, source: source, target: target, layer: layer, predicate: predicate, status: status,
                        evidenceID: evidenceID, evidenceKind: evidence.source.kind, observedAt: evidence.observedAt,
                        time: evidence.time,
                        taint: TaintRuns.maximum(evidence.taint, TaintRuns.maximum(source.taint, target.taint)),
                        attendance: GraphNeighbor.attendance(edge["basis"], kind: evidence.source.kind)))
                found = true
                break
            }
            if !found, proofs.count > count {
                return (result, Position(edge: id, evidence: proofs[count - 1]))
            }
        }
        return (result, nil)
    }

    static func node(
        _ db: Database, id: String, scope: GraphEvidenceScope, time: GraphTimeFilter
    ) throws -> GraphNodeSummary? {
        guard
            let node = try Row.fetchOne(
                db.cachedStatement(sql: "SELECT kind,note_id FROM graph_node WHERE key=?"), arguments: [id]),
            let kind = GraphNodeSummary.Kind(rawValue: node["kind"])
        else { return nil }
        if scope.ownerIdentities, kind == .person || kind == .organization {
            let instant: Date? = if case .asOf(let date) = time { date } else { nil }
            if let owner = try GraphIdentityJournal.visibleOwner(db, nodeKey: id, asOf: instant) {
                return GraphNodeSummary(id: id, kind: kind, title: owner.displayName, taint: .firstParty)
            }
        }
        let title: String?
        var taint = TaintLabel.firstParty
        switch kind {
        case .note:
            guard let note: String = node["note_id"], id == NoteGraph.noteKey(note),
                scope.notes.contains(note),
                let row = try Row.fetchOne(
                    db.cachedStatement(
                        sql: "SELECT title,created_at FROM note WHERE id=? AND trashed_at IS NULL AND is_template=0"),
                    arguments: [note]),
                existed(row["created_at"], at: time)
            else { return nil }
            title = try visibleTitle(db, title: row["title"], kind: "note", id: note, time: time)
            if try db.tableExists("source_item"),
                try Int.fetchOne(
                    db.cachedStatement(sql: "SELECT 1 FROM source_item WHERE note_id=? LIMIT 1"), arguments: [note])
                    != nil
            {
                taint = .thirdParty
            }
        case .meeting:
            guard id.hasPrefix("meeting:") else { return nil }
            let meeting = String(id.dropFirst("meeting:".count))
            guard scope.meetings.contains(meeting),
                let row = try Row.fetchOne(
                    db.cachedStatement(
                        sql: "SELECT title,started_at FROM meeting WHERE id=? AND state='done' AND trashed_at IS NULL"),
                    arguments: [meeting]),
                existed(row["started_at"], at: time)
            else { return nil }
            title = try visibleTitle(db, title: row["title"], kind: "meeting", id: meeting, time: time)
            taint = .mixed
        default:
            guard try db.tableExists("entity"),
                let entity = try Row.fetchOne(
                    db.cachedStatement(sql: "SELECT display_name,lineage_id FROM entity WHERE node_key=? AND kind=?"),
                    arguments: [id, kind.rawValue]),
                let provenance = try GraphEvidenceReader.entityTaint(
                    db, lineage: entity["lineage_id"], scope: scope, time: time)
            else { return nil }
            title = entity["display_name"]
            taint = provenance
        }
        let safe = title.flatMap { title -> String? in
            let normalized = title.precomposedStringWithCompatibilityMapping
            guard !normalized.isEmpty, normalized.count <= 160, !normalized.contains("@"),
                !normalized.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return nil }
            return title
        }
        return GraphNodeSummary(id: id, kind: kind, title: safe ?? kind.rawValue.capitalized, taint: taint)
    }

    private static func existed(_ stamp: String?, at time: GraphTimeFilter) -> Bool {
        guard let date = stamp.flatMap(GraphEvidenceReader.graphDate) else { return false }
        if case .asOf(let instant) = time { return date <= instant }
        return true
    }

    /// Without retained title history, show a type label when this note or meeting was renamed after the cutoff.
    private static func visibleTitle(
        _ db: Database, title: String?, kind: String, id: String, time: GraphTimeFilter
    ) throws -> String? {
        guard case .asOf(let at) = time else { return title }
        let changed = try Int.fetchOne(
            db.cachedStatement(
                sql: """
                    SELECT 1 FROM change_field f JOIN change_set c ON c.id=f.change_set_id
                    WHERE f.object_kind=? AND f.object_id=? AND f.field_name='title' AND c.created_at>? LIMIT 1
                    """), arguments: [kind, id, StoreTime.string(from: at)])
        return changed == nil ? title : nil
    }

}
