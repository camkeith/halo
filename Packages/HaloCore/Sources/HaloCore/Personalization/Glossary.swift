import Foundation

/// How a dictionary entry or alias reached the library (`dictionary_entry.source`, `dictionary_alias.source`).
public enum VocabularySource: String, Sendable, Codable, CaseIterable {
    case manual, learned, imported
}

/// How a learned alias was learned (`dictionary_alias.learned_via`, add-personalization D11 to D13).
public enum LearnedVia: String, Sendable, Codable, CaseIterable {
    case correction, field, teach
}

/// Where a glossary entry comes from: the user's dictionary, or a name read on screen for this dictation only.
public enum GlossarySource: String, Sendable, Codable, CaseIterable {
    case dictionary, screen
}

/// A "sounds like" spelling of an entry, with its match fold.
public struct GlossaryAlias: Sendable, Equatable {
    public let text: String
    /// `TermFold.match(text)`; empty for a non-Latin alias, which is never matched.
    public let fold: String
    public let source: VocabularySource
    public let learnedVia: LearnedVia?

    public init(text: String, source: VocabularySource, learnedVia: LearnedVia? = nil) {
        self.text = text
        self.fold = TermFold.match(text)
        self.source = source
        self.learnedVia = learnedVia
    }
}

/// One term of the glossary with its folds (add-personalization D3, D4).
public struct GlossaryEntry: Sendable, Equatable {
    /// The spelling Halo inserts.
    public let canonical: String
    /// `TermFold.key(canonical)`, the uniqueness key.
    public let key: String
    /// `TermFold.match(canonical)`; empty for a term with a non-Latin letter, which is never snapped or boosted.
    public let matchFold: String
    /// `TermFold.ascii(canonical)`, what the boost vocabulary sends.
    public let asciiFold: String
    /// The Metaphone key of `matchFold`.
    public let phoneticKey: String
    public let source: GlossarySource
    public let starred: Bool
    public let lastUsed: Date?
    public let aliases: [GlossaryAlias]

    public init(
        canonical: String, source: GlossarySource = .dictionary, starred: Bool = false, lastUsed: Date? = nil,
        aliases: [GlossaryAlias] = []
    ) {
        self.canonical = canonical
        self.key = TermFold.key(canonical)
        self.matchFold = TermFold.match(canonical)
        self.asciiFold = TermFold.ascii(canonical)
        self.phoneticKey = StringSimilarity.metaphone(matchFold)
        self.source = source
        self.starred = starred
        self.lastUsed = lastUsed
        self.aliases = aliases
    }
}

/// A (span, term) pair the user undid; snap and auto-learn never make it again (add-personalization D10). Both sides
/// are `TermFold.key` values.
public struct TombstonePair: Sendable, Hashable {
    public let spanFold: String
    public let termFold: String

    public init(spanFold: String, termFold: String) {
        self.spanFold = spanFold
        self.termFold = termFold
    }
}

/// An immutable snapshot of the user's dictionary (plus, for one session, the names read on screen), with the
/// lookups the snap pass needs (add-personalization D3, D5). Exact and alias lookups are by fold; fuzzy candidates
/// come from buckets by fold length and by the first letter of the fold and of its Metaphone key.
public struct Glossary: Sendable {
    public let entries: [GlossaryEntry]
    public let tombstones: Set<TombstonePair>

    private let exactIndex: [String: [Int]]
    private let aliasIndex: [String: [AliasReference]]
    private let byFoldLetter: [Bucket: [Int]]
    private let byPhoneticLetter: [Bucket: [Int]]

    /// The fold-length window a fuzzy pair must fall in: span length over term length, 0.6 to 1.6.
    public static let lengthRatio: ClosedRange<Double> = 0.6...1.6

    public static let empty = Glossary(entries: [])

    public init(entries: [GlossaryEntry], tombstones: Set<TombstonePair> = []) {
        self.entries = entries
        self.tombstones = tombstones
        var exact: [String: [Int]] = [:]
        var alias: [String: [AliasReference]] = [:]
        var foldLetter: [Bucket: [Int]] = [:]
        var phoneticLetter: [Bucket: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            for (aliasIndex, item) in entry.aliases.enumerated() where !item.fold.isEmpty {
                alias[item.fold, default: []].append(AliasReference(entry: index, alias: aliasIndex))
            }
            guard let first = entry.matchFold.first else { continue }
            exact[entry.matchFold, default: []].append(index)
            foldLetter[Bucket(length: entry.matchFold.count, letter: first), default: []].append(index)
            if let phonetic = entry.phoneticKey.first {
                phoneticLetter[Bucket(length: entry.matchFold.count, letter: phonetic), default: []].append(index)
            }
        }
        exactIndex = exact
        aliasIndex = alias
        byFoldLetter = foldLetter
        byPhoneticLetter = phoneticLetter
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// The `TermFold.key` of every word of every term, which the casing pass never lowercases (D7).
    public var casingWords: Set<String> {
        Set(entries.flatMap { $0.canonical.split(whereSeparator: \.isWhitespace).map { TermFold.key(String($0)) } })
    }

    /// Entries whose match fold equals `fold`.
    public func entries(forFold fold: String) -> [GlossaryEntry] {
        (exactIndex[fold] ?? []).map { entries[$0] }
    }

    /// Entries with an alias whose fold equals `fold`, with that alias.
    public func aliasMatches(forFold fold: String) -> [(entry: GlossaryEntry, alias: GlossaryAlias)] {
        (aliasIndex[fold] ?? []).map { (entries[$0.entry], entries[$0.entry].aliases[$0.alias]) }
    }

    /// The entries worth scoring as fuzzy matches of a span with this match fold: their fold length is in the
    /// `lengthRatio` window and their fold or Metaphone key starts with the same letter as the span's. Entries with
    /// an empty match fold are never candidates.
    public func candidates(forFold fold: String) -> [GlossaryEntry] {
        guard let first = fold.first else { return [] }
        let phonetic = StringSimilarity.metaphone(fold).first
        let length = Double(fold.count)
        let shortest = Int((length / Glossary.lengthRatio.upperBound).rounded(.up))
        let longest = Int((length / Glossary.lengthRatio.lowerBound).rounded(.down))
        guard shortest <= longest else { return [] }
        var found = Set<Int>()
        for termLength in max(1, shortest)...max(1, longest) {
            found.formUnion(byFoldLetter[Bucket(length: termLength, letter: first)] ?? [])
            if let phonetic {
                found.formUnion(byPhoneticLetter[Bucket(length: termLength, letter: phonetic)] ?? [])
            }
        }
        return found.sorted().map { entries[$0] }
    }

    /// Whether the user undid replacing a span with this key by the term with this key.
    public func isTombstoned(spanFold: String, termFold: String) -> Bool {
        tombstones.contains(TombstonePair(spanFold: spanFold, termFold: termFold))
    }

    /// This glossary plus names read on screen for one session, with source `screen`. A name equal by key to an
    /// existing entry (or to an earlier name) is not added again.
    public func adding(screenNames: [String]) -> Glossary {
        var keys = Set(entries.map(\.key))
        var added = entries
        for name in screenNames {
            let entry = GlossaryEntry(canonical: name, source: .screen)
            guard !entry.key.isEmpty, keys.insert(entry.key).inserted else { continue }
            added.append(entry)
        }
        return Glossary(entries: added, tombstones: tombstones)
    }

    private struct AliasReference: Sendable {
        let entry: Int
        let alias: Int
    }

    private struct Bucket: Sendable, Hashable {
        let length: Int
        let letter: Character
    }
}
