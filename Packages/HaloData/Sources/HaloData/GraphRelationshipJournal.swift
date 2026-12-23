import CryptoKit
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

    fileprivate var unphrased: Self { Self(instant: instant, zone: zone, precision: precision) }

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

/// One owner edit that closes the assertion it replaces and opens the new one in the same change set.
public struct GraphRelationshipReplacement: Equatable, Sendable {
    public let relationship: GraphRelationshipEdit
    public let closed: GraphRelationshipEdit
    /// The rest of the old assertion, when the replacement ends before it does.
    public let remainder: GraphRelationshipEdit?
    public var changeSetID: String { relationship.changeSetID }
}

/// A replacement that a note or a meeting suggests. Nothing changes until the owner approves it, and approval keeps
/// the taint of the words it came from.
public struct GraphWorkplaceProposal: Identifiable, Equatable, Sendable {
    public let id: String
    public let target: GraphWorkplaceTarget
    public let company: GraphOwnerIdentity
    public let start: GraphRelationshipBound
    public let end: GraphRelationshipBound?
    public let source: GraphEvidenceLocation.Source
    public let taint: TaintLabel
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

    /// Closes one accepted assertion at the stated boundary and opens another company in its place, in one change set.
    /// When the replacement ends first, the old assertion continues after it. Refuses a boundary outside the old
    /// assertion and one that overlaps another assertion of the new company.
    public func replaceWorksAt(
        _ target: GraphWorkplaceTarget, with company: GraphOwnerIdentity, start: GraphRelationshipBound,
        end: GraphRelationshipBound? = nil, at time: Date
    ) async throws -> GraphRelationshipReplacement {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                try GraphRelationshipJournal.replace(
                    db, target, with: company, start: start.validated(), end: end?.validated(),
                    stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }

    /// Queues a replacement that a current note or a finished meeting suggests. The owner's assertion stays as it is.
    /// Returns the review key; the same proposal is queued once.
    public func proposeWorkplaceReplacement(
        _ target: GraphWorkplaceTarget, with company: GraphOwnerIdentity, start: GraphRelationshipBound,
        end: GraphRelationshipBound? = nil, from source: GraphEvidenceLocation.Source, at time: Date
    ) async throws -> String {
        try await exclusive {
            try await self.write { db in
                try GraphRelationshipJournal.propose(
                    db, target, with: company, start: start.validated(), end: end?.validated(), from: source,
                    stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }

    /// Proposals that still fit what the owner last said. One about an assertion that changed is not returned.
    public func workplaceProposals(scope: GraphEvidenceScope, limit: Int = 20) async throws -> [GraphWorkplaceProposal]
    {
        guard scope.ownerIdentities, limit > 0 else { return [] }
        let generation = try await vaultExportGeneration()
        let result = try await read { db in
            try GraphRelationshipJournal.proposals(db, scope: scope, limit: min(20, limit))
        }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return result
    }

    public func approveWorkplaceProposal(_ proposal: GraphWorkplaceProposal, scope: GraphEvidenceScope, at time: Date)
        async throws -> GraphRelationshipReplacement
    {
        try await exclusiveWithGraphWithdrawal {
            try await self.write { db in
                guard scope.ownerIdentities,
                    try GraphRelationshipJournal.proposals(db, scope: scope, limit: 1, key: proposal.id).first
                        == proposal
                else { throw StoreError.conflict }
                return try GraphRelationshipJournal.replace(
                    db, proposal.target, with: proposal.company, start: proposal.start, end: proposal.end,
                    taint: proposal.taint, stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }
}

enum GraphRelationshipJournal {
    static let objectKind = "graph_relationship"

    static let reviewKind = "workplace-replace"

    private struct State: Codable, Equatable {
        let relationship: GraphOwnerRelationship
        let hidden: Bool
        /// Set when a replacement closed this assertion. Rows written before replacements have none.
        var superseded: Bool?
        /// The label of the words an approved proposal came from. Absent when the owner wrote it.
        var source: String?

        var status: String { relationship.end == nil ? "accepted" : superseded == true ? "superseded" : "ended" }
        var taint: TaintLabel { source.flatMap(TaintLabel.init) ?? .firstParty }

        init(relationship: GraphOwnerRelationship, hidden: Bool, superseded: Bool? = nil, taint: TaintLabel) {
            self.relationship = relationship
            self.hidden = hidden
            self.superseded = superseded
            source = taint == .firstParty ? nil : taint.rawValue
        }
    }

    typealias Assertion = (relationship: GraphOwnerRelationship, taint: TaintLabel, superseded: Bool?)

    static func create(
        _ db: Database, person: GraphOwnerIdentity, company: GraphOwnerIdentity,
        start: GraphRelationshipBound, end: GraphRelationshipBound? = nil, superseded: Bool? = nil,
        taint: TaintLabel = .firstParty, stamp: String
    ) throws -> GraphRelationshipEdit {
        let members = try endpoints(db, person: person, company: company, stamp: stamp)
        let relation = GraphOwnerRelationship(
            id: LocalStore.newID(), revision: LocalStore.newID(), personID: person.id, companyID: company.id,
            start: start, end: end)
        try checkOverlap(db, relation)
        let state = State(relationship: relation, hidden: false, superseded: superseded, taint: taint)
        let set = try record(db, changes: [(nil, state)], message: "graph.relationship.create", stamp: stamp)
        try insert(db, state, set: set, members: members, stamp: stamp)
        return GraphRelationshipEdit(relationship: relation, changeSetID: set)
    }

    private static func endpoints(
        _ db: Database, person: GraphOwnerIdentity, company: GraphOwnerIdentity, stamp: String
    ) throws -> [String] {
        guard
            let source = try GraphIdentityJournal.endpointMember(
                db, key: person.id, kind: .person, expected: person, stamp: stamp),
            let destination = try GraphIdentityJournal.endpointMember(
                db, key: company.id, kind: .company, expected: company, stamp: stamp)
        else { throw StoreError.conflict }
        return [source, destination]
    }

    /// The edge, its owner membership and its one assertion receipt. The membership's revision is the change set that
    /// created the row, which is how `load` finds the first edit again.
    private static func insert(
        _ db: Database, _ state: State, set: String, members: [String], stamp: String
    ) throws {
        let relation = state.relationship
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,valid_from,valid_from_zone,valid_from_phrase,
                    valid_to,valid_to_zone,valid_to_phrase,recorded_at,status,author,change_set_id,scope_key)
                VALUES (?,?,?,'WORKS_AT','E',?,?,?,?,?,?,?,?,'owner',?,'owner')
                """,
            arguments: [
                relation.id, relation.personID, relation.companyID, relation.start.stamp, relation.start.zone,
                relation.start.phrase, relation.end?.stamp, relation.end?.zone, relation.end?.phrase, stamp,
                state.status, set,
            ])
        let member = LocalStore.newID()
        let lineage = LocalStore.newID()
        let evidence = LocalStore.newID()
        try db.execute(
            sql: """
                INSERT INTO graph_membership(id,kind,source_id,revision,scope,occurrence,observed_at,taint)
                VALUES (?1,'owner',?2,?3,'owner',?2,?4,?5)
                """, arguments: [member, relation.id, set, stamp, state.taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, member])
        for endpoint in members {
            try db.execute(sql: "INSERT INTO graph_dependency VALUES (?,?)", arguments: [lineage, endpoint])
        }
        try db.execute(
            sql: """
                INSERT INTO edge_evidence(id,edge_id,episode_kind,episode_id,observed_at,taint)
                VALUES (?1,?2,'owner_assertion',?2,?3,?4)
                """, arguments: [evidence, relation.id, stamp, state.taint.rawValue])
        try db.execute(sql: "INSERT INTO graph_edge_lineage VALUES (?,?)", arguments: [evidence, lineage])
    }

    /// Writes the current state of an existing row.
    private static func update(_ db: Database, _ state: State, set: String, stamp: String) throws {
        let r = state.relationship
        try db.execute(
            sql: """
                UPDATE edge SET valid_to=?,valid_to_zone=?,valid_to_phrase=?,status=?,expired_at=?,change_set_id=?
                WHERE id=?
                """,
            arguments: [
                r.end?.stamp, r.end?.zone, r.end?.phrase, state.status, state.hidden ? stamp : nil, set, r.id,
            ])
        try db.execute(
            sql: "UPDATE edge_evidence SET taint=?1 WHERE edge_id=?2 AND taint<>?1",
            arguments: [state.taint.rawValue, r.id])
        try db.execute(
            sql: """
                UPDATE graph_membership SET taint=?1
                WHERE kind='owner' AND scope='owner' AND source_id=?2 AND occurrence=?2 AND taint<>?1
                """, arguments: [state.taint.rawValue, r.id])
    }

    /// What a replacement would write. Both the owner's edit and a proposal are checked against it.
    private static func plan(
        _ db: Database, _ target: GraphWorkplaceTarget, with company: GraphOwnerIdentity,
        start: GraphRelationshipBound, end: GraphRelationshipBound?, taint: TaintLabel, stamp: String
    ) throws -> (old: State, closed: State, next: State, remainder: State?) {
        guard company.id != target.company.id, end.map({ $0.instant > start.instant }) != false
        else { throw StoreError.invalidQuery }
        guard let entry = try load(db, id: target.id, person: target.person, company: target.company, stamp: stamp),
            !entry.state.hidden, entry.stamp <= stamp, entry.state.relationship == target.relationship
        else { throw StoreError.conflict }
        let old = entry.state.relationship
        guard start.instant > old.start.instant, old.end.map({ start.instant < $0.instant }) != false
        else { throw StoreError.conflict }
        func relation(_ company: String, _ start: GraphRelationshipBound, _ end: GraphRelationshipBound?)
            -> GraphOwnerRelationship
        {
            GraphOwnerRelationship(
                id: LocalStore.newID(), revision: LocalStore.newID(), personID: old.personID, companyID: company,
                start: start, end: end)
        }
        // A state the old assertion did not overlap is one the owner stated for another time. Running over it is a
        // decision about that state too, so it is refused. A second job held alongside the old one is not in the way.
        for row in try intervals(db, person: old.personID, excluding: old.id)
        where row.overlaps(start.instant, end?.instant) && !row.overlaps(old.start.instant, old.end?.instant) {
            throw StoreError.conflict
        }
        // The words of the new date were said about the new company, so the old assertion keeps the instant only.
        // Its new edge came from the same words, so it carries their taint.
        let edgeTaint = TaintRuns.maximum(entry.state.taint, taint)
        let closed = GraphOwnerRelationship(
            id: old.id, revision: LocalStore.newID(), personID: old.personID, companyID: old.companyID,
            start: old.start, end: start.unphrased)
        var remainder: State?
        if let end, old.end.map({ end.instant < $0.instant }) != false {
            remainder = State(
                relationship: relation(old.companyID, end.unphrased, old.end), hidden: false,
                superseded: entry.state.superseded, taint: edgeTaint)
        }
        return (
            entry.state, State(relationship: closed, hidden: false, superseded: true, taint: edgeTaint),
            State(relationship: relation(company.id, start, end), hidden: false, taint: taint), remainder
        )
    }

    static func replace(
        _ db: Database, _ target: GraphWorkplaceTarget, with company: GraphOwnerIdentity,
        start: GraphRelationshipBound, end: GraphRelationshipBound?, taint: TaintLabel = .firstParty, stamp: String
    ) throws -> GraphRelationshipReplacement {
        let new = try endpoints(db, person: target.person, company: company, stamp: stamp)
        let same = try endpoints(db, person: target.person, company: target.company, stamp: stamp)
        let plan = try plan(db, target, with: company, start: start, end: end, taint: taint, stamp: stamp)
        try checkOverlap(db, plan.next.relationship)
        let opened = [plan.next] + (plan.remainder.map { [$0] } ?? [])
        let set = try record(
            db, changes: [(plan.old, plan.closed)] + opened.map { (nil, $0) },
            message: "graph.relationship.replace", stamp: stamp)
        try update(db, plan.closed, set: set, stamp: stamp)
        try insert(db, plan.next, set: set, members: new, stamp: stamp)
        if let remainder = plan.remainder { try insert(db, remainder, set: set, members: same, stamp: stamp) }
        func edit(_ state: State) -> GraphRelationshipEdit {
            GraphRelationshipEdit(relationship: state.relationship, changeSetID: set)
        }
        return GraphRelationshipReplacement(
            relationship: edit(plan.next), closed: edit(plan.closed), remainder: plan.remainder.map(edit))
    }

    static func propose(
        _ db: Database, _ target: GraphWorkplaceTarget, with company: GraphOwnerIdentity,
        start: GraphRelationshipBound, end: GraphRelationshipBound?, from source: GraphEvidenceLocation.Source,
        stamp: String
    ) throws -> String {
        let members = Set(
            try endpoints(db, person: target.person, company: company, stamp: stamp)
                + endpoints(db, person: target.person, company: target.company, stamp: stamp))
        guard let span = try GraphSourceSpan.current(db, source) else { throw StoreError.conflict }
        let plan = try plan(db, target, with: company, start: start, end: end, taint: span.taint, stamp: stamp)
        try checkOverlap(db, plan.next.relationship)
        let key = try proposalKey(target.relationship, company: company.id, start: start, end: end)
        guard
            try Int.fetchOne(db, sql: "SELECT 1 FROM graph_review WHERE dedup_key=?", arguments: [key]) == nil,
            let owned = try String.fetchOne(
                db,
                sql: """
                    SELECT l.primary_member FROM edge_evidence ev JOIN graph_edge_lineage g ON g.evidence_id=ev.id
                    JOIN graph_lineage l ON l.id=g.lineage_id WHERE ev.edge_id=?
                    """, arguments: [target.id])
        else { return key }
        let next = plan.next.relationship
        let lineage = try span.insertLineage(db, dependencies: members.union([owned]).sorted())
        try db.execute(
            sql: """
                INSERT INTO edge(id,src_key,dst_key,type,layer,valid_from,valid_from_zone,valid_from_phrase,
                    valid_to,valid_to_zone,valid_to_phrase,recorded_at,status,author)
                VALUES (?,?,?,'WORKS_AT','C',?,?,?,?,?,?,?,'suggested','system')
                """,
            arguments: [
                next.id, next.personID, next.companyID, start.stamp, start.zone, start.phrase, end?.stamp, end?.zone,
                end?.phrase, stamp,
            ])
        try span.insertEvidence(db, edge: next.id, lineage: lineage)
        try db.execute(sql: "INSERT INTO graph_review VALUES (?,?,?)", arguments: [key, reviewKind, lineage])
        return key
    }

    static func proposals(_ db: Database, scope: GraphEvidenceScope, limit: Int, key: String? = nil) throws
        -> [GraphWorkplaceProposal]
    {
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT r.dedup_key,e.*,ev.taint,ev.episode_kind,ev.episode_id,ev.chunk_id,ev.span_start,ev.span_end,
                       ev.quote_hash,primary_m.revision AS source_revision,owned.source_id AS replaces
                FROM graph_review r JOIN graph_edge_lineage g ON g.lineage_id=r.lineage_id
                JOIN edge_evidence ev ON ev.id=g.evidence_id JOIN edge e ON e.id=ev.edge_id
                JOIN graph_lineage l ON l.id=r.lineage_id JOIN graph_membership primary_m ON primary_m.id=l.primary_member
                JOIN graph_dependency d ON d.lineage_id=l.id
                JOIN graph_membership owned ON owned.id=d.member_id AND owned.kind='owner'
                JOIN edge old ON old.id=owned.source_id AND old.type='WORKS_AT' AND old.layer='E'
                WHERE r.kind=?1 AND e.status='suggested' AND (?2 IS NULL OR r.dedup_key=?2)
                  AND NOT EXISTS (SELECT 1 FROM suppression s WHERE s.scope='card' AND s.rule_key=r.dedup_key)
                ORDER BY e.recorded_at DESC,r.dedup_key
                """, arguments: [reviewKind, key])
        var result: [GraphWorkplaceProposal] = []
        while result.count < limit, let row = try rows.next() {
            try Task.checkCancellation()
            let id: String = row["episode_id"]
            guard let first: Int = row["span_start"], let last: Int = row["span_end"], first < last else { continue }
            let source: GraphEvidenceLocation.Source
            if row["episode_kind"] as String == "note" {
                guard scope.notes.contains(id) else { continue }
                source = .note(id: id, version: row["source_revision"], range: first..<last)
            } else {
                guard scope.meetings.contains(id), let revision = Int(row["source_revision"] as String),
                    let block: String = row["chunk_id"]
                else { continue }
                source = .meeting(id: id, revision: revision, block: block, range: first..<last)
            }
            guard let span = try GraphSourceSpan.current(db, source), span.hash == row["quote_hash"] as String?,
                let owned = try current(db, id: row["replaces"]), owned.personID == row["src_key"] as String,
                let person = try GraphIdentityJournal.visibleOwner(db, nodeKey: owned.personID, asOf: nil),
                let old = try GraphIdentityJournal.visibleOwner(db, nodeKey: owned.companyID, asOf: nil),
                let company = try GraphIdentityJournal.visibleOwner(db, nodeKey: row["dst_key"], asOf: nil),
                let start = bound(row, "valid_from")
            else { continue }
            let proposal = GraphWorkplaceProposal(
                id: row["dedup_key"], target: GraphWorkplaceTarget(relationship: owned, person: person, company: old),
                company: company, start: start, end: bound(row, "valid_to"), source: source, taint: span.taint)
            guard try proposalKey(owned, company: company.id, start: start, end: proposal.end) == proposal.id
            else { continue }
            result.append(proposal)
        }
        return result
    }

    /// Holds the revision the proposal was made against, so a later edit retires it and Undo brings it back.
    private static func proposalKey(
        _ owned: GraphOwnerRelationship, company: String, start: GraphRelationshipBound, end: GraphRelationshipBound?
    ) throws -> String {
        let parts = [owned.id, owned.revision, owned.personID, company, start.stamp, end?.stamp ?? ""]
        return SHA256.hash(data: try JSONEncoder().encode(parts)).map { String(format: "%02x", $0) }.joined()
    }

    /// The row keeps the instant, zone and words. Midnight there is a date.
    private static func bound(_ row: Row, _ column: String) -> GraphRelationshipBound? {
        guard let stamp: String = row[column], let instant = GraphEvidenceReader.graphDate(stamp),
            let zone: String = row["\(column)_zone"], let tz = TimeZone(identifier: zone)
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return GraphRelationshipBound(
            instant: instant, zone: zone, precision: calendar.startOfDay(for: instant) == instant ? .day : .instant,
            phrase: row["\(column)_phrase"])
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
            db, before: entry.state,
            after: State(
                relationship: next, hidden: true, superseded: entry.state.superseded, taint: entry.state.taint),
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
            db, before: entry.state, after: State(relationship: next, hidden: false, taint: entry.state.taint),
            message: "graph.relationship.end", stamp: stamp)
        return GraphRelationshipEdit(relationship: next, changeSetID: set)
    }

    private struct Interval {
        let company: String
        let start: Date
        let end: Date?

        /// Half open, so adjacent intervals do not overlap.
        func overlaps(_ start: Date, _ end: Date?) -> Bool {
            (self.end.map { start < $0 } ?? true) && (end.map { self.start < $0 } ?? true)
        }
    }

    /// The person's accepted assertions, past ones too.
    private static func intervals(_ db: Database, person: String, excluding id: String) throws -> [Interval] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT dst_key,valid_from,valid_to FROM edge WHERE src_key=? AND id<>?
                  AND type='WORKS_AT' AND scope_key='owner' AND expired_at IS NULL AND status<>'suggested'
                """, arguments: [person, id]
        ).map { row in
            let end: String? = row["valid_to"]
            guard let start = (row["valid_from"] as String?).flatMap(GraphEvidenceReader.graphDate),
                end == nil || end.flatMap(GraphEvidenceReader.graphDate) != nil
            else { throw StoreError.conflict }
            return Interval(company: row["dst_key"], start: start, end: end.flatMap(GraphEvidenceReader.graphDate))
        }
    }

    private static func checkOverlap(_ db: Database, _ relation: GraphOwnerRelationship) throws {
        for row in try intervals(db, person: relation.personID, excluding: relation.id)
        where row.company == relation.companyID && row.overlaps(relation.start.instant, relation.end?.instant) {
            throw StoreError.conflict
        }
    }

    /// Every accepted workplace of one person or company, past ones too.
    static func assertions(_ db: Database, of key: String) throws -> [Assertion] {
        try String.fetchAll(
            db,
            sql: """
                SELECT id FROM edge WHERE (src_key=?1 OR dst_key=?1) AND type='WORKS_AT' AND layer='E'
                  AND expired_at IS NULL ORDER BY valid_from,id
                """, arguments: [key]
        ).compactMap { try assertion(db, id: $0) }
    }

    static func current(_ db: Database, id: String) throws -> GraphOwnerRelationship? {
        try assertion(db, id: id)?.relationship
    }

    static func assertion(_ db: Database, id: String) throws -> Assertion? {
        guard let entry = try load(db, id: id), !entry.state.hidden else { return nil }
        return (entry.state.relationship, entry.state.taint, entry.state.superseded)
    }

    private static func load(
        _ db: Database, id: String, person: GraphOwnerIdentity? = nil, company: GraphOwnerIdentity? = nil,
        stamp: String? = nil
    ) throws -> (state: State, stamp: String)? {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT e.*,c.created_at,f.after_value,l.id AS lineage,ev.taint AS evidence_taint FROM edge e
                JOIN change_set c ON c.id=e.change_set_id AND c.author='owner' AND c.undo_state<>'tombstone'
                JOIN change_field f ON f.change_set_id=c.id AND f.object_kind=? AND f.object_id=e.id AND f.field_name='state'
                JOIN edge_evidence ev ON ev.edge_id=e.id AND ev.episode_kind='owner_assertion' AND ev.episode_id=e.id
                JOIN graph_edge_lineage g ON g.evidence_id=ev.id JOIN graph_lineage l ON l.id=g.lineage_id
                JOIN graph_membership m ON m.id=l.primary_member AND m.kind='owner' AND m.scope='owner'
                JOIN change_set origin ON origin.id=m.revision
                  AND origin.message_key IN ('graph.relationship.create','graph.relationship.replace')
                JOIN change_field initial ON initial.change_set_id=origin.id AND initial.object_id=e.id
                  AND initial.object_kind=f.object_kind AND initial.field_name='state' AND initial.before_value IS NULL
                WHERE e.id=? AND e.type='WORKS_AT' AND e.layer='E' AND e.author='owner' AND e.scope_key='owner'
                  AND origin.author='owner' AND origin.undo_state<>'tombstone' AND origin.created_at=e.recorded_at
                  AND m.source_id=e.id AND m.occurrence=e.id AND m.observed_at=e.recorded_at AND m.taint=ev.taint
                  AND ev.observed_at=e.recorded_at AND ev.chunk_id IS NULL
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
            state.status == row["status"] as String, state.taint.rawValue == row["evidence_taint"] as String,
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
                WHERE change_set_id=? AND object_kind=? AND field_name='state' ORDER BY object_id
                """, arguments: [set, objectKind])
        guard !fields.isEmpty else { throw StoreError.invalidJournal }
        var inverse: [(before: State?, after: State)] = []
        for field in fields {
            guard let expected = try decode(field["after_value"]),
                expected.relationship.id == field["object_id"] as String
            else { throw StoreError.invalidJournal }
            guard let entry = try load(db, id: expected.relationship.id), entry.state == expected else {
                // One assertion moved on. Taking back only the others would leave both companies open at once.
                inverse = []
                break
            }
            guard stamp >= entry.stamp else { throw StoreError.conflict }
            let previous =
                try decode(field["before_value"])
                ?? State(
                    relationship: expected.relationship, hidden: true, superseded: expected.superseded,
                    taint: expected.taint)
            guard previous.relationship.id == expected.relationship.id,
                previous.relationship.personID == expected.relationship.personID,
                previous.relationship.companyID == expected.relationship.companyID,
                previous.relationship.start == expected.relationship.start
            else { throw StoreError.invalidJournal }
            inverse.append((expected, previous))
        }
        var recorded: String?
        if !inverse.isEmpty {
            let undone = try record(db, changes: inverse, message: "graph.relationship.undo", stamp: stamp)
            for change in inverse { try update(db, change.after, set: undone, stamp: stamp) }
            // Every row is in its final place now, so an overlap here is with another edit.
            for change in inverse where !change.after.hidden { try checkOverlap(db, change.after.relationship) }
            recorded = undone
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: recorded == nil ? ["state"] : [],
            recordedChangeSetID: recorded)
    }

    /// Keeps the surviving half of an edit whose other assertion is being erased: a replacement names two companies.
    /// Returns the sets that still hold a surviving assertion; the caller withdraws the rest.
    static func detach(_ db: Database, sets: Set<String>, erased: [String]) throws -> Set<String> {
        let encoder = JSONEncoder()
        func json(_ value: some Encodable) throws -> String {
            String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT change_set_id,object_id FROM change_field
                WHERE object_kind=?1 AND change_set_id IN (SELECT value FROM json_each(?2))
                  AND object_id NOT IN (SELECT value FROM json_each(?3)) ORDER BY object_id
                """, arguments: [objectKind, try json(sets.sorted()), try json(erased)])
        let kept = Dictionary(grouping: rows) { $0["change_set_id"] as String }
        for (set, fields) in kept {
            try db.execute(
                sql: """
                    DELETE FROM change_field WHERE change_set_id=? AND object_kind=?
                      AND object_id IN (SELECT value FROM json_each(?))
                    """, arguments: [set, objectKind, try json(erased)])
            try db.execute(
                sql: "UPDATE change_set SET message_refs=? WHERE id=?",
                arguments: [try json(fields.map { ["kind": objectKind, "id": $0["object_id"] as String] }), set])
        }
        return Set(kept.keys)
    }

    private static func apply(_ db: Database, before: State, after: State, message: String, stamp: String) throws
        -> String
    {
        if !after.hidden { try checkOverlap(db, after.relationship) }
        let set = try record(db, changes: [(before, after)], message: message, stamp: stamp)
        try update(db, after, set: set, stamp: stamp)
        return set
    }

    private static func record(
        _ db: Database, changes: [(before: State?, after: State)], message: String, stamp: String
    ) throws -> String {
        func encode(_ value: State) throws -> String {
            String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        let refs = changes.map { ["kind": objectKind, "id": $0.after.relationship.id] }
        return try ChangeJournal.insertSet(
            db, refs: String(decoding: try JSONEncoder().encode(refs), as: UTF8.self), author: .owner, turnID: nil,
            messageKey: message, createdAt: stamp,
            fields: try changes.map { change in
                ChangeJournal.Field(
                    kind: objectKind, objectID: change.after.relationship.id, name: "state",
                    beforeValue: try change.before.map(encode), afterValue: try encode(change.after))
            })
    }

    private static func decode(_ value: String?) throws -> State? {
        guard let value else { return nil }
        return try JSONDecoder().decode(State.self, from: Data(value.utf8))
    }
}
