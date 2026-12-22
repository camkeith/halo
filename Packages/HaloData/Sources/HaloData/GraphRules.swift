import CryptoKit
import Foundation
import GRDB
import HaloCore

/// Where a standing answer about a shared name counts.
public enum GraphRuleScope: String, Sendable, CaseIterable {
    case everywhere
    case notes
    case meetings

    fileprivate func covers(_ source: String) -> Bool {
        switch self {
        case .everywhere: source.hasPrefix("note:") || source.hasPrefix("meeting:")
        case .notes: source.hasPrefix("note:")
        case .meetings: source.hasPrefix("meeting:")
        }
    }
}

extension LocalStore {
    /// Records that two people, or two companies, are not the same. They cannot be merged, also not through a third
    /// record, and no standing answer may choose between them.
    public func keepGraphIdentitiesSeparate(
        _ first: GraphOwnerIdentity, _ second: GraphOwnerIdentity, at time: Date
    ) async throws -> String {
        try await exclusive {
            try await self.write { db in
                try GraphRules.keepSeparate(db, first, second, stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }

    /// Links this name to one of the card's people wherever `reach` says, for as long as the same people share it.
    /// Someone new with the name is a new question. Refused when two of them were kept separate.
    public func alwaysLinkGraphInboxItem(
        _ item: GraphInboxItem, to owner: GraphOwnerIdentity, in reach: GraphRuleScope, scope: GraphEvidenceScope,
        at time: Date
    ) async throws -> String {
        try await resolveCard(item, scope: scope) { db in
            guard item.candidates.contains(owner) else { throw StoreError.conflict }
            return try GraphRules.record(
                db, name: item.name, candidates: item.candidates, owner: owner, reach: reach,
                stamp: StoreTime.retrievalStamp(from: time))
        }
    }

    /// Leaves this name unlinked wherever `reach` says and stops asking, for as long as the same people share it.
    public func ignoreGraphInboxItem(
        _ item: GraphInboxItem, in reach: GraphRuleScope, scope: GraphEvidenceScope, at time: Date
    ) async throws -> String {
        try await resolveCard(item, scope: scope) { db in
            try GraphRules.record(
                db, name: item.name, candidates: item.candidates, owner: nil, reach: reach,
                stamp: StoreTime.retrievalStamp(from: time))
        }
    }

    /// Drops one suggested workplace change. The owner's assertion was never touched.
    public func ignoreWorkplaceProposal(_ proposal: GraphWorkplaceProposal, scope: GraphEvidenceScope, at time: Date)
        async throws -> String
    {
        try await exclusive {
            try await self.write { db in
                guard scope.ownerIdentities,
                    try GraphRelationshipJournal.proposals(db, scope: scope, limit: 1, key: proposal.id).first
                        == proposal
                else { throw StoreError.conflict }
                return try GraphRules.apply(
                    db, .card(proposal.id), entities: [], active: true, message: "graph.rule.ignore",
                    stamp: StoreTime.retrievalStamp(from: time))
            }
        }
    }

    /// The card is read again where the answer is written: the same words, people and revisions, or nothing happens.
    private func resolveCard(
        _ item: GraphInboxItem, scope: GraphEvidenceScope, _ body: @Sendable (Database) throws -> String
    ) async throws -> String {
        try await exclusive {
            try await self.write { db in
                guard scope.ownerIdentities, try GraphInboxJournal.items(db, scope: scope, key: item.id).first == item
                else { throw StoreError.conflict }
                return try body(db)
            }
        }
    }
}

/// The owner's standing answers: two records that stay apart, a shared name that always means one of them, and a name
/// or a card that is not asked about again. Every one is a single journaled edit. Rows hold identifiers and hashes;
/// the one spelling an always rule keeps is its own person's.
enum GraphRules {
    static let objectKind = "graphRule"
    private static let ignored = "ignore"

    enum Rule: Equatable {
        case separate(String, String)
        /// `entity` nil leaves the name unlinked. `group` is a hash of everyone who shared the name.
        case name(hash: String, group: String, reach: GraphRuleScope, entity: String?)
        case card(String)

        var objectID: String {
            switch self {
            case .separate(let lhs, let rhs): "separate|\(lhs)|\(rhs)"
            case .name(let hash, let group, let reach, let entity):
                "name|\(hash)|\(group)|\(reach.rawValue)|\(entity ?? GraphRules.ignored)"
            case .card(let key): "card|\(key)"
            }
        }

        init?(objectID: String) {
            let parts = objectID.split(separator: "|").map(String.init)
            switch parts.first {
            case "separate" where parts.count == 3: self = .separate(parts[1], parts[2])
            case "name" where parts.count == 5:
                guard let reach = GraphRuleScope(rawValue: parts[3]) else { return nil }
                self = .name(
                    hash: parts[1], group: parts[2], reach: reach,
                    entity: parts[4] == GraphRules.ignored ? nil : parts[4])
            case "card" where parts.count == 2: self = .card(parts[1])
            default: return nil
            }
        }
    }

    /// The journal's value. `entities` are the records the rule is about, so erasing one withdraws its history.
    private struct State: Codable, Equatable {
        let active: Bool
        let entities: [String]
    }

    // MARK: Reading

    /// The rules that text matching honors, loaded with the names.
    struct Loaded: Sendable {
        fileprivate var separate: Set<GraphResolver.DistinctPair> = []
        /// By name hash, group and reach. An empty value leaves the name unlinked.
        fileprivate var names: [String: String] = [:]

        /// What the owner always wants for this name among exactly these people, or nil to ask.
        func answer(_ name: String, among group: [GraphOwnerIdentity], source: String)
            -> GraphMentionRoster.Resolution?
        {
            guard !names.isEmpty, !GraphRules.holdsPair(separate, group.map(\.id)) else { return nil }
            let key = "\(GraphSuggestionJournal.hash(name))|\(GraphRules.group(group.map(\.id)))"
            // A narrower answer wins over the general one.
            for reach in [GraphRuleScope.notes, .meetings, .everywhere] where reach.covers(source) {
                guard let node = names["\(key)|\(reach.rawValue)"] else { continue }
                return node.isEmpty ? GraphMentionRoster.Resolution.none : .owner(node)
            }
            return nil
        }
    }

    static func load(_ db: Database) throws -> Loaded {
        var loaded = Loaded()
        loaded.separate = Set(
            try Row.fetchAll(db, sql: "SELECT lhs,rhs FROM distinct_pair").map {
                GraphResolver.DistinctPair("entity:\($0["lhs"] as String)", "entity:\($0["rhs"] as String)")
            })
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT a.lookup_key,a.scope,e.node_key FROM entity_alias a JOIN entity e ON e.id=a.entity_id
                WHERE a.scope GLOB 'always|*' AND a.confirmed=1
                """)
        {
            let scope = (row["scope"] as String).dropFirst("always|".count)
            loaded.names["\(GraphSuggestionJournal.hash(row["lookup_key"]))|\(scope)"] = row["node_key"]
        }
        for key in try String.fetchAll(db, sql: "SELECT rule_key FROM suppression WHERE scope='name'") {
            loaded.names[key] = ""
        }
        return loaded
    }

    static func isIgnored(_ db: Database, card key: String) throws -> Bool {
        try Int.fetchOne(
            db, sql: "SELECT 1 FROM suppression WHERE scope='card' AND rule_key=?", arguments: [key]) != nil
    }

    /// Whether merging these two would put two records that the owner kept separate into one, counting everyone who is
    /// merged into either already.
    static func keepsApart(_ db: Database, _ first: String, _ second: String) throws -> Bool {
        let pairs = try Row.fetchAll(db, sql: "SELECT lhs,rhs FROM distinct_pair")
        guard !pairs.isEmpty else { return false }
        func members(_ node: String) throws -> Set<String> {
            var found: Set<String> = []
            var waiting = [node]
            while let next = waiting.popLast() {
                guard found.insert(next).inserted else { continue }
                waiting += try GraphIdentityJournal.merged(db, into: next).map(\.id)
            }
            return found
        }
        let left = try members(first)
        let right = try members(second)
        return pairs.contains { pair in
            let lhs = "entity:\(pair["lhs"] as String)"
            let rhs = "entity:\(pair["rhs"] as String)"
            return (left.contains(lhs) && right.contains(rhs)) || (left.contains(rhs) && right.contains(lhs))
        }
    }

    private static func holdsPair(_ pairs: Set<GraphResolver.DistinctPair>, _ nodes: [String]) -> Bool {
        guard !pairs.isEmpty else { return false }
        return nodes.indices.contains { index in
            nodes[(index + 1)...].contains { pairs.contains(GraphResolver.DistinctPair(nodes[index], $0)) }
        }
    }

    private static func group(_ nodes: [String]) -> String {
        SHA256.hash(data: Data(nodes.sorted().joined(separator: " ").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Writing

    private static func entity(_ node: String) -> String { String(node.dropFirst("entity:".count)) }

    static func keepSeparate(
        _ db: Database, _ first: GraphOwnerIdentity, _ second: GraphOwnerIdentity, stamp: String
    ) throws -> String {
        guard first.id != second.id, first.kind == second.kind else { throw StoreError.invalidQuery }
        for owner in [first, second] {
            guard
                try GraphIdentityJournal.endpointMember(
                    db, key: owner.id, kind: owner.kind, expected: owner, stamp: stamp) != nil
            else { throw StoreError.conflict }
        }
        let pair = [entity(first.id), entity(second.id)].sorted()
        return try apply(
            db, .separate(pair[0], pair[1]), entities: pair, active: true, message: "graph.rule.separate",
            stamp: stamp)
    }

    /// `owner` nil ignores the name.
    static func record(
        _ db: Database, name: String, candidates: [GraphOwnerIdentity], owner: GraphOwnerIdentity?,
        reach: GraphRuleScope, stamp: String
    ) throws -> String {
        guard candidates.count > 1 else { throw StoreError.invalidQuery }
        let nodes = candidates.map(\.id)
        if owner != nil, holdsPair(try load(db).separate, nodes) { throw StoreError.conflict }
        let hash = GraphSuggestionJournal.hash(name)
        let group = group(nodes)
        // One answer per name, group and reach: a new one replaces the old one by an edit of its own.
        for standing in Set([owner.map { entity($0.id) }, nil] + candidates.map { entity($0.id) }) {
            let rule = Rule.name(hash: hash, group: group, reach: reach, entity: standing)
            if try isActive(db, rule) { throw StoreError.conflict }
        }
        return try apply(
            db, .name(hash: hash, group: group, reach: reach, entity: owner.map { entity($0.id) }),
            entities: nodes.map(entity).sorted(), active: true,
            message: owner == nil ? "graph.rule.ignore" : "graph.rule.always", stamp: stamp)
    }

    private static func isActive(_ db: Database, _ rule: Rule) throws -> Bool {
        let row: Int?
        switch rule {
        case .separate(let lhs, let rhs):
            row = try Int.fetchOne(
                db, sql: "SELECT 1 FROM distinct_pair WHERE lhs=? AND rhs=?", arguments: [lhs, rhs])
        case .name(let hash, let group, let reach, nil):
            row = try Int.fetchOne(
                db, sql: "SELECT 1 FROM suppression WHERE scope='name' AND rule_key=?",
                arguments: ["\(hash)|\(group)|\(reach.rawValue)"])
        case .name(let hash, let group, let reach, let entity?):
            let scope = "always|\(group)|\(reach.rawValue)"
            return try String.fetchAll(
                db, sql: "SELECT lookup_key FROM entity_alias WHERE entity_id=? AND scope=?",
                arguments: [entity, scope]
            ).contains { GraphSuggestionJournal.hash($0) == hash }
        case .card(let key):
            return try isIgnored(db, card: key)
        }
        return row != nil
    }

    /// Writes or removes the rule's one row and records the edit.
    static func apply(
        _ db: Database, _ rule: Rule, entities: [String], active: Bool, message: String, stamp: String
    ) throws -> String {
        guard try isActive(db, rule) != active else { throw StoreError.conflict }
        if active { try insert(db, rule, entities: entities) } else { try delete(db, rule) }
        func encode(_ active: Bool) throws -> String {
            String(decoding: try JSONEncoder().encode(State(active: active, entities: entities)), as: UTF8.self)
        }
        let set = try ChangeJournal.insertSet(
            db,
            refs: String(
                decoding: try JSONEncoder().encode([["kind": objectKind, "id": rule.objectID]]), as: UTF8.self),
            author: .owner, turnID: nil, messageKey: message, createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: rule.objectID, name: "rule", beforeValue: try encode(!active),
                    afterValue: try encode(active))
            ])
        // Text already read was linked, or asked about, under the old rule.
        if case .card = rule {} else { try GraphWorkPriority.readAgain(db) }
        return set
    }

    private static func insert(_ db: Database, _ rule: Rule, entities: [String]) throws {
        if case .card(let key) = rule {
            // It goes with the card, which goes with the words it came from.
            try db.execute(
                sql: """
                    INSERT INTO suppression(scope,rule_key,lineage_id)
                    SELECT 'card',dedup_key,lineage_id FROM graph_review WHERE dedup_key=?
                    """, arguments: [key])
            guard db.changesCount == 1 else { throw StoreError.conflict }
            return
        }
        // The rule rests on everyone it is about: erasing one of them erases it.
        let members = try entities.map { id in
            let node = "entity:\(id)"
            guard let owner = try GraphIdentityJournal.visibleOwner(db, nodeKey: node, asOf: nil),
                let member = try GraphIdentityJournal.endpointMember(db, key: node, kind: owner.kind)
            else { throw StoreError.conflict }
            return member
        }
        guard let first = members.first else { throw StoreError.invalidJournal }
        let lineage = LocalStore.newID()
        try db.execute(sql: "INSERT INTO graph_lineage VALUES (?,?,0)", arguments: [lineage, first])
        for member in members.dropFirst() {
            try db.execute(sql: "INSERT INTO graph_dependency VALUES (?,?)", arguments: [lineage, member])
        }
        switch rule {
        case .card: break
        case .separate(let lhs, let rhs):
            try db.execute(sql: "INSERT INTO distinct_pair VALUES (?,?,?)", arguments: [lhs, rhs, lineage])
        case .name(let hash, let group, let reach, nil):
            try db.execute(
                sql: "INSERT INTO suppression VALUES ('name',?,?)",
                arguments: ["\(hash)|\(group)|\(reach.rawValue)", lineage])
        case .name(let hash, let group, let reach, let entity?):
            // The person's own spelling of the name, read now: Redo after a rename finds none and is refused.
            let roster = try GraphMentionRoster.load(db) { !Task.isCancelled }
            guard
                let spelling = roster.names.first(where: {
                    $0.ownerID == "entity:\(entity)" && GraphSuggestionJournal.hash($0.spelling) == hash
                })?.spelling
            else { throw StoreError.conflict }
            try db.execute(
                sql: """
                    INSERT INTO entity_alias(id,entity_id,kind,spelling,lookup_key,scope,confirmed,lineage_id)
                    VALUES (?,?,'alias',?,?,?,1,?)
                    """,
                arguments: [
                    LocalStore.newID(), entity, spelling, GraphResolver.nameKey(spelling),
                    "always|\(group)|\(reach.rawValue)", lineage,
                ])
        }
    }

    private static func delete(_ db: Database, _ rule: Rule) throws {
        let lineages: [String]
        switch rule {
        case .separate(let lhs, let rhs):
            lineages = try String.fetchAll(
                db, sql: "DELETE FROM distinct_pair WHERE lhs=? AND rhs=? RETURNING lineage_id", arguments: [lhs, rhs])
        case .name(let hash, let group, let reach, nil):
            lineages = try String.fetchAll(
                db, sql: "DELETE FROM suppression WHERE scope='name' AND rule_key=? RETURNING lineage_id",
                arguments: ["\(hash)|\(group)|\(reach.rawValue)"])
        case .name(let hash, let group, let reach, let entity?):
            let rows = try Row.fetchAll(
                db, sql: "SELECT id,lookup_key FROM entity_alias WHERE entity_id=? AND scope=?",
                arguments: [entity, "always|\(group)|\(reach.rawValue)"])
            lineages = try rows.filter { GraphSuggestionJournal.hash($0["lookup_key"]) == hash }.flatMap {
                try String.fetchAll(
                    db, sql: "DELETE FROM entity_alias WHERE id=? RETURNING lineage_id",
                    arguments: [$0["id"] as String])
            }
        case .card(let key):
            lineages = try String.fetchAll(
                db, sql: "DELETE FROM suppression WHERE scope='card' AND rule_key=? RETURNING lineage_id",
                arguments: [key])
        }
        try GraphLifecycle.pruneLineages(db, ids: Set(lineages))
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        guard
            let field = try Row.fetchOne(
                db,
                sql: "SELECT object_id,after_value FROM change_field WHERE change_set_id=? AND object_kind=?",
                arguments: [set, objectKind]),
            let rule = Rule(objectID: field["object_id"]),
            let state = try (field["after_value"] as String?).map({
                try JSONDecoder().decode(State.self, from: Data($0.utf8))
            })
        else { throw StoreError.invalidJournal }
        var inverse: String?
        do {
            if !state.active { try requireSameGroup(db, rule) }
            try db.inSavepoint {
                inverse = try apply(
                    db, rule, entities: state.entities, active: !state.active, message: "graph.rule.undo",
                    stamp: stamp)
                return .commit
            }
        } catch StoreError.conflict {
            // Someone it was about is gone, renamed or no longer shares the name, so there is nothing to bring back.
            inverse = nil
        }
        try db.execute(sql: "UPDATE change_set SET undo_state='undone' WHERE id=?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["rule"] : [], recordedChangeSetID: inverse)
    }

    /// An answer about a shared name returns only while the same people share it, and none of them were kept separate
    /// since when it chooses one.
    private static func requireSameGroup(_ db: Database, _ rule: Rule) throws {
        guard case .name(let hash, let group, _, let entity) = rule else { return }
        let roster = try GraphMentionRoster.load(db) { !Task.isCancelled }
        let shared = roster.names.filter { GraphSuggestionJournal.hash($0.spelling) == hash }
            .map { roster.candidates(for: $0.spelling).map(\.id) }
        guard let nodes = shared.first(where: { self.group($0) == group }),
            entity == nil || !holdsPair(roster.rules.separate, nodes)
        else { throw StoreError.conflict }
    }

    /// The edits that name any of these records, standing or undone.
    static func edits(_ db: Database, about entities: String) throws -> [String] {
        try String.fetchAll(
            db,
            sql: """
                SELECT f.change_set_id FROM change_field f WHERE f.object_kind=? AND EXISTS (
                  SELECT 1 FROM json_each(f.after_value,'$.entities') e
                  WHERE e.value IN (SELECT value FROM json_each(?)))
                """, arguments: [objectKind, entities])
    }
}

extension GraphWorkPriority {
    /// Every note and meeting is read once more, in the background.
    static func readAgain(_ db: Database) throws {
        for table in ["graph_note_seed", "graph_meeting_seed"] {
            try db.execute(
                sql: "INSERT INTO \(table)(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id=''")
        }
    }
}
