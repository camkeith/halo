import Foundation
import GRDB
import HaloCore

/// One dictionary entry. `key` is `TermFold.key(term)` and unique (add-personalization D2).
public struct DictionaryEntryRecord: Equatable, Sendable {
    public let id: String
    public let term: String
    public let key: String
    public let source: VocabularySource
    public let starred: Bool
    public let createdAt: Date
    public let lastUsedAt: Date?
    public let hitCount: Int

    public init(
        id: String, term: String, key: String, source: VocabularySource, starred: Bool, createdAt: Date,
        lastUsedAt: Date?, hitCount: Int
    ) {
        self.id = id
        self.term = term
        self.key = key
        self.source = source
        self.starred = starred
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.hitCount = hitCount
    }

    init(row: Row) throws {
        guard let source = VocabularySource(rawValue: row["source"]),
            let created = StoreTime.date(from: row["created_at"])
        else { throw StoreError.invalidJournal }
        let used: String? = row["last_used_at"]
        let starred: Int = row["starred"]
        self.init(
            id: row["id"], term: row["term"], key: row["folded"], source: source, starred: starred != 0,
            createdAt: created, lastUsedAt: used.flatMap(StoreTime.date(from:)), hitCount: row["hit_count"])
    }
}

/// A "sounds like" or learned wrong spelling of an entry. `key` is `TermFold.key(text)`.
public struct DictionaryAliasRecord: Equatable, Sendable {
    public let id: String
    public let entryID: String
    public let text: String
    public let key: String
    public let source: VocabularySource
    public let learnedVia: LearnedVia?
    public let count: Int
    public let lastSeenAt: Date

    public init(
        id: String, entryID: String, text: String, key: String, source: VocabularySource, learnedVia: LearnedVia?,
        count: Int, lastSeenAt: Date
    ) {
        self.id = id
        self.entryID = entryID
        self.text = text
        self.key = key
        self.source = source
        self.learnedVia = learnedVia
        self.count = count
        self.lastSeenAt = lastSeenAt
    }

    init(row: Row) throws {
        let via: String? = row["learned_via"]
        guard let source = VocabularySource(rawValue: row["source"]),
            let seen = StoreTime.date(from: row["last_seen_at"])
        else { throw StoreError.invalidJournal }
        self.init(
            id: row["id"], entryID: row["entry_id"], text: row["text"], key: row["folded"], source: source,
            learnedVia: via.flatMap(LearnedVia.init(rawValue:)), count: row["count"], lastSeenAt: seen)
    }
}

/// A (span, term) pair the user undid, both `TermFold.key` values.
public struct VocabularyTombstoneRecord: Equatable, Sendable {
    public let id: String
    public let pair: TombstonePair
    public let createdAt: Date

    init(row: Row) throws {
        guard let created = StoreTime.date(from: row["created_at"]) else { throw StoreError.invalidJournal }
        id = row["id"]
        pair = TombstonePair(spanFold: row["span_folded"], termFold: row["term_folded"])
        createdAt = created
    }
}

/// A pair seen once in the same field (auto-learn B), waiting for a second sighting or the user's Add.
public struct LearnCandidateRecord: Equatable, Sendable {
    public let id: String
    public let wrongText: String
    public let rightText: String
    public let count: Int
    public let firstSeenAt: Date
    public let lastSeenAt: Date
    public let dismissed: Bool

    init(row: Row) throws {
        guard let first = StoreTime.date(from: row["first_seen_at"]),
            let last = StoreTime.date(from: row["last_seen_at"])
        else { throw StoreError.invalidJournal }
        let dismissed: Int = row["dismissed"]
        id = row["id"]
        wrongText = row["wrong_text"]
        rightText = row["right_text"]
        count = row["count"]
        firstSeenAt = first
        lastSeenAt = last
        self.dismissed = dismissed != 0
    }
}

/// One snippet. `key` is `SnippetFold.key(trigger)` and unique.
public struct SnippetRecord: Equatable, Sendable {
    public let id: String
    public let trigger: String
    public let key: String
    public let expansion: String
    public let createdAt: Date
    public let updatedAt: Date
    public let useCount: Int

    init(row: Row) throws {
        guard let created = StoreTime.date(from: row["created_at"]),
            let updated = StoreTime.date(from: row["updated_at"])
        else { throw StoreError.invalidJournal }
        id = row["id"]
        trigger = row["trigger_phrase"]
        key = row["folded"]
        expansion = row["expansion"]
        createdAt = created
        updatedAt = updated
        useCount = row["use_count"]
    }
}
