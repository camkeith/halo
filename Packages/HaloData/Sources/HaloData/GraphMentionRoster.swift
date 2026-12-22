import CryptoKit
import Foundation
import GRDB
import HaloCore

/// A spelling that links text to one of the owner's people or companies: a full name, a company name, or an alias
/// the owner confirmed. A person's one-word name links only through an alias.
public struct GraphMentionName: Equatable, Sendable {
    public let ownerID: String
    public let spelling: String
    /// One-word spellings and company names match only with the owner's capitals, so "will" is not Will.
    public let matchesCase: Bool
}

/// Every spelling visible at one instant, and who it can mean.
struct GraphMentionRoster: Sendable {
    enum Resolution: Equatable {
        case none
        case owner(String)
        /// Several people or companies share the name and this source has no answer yet.
        case tie([GraphOwnerIdentity])
    }

    private(set) var names: [GraphMentionName]
    private(set) var owners: [String: GraphOwnerIdentity]
    /// The owner's standing answers about shared names.
    let rules: GraphRules.Loaded
    private var groups: [String: [GraphMentionName]]

    init(names: [GraphMentionName], owners: [GraphOwnerIdentity], rules: GraphRules.Loaded = .init()) {
        self.names = names
        self.rules = rules
        self.owners = Dictionary(uniqueKeysWithValues: owners.map { ($0.id, $0) })
        groups = Dictionary(grouping: names) { GraphResolver.nameKey($0.spelling) }
    }

    var people: [GraphOwnerIdentity] {
        let ids = Set(names.map(\.ownerID))
        return owners.values.filter { ids.contains($0.id) }.sorted { $0.id < $1.id }
    }

    /// Without the spellings that several owners share.
    func withoutTies() -> Self {
        let unique = groups.values.filter { Set($0.map(\.ownerID)).count == 1 }.flatMap { $0 }
        let spellings = Set(unique.map { GraphResolver.nameKey($0.spelling) })
        return Self(
            names: names.filter { spellings.contains(GraphResolver.nameKey($0.spelling)) },
            owners: Array(owners.values), rules: rules)
    }

    func candidates(for text: String) -> [GraphOwnerIdentity] {
        guard let group = groups[GraphResolver.nameKey(text)] else { return [] }
        let exact = Self.exact(text)
        let ids = Set(group.filter { !$0.matchesCase || Self.exact($0.spelling) == exact }.map(\.ownerID))
        return ids.compactMap { owners[$0] }.sorted { $0.id < $1.id }
    }

    /// `answers` are the owner's answers in the text's own note or meeting, `source` its node key. Only the ones about
    /// this name count. Without a source, no standing answer applies and a shared name stays open.
    func resolve(_ text: String, answers: GraphNameAnswers, source: String = "") -> Resolution {
        let candidates = candidates(for: text)
        let decisions = answers.about(text)
        let chosen = candidates.filter { decisions[$0.id] == .chosen }
        if chosen.count == 1 { return .owner(chosen[0].id) }
        // An answer stands when the person it named is gone: the words do not move to someone the owner ruled out.
        if chosen.isEmpty, candidates.allSatisfy({ decisions[$0.id] != nil }) { return .none }
        if candidates.count == 1 { return .owner(candidates[0].id) }
        return rules.answer(text, among: candidates, source: source) ?? .tie(candidates)
    }

    /// The matched text of each range. Every match must be one of its owner's spellings.
    func texts(
        of matches: [GraphNoteMentionMatch], in text: String, check: () throws -> Void
    ) throws -> [String] {
        let count = text.utf16.count
        return try matches.map { match in
            try check()
            guard match.range.lowerBound >= 0, match.range.upperBound <= count, !match.range.isEmpty,
                let indices = Range(NSRange(match.range), in: text),
                candidates(for: String(text[indices])).contains(where: { $0.id == match.personID })
            else { throw StoreError.invalidText }
            return String(text[indices])
        }
    }

    static func quoteHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func exact(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func load(_ db: Database, asOf instant: Date? = nil, mayProceed: () -> Bool) throws -> Self {
        var owners: [GraphOwnerIdentity] = []
        for kind in [GraphOwnerIdentity.Kind.person, .company] {
            owners += try GraphIdentityJournal.visibleOwners(db, kind: kind, asOf: instant, mayProceed: mayProceed)
        }
        let visible = Dictionary(uniqueKeysWithValues: owners.map { ($0.id, $0) })
        var names: [GraphMentionName] = []
        var seen = Set<[String]>()
        func add(_ spelling: String, to owner: GraphOwnerIdentity, confirmed: Bool) {
            let key = GraphResolver.nameKey(spelling)
            let oneWord = !key.contains(" ")
            // A lone first name is too common to link on its own (add-knowledge-graph, name matching).
            guard !key.isEmpty, confirmed || owner.kind == .company || !oneWord else { return }
            guard seen.insert([owner.id, key]).inserted else { return }
            names.append(
                GraphMentionName(
                    ownerID: owner.id, spelling: spelling, matchesCase: oneWord || owner.kind == .company))
        }
        for owner in owners {
            guard mayProceed() else { throw CancellationError() }
            add(owner.displayName, to: owner, confirmed: false)
        }
        for alias in try GraphAliasJournal.active(db, asOf: instant) {
            guard mayProceed() else { throw CancellationError() }
            if let owner = visible[alias.ownerID] { add(alias.spelling, to: owner, confirmed: true) }
        }
        return Self(names: names, owners: owners, rules: try GraphRules.load(db))
    }
}

enum GraphNameDecision: Int, Sendable {
    case notThis = 0
    case chosen = 1
    case unlinked = 2

}

/// The owner's answers in one note or meeting, by the hash of the name they were about.
struct GraphNameAnswers: Sendable {
    private var decisions: [String: [String: GraphNameDecision]] = [:]

    /// Decisions about this name by node key.
    func about(_ name: String) -> [String: GraphNameDecision] {
        decisions.isEmpty ? [:] : decisions[GraphSuggestionJournal.hash(name)] ?? [:]
    }

    /// Answers for one source, such as "note:ID".
    static func load(_ db: Database, source: String) throws -> Self {
        try all(db, source: source)[source] ?? Self()
    }

    static func all(_ db: Database, source: String? = nil) throws -> [String: Self] {
        guard try db.tableExists("graph_name_choice") else { return [:] }
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT c.source_key,c.name_hash,e.node_key,c.decision FROM graph_name_choice c JOIN entity e ON e.id=c.entity_id
                WHERE ?1 IS NULL OR c.source_key=?1
                """, arguments: [source])
        var result: [String: Self] = [:]
        while let row = try rows.next() {
            result[row["source_key"], default: Self()].decisions[row["name_hash"], default: [:]][row["node_key"]] =
                GraphNameDecision(rawValue: row["decision"])
        }
        return result
    }
}

enum GraphMentionValidation {
    /// Reuse the roster and the owner's answers for every proof in one read at the same committed time.
    final class ReadNames {
        private var roster: GraphMentionRoster?
        private var answers: [String: GraphNameAnswers] = [:]

        func matches(
            _ db: Database, name: String, source: String, destination: String, time: GraphTimeFilter
        ) throws -> Bool {
            let current: GraphMentionRoster
            if let roster {
                current = roster
            } else {
                let instant: Date? = if case .asOf(let date) = time { date } else { nil }
                current = try GraphMentionRoster.load(db, asOf: instant) { !Task.isCancelled }
                answers = try GraphNameAnswers.all(db)
                roster = current
            }
            return current.resolve(name, answers: answers[source] ?? GraphNameAnswers(), source: source)
                == .owner(destination)
        }
    }
}
