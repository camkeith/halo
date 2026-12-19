import Foundation
import GRDB
import HaloCore

public struct GraphRelationshipBound: Codable, Equatable, Sendable {
    public enum Precision: String, Codable, Sendable {
        case instant
        case day
    }

    public let instant: Date
    public let zone: String
    public let precision: Precision
    public let phrase: String?

    public init(instant: Date, zone: String, precision: Precision, phrase: String? = nil) {
        self.instant = instant
        self.zone = zone
        self.precision = precision
        self.phrase = phrase
    }

    fileprivate var stamp: String { StoreTime.retrievalStamp(from: instant) }

    fileprivate func validated() throws -> Self {
        guard instant >= Date.distantPast, instant <= Date.distantFuture,
            let tz = TimeZone(identifier: zone),
            zone == "UTC" || zone == "GMT" || zone.contains("/") || TimeZone.knownTimeZoneIdentifiers.contains(zone),
            let date = StoreTime.retrievalDate(from: stamp)
        else { throw StoreError.invalidQuery }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        guard precision != .day || calendar.startOfDay(for: date) == date else { throw StoreError.invalidQuery }
        return Self(instant: date, zone: zone, precision: precision, phrase: phrase)
    }
}

public struct GraphOwnerRelationship: Codable, Equatable, Sendable {
    public let id: String
    public let revision: String
    public let personID: String
    public let companyID: String
    public let start: GraphRelationshipBound
    public let end: GraphRelationshipBound?
}

public struct GraphRelationshipEdit: Equatable, Sendable {
    public let relationship: GraphOwnerRelationship
    public let changeSetID: String
}

public enum GraphWorkplaceAction: Hashable, Sendable {
    case end
    case remove
}

public struct GraphWorkplaceTarget: Identifiable, Equatable, Sendable {
    public let relationship: GraphOwnerRelationship
    public let person: GraphOwnerIdentity
    public let company: GraphOwnerIdentity
    public var id: String { relationship.id }
}

extension LocalStore {
    /// Only All time may offer workplace edits. Capture all three revisions in the proof's read transaction.
    public func workplaceTarget(
        evidenceID: String, scope: GraphEvidenceScope, time: GraphTimeFilter, action: GraphWorkplaceAction
    ) async throws
        -> GraphWorkplaceTarget?
    {
        try Task.checkCancellation()
        guard case .during(nil) = time, let presentation = await graphPresentationFence.presentationID else {
            return nil
        }
        let generation = try await vaultExportGeneration()
        let target = try await read { db -> GraphWorkplaceTarget? in
            guard let proof = try GraphEvidenceReader.location(db, id: evidenceID, scope: scope, time: time),
                case .owner(let id, let revision) = proof.source,
                let relationship = try GraphRelationshipJournal.current(db, id: id),
                relationship.revision == revision, action == .remove || relationship.end == nil,
                let person = try GraphIdentityJournal.visibleOwner(db, nodeKey: relationship.personID, asOf: nil),
                let company = try GraphIdentityJournal.visibleOwner(db, nodeKey: relationship.companyID, asOf: nil)
            else { return nil }
            return GraphWorkplaceTarget(relationship: relationship, person: person, company: company)
        }
        try Task.checkCancellation()
        guard let target, try await vaultExportGeneration() == generation,
            await graphPresentationFence.presentationID == presentation
        else { return nil }
        try Task.checkCancellation()
        return target
    }

    public func createWorksAt(
        person: GraphOwnerIdentity, company: GraphOwnerIdentity, start: GraphRelationshipBound, at time: Date
    ) async throws -> GraphRelationshipEdit {
        try await exclusive {
            try await self.write { db in
                try GraphRelationshipJournal.create(
                    db, person: person, company: company, start: start.validated(),
                    stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }

    public func removeWorksAt(_ target: GraphWorkplaceTarget, at time: Date) async throws -> GraphRelationshipEdit {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphRelationshipJournal.remove(db, target: target, stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }

    public func endWorksAt(
        id: String, expectedRevision: String, person: GraphOwnerIdentity, company: GraphOwnerIdentity,
        end: GraphRelationshipBound, at time: Date
    ) async throws -> GraphRelationshipEdit {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphRelationshipJournal.end(
                    db, id: id, expected: expectedRevision, person: person, company: company,
                    end: end.validated(), stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }
}

enum GraphRelationshipJournal {
    static let objectKind = "graph_relationship"

    private struct State: Codable, Equatable {
        let relationship: GraphOwnerRelationship
        let hidden: Bool
    }

    static func create(
        _ db: Database, person: GraphOwnerIdentity, company: GraphOwnerIdentity,
        start: GraphRelationshipBound, end: GraphRelationshipBound? = nil, stamp: String
    ) throws -> GraphRelationshipEdit {
        guard
            let source = try GraphIdentityJournal.endpointMember(
                db, key: person.id, kind: .person, expected: person, stamp: stamp),
            let destination = try GraphIdentityJournal.endpointMember(
                db, key: company.id, kind: .company, expected: company, stamp: stamp)
        else { throw StoreError.conflict }
        let id = LocalStore.newID()
        let relation = GraphOwnerRelationship(
            id: id, revision: LocalStore.newID(), personID: person.id, companyID: company.id, start: start, end: end)
        try checkOverlap(db, relation)
        let set = try record(
            db, before: nil, after: State(relationship: relation, hidden: false),
            message: "graph.relationship.create", stamp: stamp)
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,valid_from,valid_from_zone,valid_from_phrase,
                    valid_to,valid_to_zone,valid_to_phrase,recorded_at,status,author,change_set_id,scope_key)
                VALUES (?,?,?,'WORKS_AT','E',?,?,?,?,?,?,?,?,'owner',?,'owner')
                """,
            arguments: [
                id, person.id, company.id, start.stamp, start.zone, start.phrase, end?.stamp, end?.zone, end?.phrase,
                stamp, end == nil ? "accepted" : "ended", set,
            ])
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        let evidence = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,scope,occurrence,observed_at,taint)
                VALUES (?1,'owner',?2,?3,'owner',?2,?4,'first-party')
                """, arguments: [member, id, set, stamp])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        try db.execute(
            sql: "INSERT INTO graph_dependency VALUES (?1,?2),(?1,?3)", arguments: [lineage, source, destination])
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,observed_at,taint)
                VALUES (?1,?2,'owner_assertion',?2,?3,'first-party')
                """, arguments: [evidence, id, stamp])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [evidence, lineage])
        return GraphRelationshipEdit(relationship: relation, changeSetID: set)
    }

    static func remove(_ db: Database, target: GraphWorkplaceTarget, stamp: String) throws -> GraphRelationshipEdit {
        guard let entry = try load(db, id: target.id, person: target.person, company: target.company, stamp: stamp),
            !entry.state.hidden, entry.stamp <= stamp, entry.state.relationship == target.relationship
        else { throw StoreError.conflict }
        let old = entry.state.relationship
        let next = GraphOwnerRelationship(
            id: old.id, revision: LocalStore.newID(), personID: old.personID, companyID: old.companyID,
            start: old.start, end: old.end)
        let set = try apply(
            db, before: entry.state, after: State(relationship: next, hidden: true),
            message: "graph.relationship.remove", stamp: stamp)
        return GraphRelationshipEdit(relationship: next, changeSetID: set)
    }

    static func end(
        _ db: Database, id: String, expected: String, person: GraphOwnerIdentity, company: GraphOwnerIdentity,
        end: GraphRelationshipBound, stamp: String
    ) throws -> GraphRelationshipEdit {
        guard let entry = try load(db, id: id, person: person, company: company, stamp: stamp),
            !entry.state.hidden, entry.stamp <= stamp
        else { throw StoreError.conflict }
        let old = entry.state.relationship
        guard old.revision == expected, old.end == nil else { throw StoreError.conflict }
        guard end.instant > old.start.instant else { throw StoreError.invalidQuery }
        let next = GraphOwnerRelationship(
            id: id, revision: LocalStore.newID(), personID: person.id, companyID: company.id, start: old.start, end: end
        )
        let set = try apply(
            db, before: entry.state, after: State(relationship: next, hidden: false),
            message: "graph.relationship.end", stamp: stamp)
        return GraphRelationshipEdit(relationship: next, changeSetID: set)
    }

    private static func checkOverlap(_ db: Database, _ relation: GraphOwnerRelationship) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT valid_from,valid_to FROM edge WHERE src_key=? AND dst_key=? AND id<>?
                  AND type='WORKS_AT' AND scope_key='owner' AND expired_at IS NULL AND status<>'suggested'
                """, arguments: [relation.personID, relation.companyID, relation.id])
        for row in rows {
            let start: String? = row["valid_from"]
            let end: String? = row["valid_to"]
            guard let lower = start.flatMap(GraphEvidenceReader.graphDate),
                end == nil || end.flatMap(GraphEvidenceReader.graphDate) != nil
            else { throw StoreError.conflict }
            if let upper = end.flatMap(GraphEvidenceReader.graphDate), upper <= relation.start.instant { continue }
            if let upper = relation.end?.instant, upper <= lower { continue }
            throw StoreError.conflict
        }
    }

    /// Every workplace the owner stated for one person or company, past ones too.
    static func relationships(_ db: Database, of key: String) throws -> [GraphOwnerRelationship] {
        try String.fetchAll(
            db,
            sql: """
                SELECT id FROM edge WHERE (src_key=?1 OR dst_key=?1) AND type='WORKS_AT' AND layer='E'
                  AND expired_at IS NULL ORDER BY valid_from,id
                """, arguments: [key]
        ).compactMap { try current(db, id: $0) }
    }

    static func current(_ db: Database, id: String) throws -> GraphOwnerRelationship? {
        guard let entry = try load(db, id: id), !entry.state.hidden else { return nil }
        return entry.state.relationship
    }

    private static func load(
        _ db: Database, id: String, person: GraphOwnerIdentity? = nil, company: GraphOwnerIdentity? = nil,
        stamp: String? = nil
    ) throws -> (state: State, stamp: String)? {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT e.*,c.created_at,f.after_value,l.id AS lineage FROM edge e
                JOIN change_set c ON c.id=e.change_set_id AND c.author='owner' AND c.undo_state<>'tombstone'
                JOIN change_field f ON f.change_set_id=c.id AND f.object_kind=? AND f.object_id=e.id AND f.field_name='state'
                JOIN edge_evidence ev ON ev.edge_id=e.id AND ev.episode_kind='owner_assertion' AND ev.episode_id=e.id
                JOIN graph_edge_lineage g ON g.evidence_id=ev.id JOIN graph_lineage l ON l.id=g.lineage_id
                JOIN graph_membership m ON m.id=l.primary_member AND m.kind='owner' AND m.scope='owner'
                JOIN change_set origin ON origin.id=m.revision AND origin.message_key='graph.relationship.create'
                JOIN change_field initial ON initial.change_set_id=origin.id AND initial.object_id=e.id
                  AND initial.object_kind=f.object_kind AND initial.field_name='state' AND initial.before_value IS NULL
                WHERE e.id=? AND e.type='WORKS_AT' AND e.layer='E' AND e.author='owner' AND e.scope_key='owner'
                  AND origin.author='owner' AND origin.undo_state<>'tombstone' AND origin.created_at=e.recorded_at
                  AND m.source_id=e.id AND m.occurrence=e.id AND m.observed_at=e.recorded_at AND m.taint='first-party'
                  AND ev.observed_at=e.recorded_at AND ev.taint='first-party' AND ev.chunk_id IS NULL
                  AND ev.span_start IS NULL AND ev.span_end IS NULL AND ev.anchor IS NULL AND ev.quote_hash IS NULL
                  AND NOT EXISTS (SELECT 1 FROM edge_evidence x WHERE x.edge_id=e.id AND x.id<>ev.id)
                """, arguments: [objectKind, id])
        guard rows.count == 1, let row = rows.first, let state = try decode(row["after_value"]) else { return nil }
        let r = state.relationship
        guard r.id == id, r.personID == row["src_key"] as String, r.companyID == row["dst_key"] as String?,
            (try? r.start.validated()) == r.start, (try? r.end?.validated()) == r.end,
            r.end.map({ $0.instant > r.start.instant }) != false,
            r.start.stamp == row["valid_from"] as String?, r.start.zone == row["valid_from_zone"] as String?,
            r.start.phrase == row["valid_from_phrase"] as String?, r.end?.stamp == row["valid_to"] as String?,
            r.end?.zone == row["valid_to_zone"] as String?, r.end?.phrase == row["valid_to_phrase"] as String?,
            (r.end == nil ? "accepted" : "ended") == row["status"] as String,
            state.hidden == ((row["expired_at"] as String?) != nil),
            let source = try GraphIdentityJournal.endpointMember(
                db, key: r.personID, kind: .person, expected: person, stamp: stamp),
            let destination = try GraphIdentityJournal.endpointMember(
                db, key: r.companyID, kind: .company, expected: company, stamp: stamp)
        else { return nil }
        let dependencies = try String.fetchAll(
            db, sql: "SELECT member_id FROM graph_dependency WHERE lineage_id=?", arguments: [row["lineage"] as String])
        guard Set(dependencies) == [source, destination] else { return nil }
        return (state, row["created_at"])
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        let fields = try Row.fetchAll(
            db,
            sql: """
                SELECT object_id,before_value,after_value FROM change_field
                WHERE change_set_id=? AND object_kind=? AND field_name='state'
                """, arguments: [set, objectKind])
        guard fields.count == 1, let field = fields.first, let expected = try decode(field["after_value"]),
            expected.relationship.id == field["object_id"] as String
        else { throw StoreError.invalidJournal }
        var inverse: String?
        if let entry = try load(db, id: expected.relationship.id), entry.state == expected {
            guard stamp >= entry.stamp else { throw StoreError.conflict }
            let previous = try decode(field["before_value"]) ?? State(relationship: expected.relationship, hidden: true)
            guard previous.relationship.id == expected.relationship.id,
                previous.relationship.personID == expected.relationship.personID,
                previous.relationship.companyID == expected.relationship.companyID,
                previous.relationship.start == expected.relationship.start
            else { throw StoreError.invalidJournal }
            inverse = try apply(db, before: expected, after: previous, message: "graph.relationship.undo", stamp: stamp)
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["state"] : [], recordedChangeSetID: inverse)
    }

    private static func apply(_ db: Database, before: State, after: State, message: String, stamp: String) throws
        -> String
    {
        let r = after.relationship
        if !after.hidden { try checkOverlap(db, r) }
        let set = try record(db, before: before, after: after, message: message, stamp: stamp)
        try db.execute(
            sql: """
                UPDATE edge SET valid_to=?,valid_to_zone=?,valid_to_phrase=?,status=?,expired_at=?,change_set_id=?
                WHERE id=?
                """,
            arguments: [
                r.end?.stamp, r.end?.zone, r.end?.phrase, r.end == nil ? "accepted" : "ended",
                after.hidden ? stamp : nil, set, r.id,
            ])
        return set
    }

    private static func record(_ db: Database, before: State?, after: State, message: String, stamp: String) throws
        -> String
    {
        let id = after.relationship.id
        func encode(_ value: State) throws -> String {
            String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        return try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: message, createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: "state",
                    beforeValue: try before.map(encode), afterValue: try encode(after))
            ])
    }

    private static func decode(_ value: String?) throws -> State? {
        guard let value else { return nil }
        return try JSONDecoder().decode(State.self, from: Data(value.utf8))
    }
}
