import Foundation
import GRDB
import HaloCore

/// The dictionary, aliases, snippets, learn candidates and tombstones (add-personalization D2, D10 to D16).
/// Every edit is one journaled change set (`PersonalizationJournal`); usage counts, candidates and tombstones written
/// by dictation are not edits and are not journaled. A writer that would change nothing returns nil.
extension LocalStore {
    public static let maximumTermLength = 60
    public static let maximumExpansionLength = 4_000

    // MARK: Reads

    public func dictionaryEntries() async throws -> [DictionaryEntryRecord] {
        try await withDatabase { try Self.entryRows($0) }
    }

    /// The aliases of one entry, or of every entry when `entryID` is nil.
    public func aliases(entryID: String? = nil) async throws -> [DictionaryAliasRecord] {
        try await withDatabase { try Self.aliasRows($0, entryID: entryID) }
    }

    public func tombstones() async throws -> [VocabularyTombstoneRecord] {
        try await withDatabase { try Self.tombstoneRows($0) }
    }

    /// What a glossary rebuild reads: every entry, alias, tombstone and snippet, in one read so they agree.
    public struct PersonalizationTables: Sendable {
        public var entries: [DictionaryEntryRecord]
        public var aliases: [DictionaryAliasRecord]
        public var tombstones: [VocabularyTombstoneRecord]
        public var snippets: [SnippetRecord]
    }

    public func personalizationTables() async throws -> PersonalizationTables {
        try await withDatabase { db in
            PersonalizationTables(
                entries: try Self.entryRows(db), aliases: try Self.aliasRows(db, entryID: nil),
                tombstones: try Self.tombstoneRows(db), snippets: try Self.snippetRows(db))
        }
    }

    /// Every candidate, dismissed ones included, most recently seen first.
    public func learnCandidates() async throws -> [LearnCandidateRecord] {
        try await withDatabase { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM learn_candidate WHERE trashed_at IS NULL ORDER BY last_seen_at DESC, id"
            ).map {
                try LearnCandidateRecord(row: $0)
            }
        }
    }

    public func snippets() async throws -> [SnippetRecord] {
        try await withDatabase { try Self.snippetRows($0) }
    }

    private static func entryRows(_ db: Database) throws -> [DictionaryEntryRecord] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM dictionary_entry WHERE trashed_at IS NULL ORDER BY created_at, id"
        ).map {
            try DictionaryEntryRecord(row: $0)
        }
    }

    private static func aliasRows(_ db: Database, entryID: String?) throws -> [DictionaryAliasRecord] {
        let rows =
            if let entryID {
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM dictionary_alias
                        WHERE entry_id = ? AND trashed_at IS NULL ORDER BY rowid
                        """,
                    arguments: [entryID])
            } else {
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT dictionary_alias.* FROM dictionary_alias
                        JOIN dictionary_entry ON dictionary_entry.id = dictionary_alias.entry_id
                        WHERE dictionary_alias.trashed_at IS NULL AND dictionary_entry.trashed_at IS NULL
                        ORDER BY dictionary_alias.entry_id, dictionary_alias.rowid
                        """)
            }
        return try rows.map { try DictionaryAliasRecord(row: $0) }
    }

    private static func tombstoneRows(_ db: Database) throws -> [VocabularyTombstoneRecord] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM vocabulary_tombstone WHERE trashed_at IS NULL ORDER BY created_at, id"
        ).map {
            try VocabularyTombstoneRecord(row: $0)
        }
    }

    private static func snippetRows(_ db: Database) throws -> [SnippetRecord] {
        try Row.fetchAll(db, sql: "SELECT * FROM snippet WHERE trashed_at IS NULL ORDER BY created_at, id").map {
            try SnippetRecord(row: $0)
        }
    }

    // MARK: Journaled dictionary writes

    /// Adds an entry with manual aliases. A key already in the dictionary throws `duplicate`, after keeping that entry
    /// and its given spellings for good: the owner asked for them by hand (add-small-requests D2). The user's own word and
    /// sounds-like spellings lift the tombstones a replacement Undo left for those pairs (journaled, so Undo of the
    /// add restores them).
    public func addWord(
        term: String, aliases: [String] = [], starred: Bool = false, author: ChangeAuthor = .owner,
        turnID: String? = nil, at time: Date = Date()
    ) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db -> Result<String, StoreError> in
            if let existing = try Self.keepExisting(db, term: term, spellings: aliases) {
                return .failure(.duplicate(existingTerm: existing))
            }
            var journal = PersonalizationJournal()
            let entryID = try Self.insertEntry(
                db, &journal, term: term, source: .manual, starred: starred, stamp: stamp)
            for alias in aliases {
                _ = try Self.upsertAlias(
                    db, &journal, entryID: entryID, text: alias, source: .manual, via: nil, stamp: stamp)
            }
            try Self.liftTombstones(db, &journal, spans: [term] + aliases, term: term)
            return .success(
                try journal.commit(db, messageKey: "added-word", author: author, turnID: turnID, createdAt: stamp))
        }.get()
    }

    /// Renames an entry and, when `aliases` is given, makes its aliases exactly that list: an alias with a key already
    /// on the entry keeps its row (and how it was learned) with the new spelling; the others are removed or added as
    /// manual. Saving the word with its sounds-like spellings lifts their tombstones, as in `addWord`, and a term
    /// another entry holds throws `duplicate` as there.
    public func editWord(
        id: String, term: String, aliases: [String]? = nil, author: ChangeAuthor = .owner, turnID: String? = nil,
        at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db -> Result<String?, StoreError> in
            let key = try Self.termKey(term)
            if let existing = try Self.keepExisting(db, term: term, spellings: aliases ?? [], except: id) {
                return .failure(.duplicate(existingTerm: existing))
            }
            var journal = PersonalizationJournal()
            try journal.track(db, .dictionaryEntry, id: id) {
                try db.execute(
                    sql: "UPDATE dictionary_entry SET term = ?, folded = ? WHERE id = ?", arguments: [term, key, id])
            }
            if let aliases {
                let wanted = try aliases.map(Self.termKey)
                let current = try Row.fetchAll(
                    db,
                    sql: "SELECT id, folded FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NULL",
                    arguments: [id])
                for row in current where !wanted.contains(row["folded"]) {
                    try journal.delete(db, .dictionaryAlias, id: row["id"])
                }
                for alias in aliases {
                    let aliasID = try Self.upsertAlias(
                        db, &journal, entryID: id, text: alias, source: .manual, via: nil, stamp: stamp,
                        countSighting: false)
                    try journal.track(db, .dictionaryAlias, id: aliasID) {
                        try db.execute(
                            sql: "UPDATE dictionary_alias SET text = ? WHERE id = ?", arguments: [alias, aliasID])
                    }
                }
                try Self.liftTombstones(db, &journal, spans: [term] + aliases, term: term)
            }
            try Self.confirmWord(db, id: id, spellings: aliases != nil)
            return .success(try Self.commitIfChanged(db, journal, "edited-word", author, turnID, stamp))
        }.get()
    }

    public func setStarred(
        id: String, starred: Bool, author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            try journal.track(db, .dictionaryEntry, id: id) {
                try db.execute(
                    sql: "UPDATE dictionary_entry SET starred = ? WHERE id = ?", arguments: [starred ? 1 : 0, id])
            }
            try Self.confirmWord(db, id: id, spellings: false)
            return try Self.commitIfChanged(db, journal, "starred-word", author, turnID, stamp)
        }
    }

    /// Removes entries with their aliases, each row journaled so Undo restores them.
    public func removeWords(
        ids: [String], author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            for id in ids {
                try Self.removeEntry(db, &journal, id: id)
            }
            return try Self.commitIfChanged(db, journal, "removed-word", author, turnID, stamp)
        }
    }

    /// Applies learned pairs (auto-learn A, B; D11, D12): the right side becomes (or stays) an entry, with source
    /// `learned` when new, and the wrong side a learned alias with `learned_via`, or one more sighting of it. A pair
    /// whose sides share a key (a casing or accent fix) needs only the entry. Matching candidates are removed.
    /// `origin` is the dictation that taught them: deleting it forgets what only it taught (`LearnedSources`). Nil,
    /// with nothing learned, when it was already deleted or is in Trash.
    public func learn(
        pairs: [LearnedPair], via: LearnedVia, from origin: LearnedOrigin, author: ChangeAuthor = .owner,
        turnID: String? = nil,
        at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await learning(from: origin) { db, source in
            var journal = PersonalizationJournal()
            for pair in pairs {
                try Self.applyLearned(db, &journal, pair: pair, via: via, from: source, stamp: stamp)
            }
            return try Self.commitIfChanged(db, journal, "learned-words", author, turnID, stamp)
        }
    }

    /// Pairs read in the same field (auto-learn B, D12): one sighting each, and a pair now seen in two dictations
    /// still kept becomes a learned word and spelling, in the same transaction. Returns the change set and the pairs
    /// it learned, or nil when none was.
    public func learnInField(
        pairs: [LearnedPair], from origin: LearnedOrigin, at time: Date = Date()
    ) async throws -> (changeSetID: String, pairs: [LearnedPair])? {
        let stamp = StoreTime.string(from: time)
        return try await learning(from: origin) { db, source in
            var journal = PersonalizationJournal()
            var promoted: [LearnedPair] = []
            for pair in pairs where try Self.sight(db, pair, from: source, stamp: stamp) >= 2 {
                try Self.applyLearned(db, &journal, pair: pair, via: .field, from: source, stamp: stamp)
                promoted.append(pair)
            }
            return try Self.commitIfChanged(db, journal, "learned-words", .owner, nil, stamp).map { ($0, promoted) }
        }
    }

    /// Runs one learning write, or returns nil without it when the origin's dictation was deleted or is in Trash. The
    /// dictation's finished journal is published first, under the same gate, so what the write sees is what a later
    /// delete will find.
    private func learning<T: Sendable>(
        from origin: LearnedOrigin, _ body: @Sendable (Database, LearnedSources.Source) throws -> T?
    ) async throws -> T? {
        try await exclusive {
            let pending: Bool
            if case .dictation(let id) = origin {
                try await self.reconcileDictationJournals(ids: [id])
                pending = try await self.isJournaled(id)
            } else {
                pending = false
            }
            let expired = self.expiredDictations
            return try await self.write { db in
                guard let source = try LearnedSources.source(db, of: origin, pending: pending, expired: expired) else {
                    return nil
                }
                return try body(db, source)
            }
        }
    }

    /// Teach Halo (D13): the term as a manual entry (or the existing one) and, when given, a learned alias with
    /// `learned_via = 'teach'`. Nil when the entry and alias are already there. Like `addWord`, it lifts the tombstones
    /// for the taught word and alias.
    public func teach(
        term: String, alias: String?, author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            let key = try Self.termKey(term)
            let entryID =
                try String.fetchOne(
                    db, sql: "SELECT id FROM dictionary_entry WHERE folded = ? AND trashed_at IS NULL",
                    arguments: [key])
                ?? Self.insertEntry(db, &journal, term: term, source: .manual, starred: false, stamp: stamp)
            if let alias, try Self.termKey(alias) != key {
                let aliasID = try Self.upsertAlias(
                    db, &journal, entryID: entryID, text: alias, source: .learned, via: .teach, stamp: stamp,
                    countSighting: false)
                try LearnedSources.confirm(db, .dictionaryAlias, id: aliasID)
            }
            try LearnedSources.confirm(db, .dictionaryEntry, id: entryID)
            try Self.liftTombstones(db, &journal, spans: [term] + (alias.map { [$0] } ?? []), term: term)
            return try Self.commitIfChanged(db, journal, "taught-word", author, turnID, stamp)
        }
    }

    /// One word of "Teach Halo your words" with the mishearings to save (add-word-calibration D7, D8).
    public struct TaughtWord: Sendable, Equatable {
        public struct Spelling: Sendable, Equatable {
            public let text: String
            /// The person turned on a spelling made only of common words. It is stored as a manual alias, because
            /// snap ignores a learned one.
            public let isCommon: Bool

            public init(text: String, isCommon: Bool) {
                self.text = text
                self.isCommon = isCommon
            }
        }

        public let term: String
        public let spellings: [Spelling]

        public init(term: String, spellings: [Spelling]) {
            self.term = term
            self.spellings = spellings
        }
    }

    /// One save of "Teach Halo your words" as one change set: the words that are not in the dictionary yet, and the
    /// chosen spellings as aliases learned with Teach Halo. Unlike `teach`, it never lifts a tombstone: a pair the
    /// person undid is skipped. `known` holds the session's other words and spellings, which the dictionary already
    /// has: they are kept for good and never added. Nil when nothing changed.
    public func teachWords(
        _ words: [TaughtWord], known: [TaughtWord] = [], author: ChangeAuthor = .owner, turnID: String? = nil,
        at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            for word in known {
                _ = try Self.keepExisting(db, term: word.term, spellings: word.spellings.map(\.text))
            }
            var journal = PersonalizationJournal()
            for word in words {
                let key = try Self.termKey(word.term)
                let entryID =
                    try Self.entryID(db, key: key)
                    ?? Self.insertEntry(db, &journal, term: word.term, source: .manual, starred: false, stamp: stamp)
                try LearnedSources.confirm(db, .dictionaryEntry, id: entryID)
                for spelling in word.spellings {
                    let span = try Self.termKey(spelling.text)
                    guard span != key, try !Self.isTombstoned(db, TombstonePair(spanFold: span, termFold: key)) else {
                        continue
                    }
                    let id = try Self.upsertAlias(
                        db, &journal, entryID: entryID, text: spelling.text,
                        source: spelling.isCommon ? .manual : .learned, via: .teach, stamp: stamp, countSighting: false)
                    try LearnedSources.confirm(db, .dictionaryAlias, id: id)
                    let source = try String.fetchOne(
                        db, sql: "SELECT source FROM dictionary_alias WHERE id = ?", arguments: [id])
                    if spelling.isCommon, source == VocabularySource.learned.rawValue {
                        try journal.track(db, .dictionaryAlias, id: id) {
                            try db.execute(
                                sql: "UPDATE dictionary_alias SET source = 'manual' WHERE id = ?", arguments: [id])
                        }
                    }
                }
            }
            return try Self.commitIfChanged(db, journal, "taught-words", author, turnID, stamp)
        }
    }

    /// Undoes one `teachWords` change set and remembers its pairs as undone, so no session, dictation or correction
    /// learns them again (add-word-calibration D9).
    public func undoTeachWords(changeSetID: String, words: [TaughtWord], at time: Date = Date()) async throws
        -> UndoResult
    {
        let stamp = StoreTime.string(from: time)
        let includesAsk = includesAsk
        // One transaction: the save is taken back and its pairs are remembered, or neither happened.
        return try await withWrite { db in
            let before = try String.fetchOne(
                db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [changeSetID])
            let result = try ChangeJournal.undo(
                db, changeSetID: changeSetID, createdAt: stamp, indexedAt: nil, includesAsk: includesAsk,
                graphCreatedAt: StoreTime.retrievalStamp(from: time))
            // A set that was already undone changes nothing, so it adds no tombstone either.
            guard before == UndoState.available.rawValue, result.state == .undone else { return result }
            for word in words {
                for spelling in word.spellings {
                    try Self.insertTombstone(db, span: spelling.text, term: word.term, stamp: stamp)
                }
            }
            return result
        }
    }

    /// The folds of the spellings this word once had and no longer has, from the journal: removed in Settings or by
    /// Clear Learned Words (add-word-calibration D6). "Teach Halo your words" offers them switched off.
    public func removedSpellings(term: String) async throws -> Set<String> {
        let key = try Self.termKey(term)
        return try await withDatabase { db in
            guard let entryID = try Self.entryID(db, key: key) else { return [] }
            let rows = try String.fetchAll(
                db,
                sql: """
                    SELECT before_value FROM change_field
                    WHERE object_kind = ? AND field_name = 'row' AND before_value IS NOT NULL
                    """,
                arguments: [PersonalizationKind.dictionaryAlias.rawValue])
            var removed = Set<String>()
            for row in rows {
                let values = try PersonalizationJournal.decode(row)
                if case .text(entryID) = values["entry_id"], case .text(let folded) = values["folded"] {
                    removed.insert(folded)
                }
            }
            return removed.subtracting(
                try String.fetchAll(
                    db, sql: "SELECT folded FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NULL",
                    arguments: [entryID]))
        }
    }

    /// One import (D15): terms as `imported` entries, and two-column rows as an `imported` alias of the right side
    /// (its entry is added when missing). Rows whose key is taken are skipped. `known` holds the file's rows the
    /// dictionary already has: they are kept for good and never added (add-small-requests D2).
    public func importWords(
        _ rows: [ImportResult.Row], known: [ImportResult.Row] = [], author: ChangeAuthor = .owner,
        turnID: String? = nil, at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            for row in known {
                switch row {
                case .term(let term): _ = try Self.keepExisting(db, term: term, spellings: [])
                case .alias(let wrong, let right): _ = try Self.keepExisting(db, term: right, spellings: [wrong])
                case .snippet: throw StoreError.invalidJournal
                }
            }
            var journal = PersonalizationJournal()
            for row in rows {
                switch row {
                case .term(let term):
                    let key = try Self.termKey(term)
                    if let existing = try Self.entryID(db, key: key) {
                        try LearnedSources.confirm(db, .dictionaryEntry, id: existing)
                    } else {
                        _ = try Self.insertEntry(
                            db, &journal, term: term, source: .imported, starred: false, stamp: stamp)
                    }
                case .alias(let wrong, let right):
                    let key = try Self.termKey(right)
                    let entryID =
                        try Self.entryID(db, key: key)
                        ?? Self.insertEntry(db, &journal, term: right, source: .imported, starred: false, stamp: stamp)
                    try LearnedSources.confirm(db, .dictionaryEntry, id: entryID)
                    if try Self.termKey(wrong) != key {
                        let aliasID = try Self.upsertAlias(
                            db, &journal, entryID: entryID, text: wrong, source: .imported, via: nil, stamp: stamp,
                            countSighting: false)
                        try LearnedSources.confirm(db, .dictionaryAlias, id: aliasID)
                    }
                case .snippet:
                    throw StoreError.invalidJournal
                }
            }
            return try Self.commitIfChanged(db, journal, "imported-words", author, turnID, stamp)
        }
    }

    /// Moves learned entries (with their aliases), learned aliases on other entries, every candidate and every
    /// tombstone to Trash, in one undoable set (issue 169). Words the user added stay.
    public func clearLearned(author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date())
        async throws -> String?
    {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            let aliasIDs = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM dictionary_alias
                    WHERE (source = 'learned' OR learned_via IS NOT NULL) AND trashed_at IS NULL ORDER BY rowid
                    """)
            for id in aliasIDs {
                try journal.trash(db, .dictionaryAlias, id: id, at: stamp)
            }
            let entryIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM dictionary_entry WHERE source = 'learned' AND trashed_at IS NULL ORDER BY rowid")
            for id in entryIDs {
                try Self.trashEntry(db, &journal, id: id, at: stamp)
            }
            try Self.trashAll(db, &journal, .learnCandidate, at: stamp)
            try Self.trashAll(db, &journal, .vocabularyTombstone, at: stamp)
            return try Self.commitIfChanged(db, journal, "cleared-learned-words", author, turnID, stamp)
        }
    }

    /// Moves every entry, alias, candidate and tombstone to Trash, in one undoable set (issue 169).
    public func deleteAllWords(author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date())
        async throws -> String?
    {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            for id in try String.fetchAll(
                db, sql: "SELECT id FROM dictionary_entry WHERE trashed_at IS NULL ORDER BY rowid")
            {
                try Self.trashEntry(db, &journal, id: id, at: stamp)
            }
            try Self.trashAll(db, &journal, .learnCandidate, at: stamp)
            try Self.trashAll(db, &journal, .vocabularyTombstone, at: stamp)
            return try Self.commitIfChanged(db, journal, "deleted-all-words", author, turnID, stamp)
        }
    }

    /// The user's Add on a suggestion (D12): the candidate becomes a learned entry and alias from the same field.
    public func addCandidateAsWord(
        id: String, author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date()
    ) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT wrong_text, right_text FROM learn_candidate WHERE id = ?", arguments: [id])
            else { throw StoreError.invalidJournal }
            var journal = PersonalizationJournal()
            let pair = LearnedPair(wrong: row["wrong_text"], right: row["right_text"])
            // The owner's Add confirms the word and its spelling. The suggestion's dictations stay recorded under its id:
            // Undo brings it back, and deleting them first erases its copy in the journal.
            try Self.applyLearned(db, &journal, pair: pair, via: .field, from: .permanent, stamp: stamp)
            try journal.delete(db, .learnCandidate, id: id)
            return try journal.commit(
                db, messageKey: "learned-words", author: author, turnID: turnID, createdAt: stamp)
        }
    }

    // MARK: Journaled snippet writes

    public func addSnippet(
        trigger: String, expansion: String, author: ChangeAuthor = .owner, turnID: String? = nil,
        at time: Date = Date()
    ) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            try Self.insertSnippet(db, &journal, trigger: trigger, expansion: expansion, stamp: stamp)
            return try journal.commit(
                db, messageKey: "added-snippet", author: author, turnID: turnID, createdAt: stamp)
        }
    }

    public func editSnippet(
        id: String, trigger: String, expansion: String, author: ChangeAuthor = .owner, turnID: String? = nil,
        at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        let expansion = SnippetFold.cleanExpansion(expansion)
        return try await withWrite { db in
            let key = try Self.snippetKey(trigger, expansion: expansion)
            if let existing = try String.fetchOne(
                db,
                sql: "SELECT trigger_phrase FROM snippet WHERE folded = ? AND id != ? AND trashed_at IS NULL",
                arguments: [key, id])
            {
                throw StoreError.duplicate(existingTerm: existing)
            }
            let current = try Row.fetchOne(
                db, sql: "SELECT trigger_phrase, expansion FROM snippet WHERE id = ?", arguments: [id])
            guard let current else { return nil }
            let oldTrigger: String = current["trigger_phrase"]
            let oldExpansion: String = current["expansion"]
            if oldTrigger == trigger, oldExpansion == expansion { return nil }
            var journal = PersonalizationJournal()
            try journal.track(db, .snippet, id: id) {
                try db.execute(
                    sql:
                        "UPDATE snippet SET trigger_phrase = ?, folded = ?, expansion = ?, updated_at = ? WHERE id = ?",
                    arguments: [trigger, key, expansion, stamp, id])
            }
            return try Self.commitIfChanged(db, journal, "edited-snippet", author, turnID, stamp)
        }
    }

    /// One snippet is deleted through the journal. Several at once move to Trash (issue 169).
    public func removeSnippets(
        ids: [String], author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            if ids.count > 1 {
                for id in ids {
                    try journal.trash(db, .snippet, id: id, at: stamp)
                }
                return try Self.commitIfChanged(db, journal, "trashed-snippets", author, turnID, stamp)
            }
            for id in ids {
                try journal.delete(db, .snippet, id: id)
            }
            return try Self.commitIfChanged(db, journal, "removed-snippet", author, turnID, stamp)
        }
    }

    /// Puts one trashed word, spelling, suggestion or snippet back. A word comes back with its spellings.
    /// A live row that already has the same key throws `duplicate`.
    @discardableResult
    public func restorePersonalization(id: String, kind: TrashKind, at time: Date = Date()) async throws -> String {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            let key: String
            switch kind {
            case .word:
                key = "restored-word"
                try Self.restoreEntry(db, &journal, id: id)
                try Self.confirmWord(db, id: id, spellings: true)
            case .spelling:
                key = "restored-spelling"
                try Self.restoreAlias(db, &journal, id: id)
                try LearnedSources.confirm(db, .dictionaryAlias, id: id)
            case .suggestion:
                key = "restored-suggestion"
                try Self.restoreCandidate(db, &journal, id: id)
                try LearnedSources.confirm(db, .learnCandidate, id: id)
            case .snippet:
                key = "restored-snippet"
                try Self.restoreSnippet(db, &journal, id: id)
            case .note, .meeting, .heard, .chat, .dictation:
                throw StoreError.invalidJournal
            }
            guard let set = try Self.commitIfChanged(db, journal, key, .owner, nil, stamp) else {
                throw StoreError.invalidJournal
            }
            return set
        }
    }

    /// One snippet import. Rows whose trigger key is taken are skipped.
    public func importSnippets(
        _ rows: [ImportResult.Row], author: ChangeAuthor = .owner, turnID: String? = nil, at time: Date = Date()
    ) async throws -> String? {
        let stamp = StoreTime.string(from: time)
        return try await withWrite { db in
            var journal = PersonalizationJournal()
            for row in rows {
                guard case .snippet(let trigger, let expansion) = row else { throw StoreError.invalidJournal }
                let key = try Self.snippetKey(trigger, expansion: expansion)
                let taken = try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM snippet WHERE folded = ? AND trashed_at IS NULL)",
                    arguments: [key])
                if taken == true { continue }
                try Self.insertSnippet(db, &journal, trigger: trigger, expansion: expansion, stamp: stamp)
            }
            return try Self.commitIfChanged(db, journal, "imported-snippets", author, turnID, stamp)
        }
    }

    // MARK: Unjournaled writes

    /// One more hit for each entry that matched in a settled dictation (D3). Usage is not an edit.
    public func recordUse(entryIDs: [String], at time: Date = Date()) async throws {
        let stamp = StoreTime.string(from: time)
        try await withWrite { db in
            for id in entryIDs {
                try db.execute(
                    sql: """
                        UPDATE dictionary_entry SET hit_count = hit_count + 1, last_used_at = ?
                        WHERE id = ? AND trashed_at IS NULL
                        """,
                    arguments: [stamp, id])
            }
        }
    }

    public func recordSnippetUse(ids: [String]) async throws {
        try await withWrite { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE snippet SET use_count = use_count + 1 WHERE id = ? AND trashed_at IS NULL",
                    arguments: [id])
            }
        }
    }

    /// One sighting of a pair in the same field (D12), without promoting it. Returns the candidate's count after this
    /// sighting, or 0 for a dismissed pair or a dictation that was deleted, neither of which is counted.
    public func recordCandidate(
        wrong: String, right: String, from origin: LearnedOrigin, at time: Date = Date()
    ) async throws -> Int {
        let stamp = StoreTime.string(from: time)
        return try await learning(from: origin) { db, source in
            try Self.sight(db, LearnedPair(wrong: wrong, right: right), from: source, stamp: stamp)
        } ?? 0
    }

    private static func sight(
        _ db: Database, _ pair: LearnedPair, from source: LearnedSources.Source, stamp: String
    ) throws -> Int {
        let key = try termKey(pair.wrong)
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT id, dismissed FROM learn_candidate
                WHERE wrong_folded = ? AND right_text = ? AND trashed_at IS NULL
                """,
            arguments: [key, pair.right])
        {
            let dismissed: Int = row["dismissed"]
            if dismissed != 0 { return 0 }
            return try LearnedSources.sight(db, candidateID: row["id"], from: source, at: stamp)
        }
        let id = newID()
        try db.execute(
            sql: """
                INSERT INTO learn_candidate (id, wrong_folded, wrong_text, right_text, first_seen_at, last_seen_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [id, key, pair.wrong, pair.right, stamp, stamp])
        try LearnedSources.record(db, .learnCandidate, id: id, isNew: true, from: source)
        return 1
    }

    /// The owner doesn't want this pair, whatever happens to the dictations it was heard in, so it stops depending on
    /// them. Only what blocks the pair stays: the folded heard words, the word they would become, and this moment in
    /// place of the times it was heard.
    public func dismissCandidate(id: String, at time: Date = Date()) async throws {
        let stamp = StoreTime.string(from: time)
        try await withWrite { db in
            try db.execute(
                sql: """
                    UPDATE learn_candidate SET dismissed = 1, wrong_text = wrong_folded, count = 0,
                      first_seen_at = ?, last_seen_at = ?
                    WHERE id = ? AND trashed_at IS NULL
                    """,
                arguments: [stamp, stamp, id])
            guard db.changesCount > 0 else { return }
            try LearnedSources.confirm(db, .learnCandidate, id: id)
        }
    }

    /// Undoes one change set now, through the journal.
    @discardableResult
    public func undoChangeSet(_ id: String) async throws -> UndoResult {
        try await undoChangeSet(id: id, at: Date())
    }

    // MARK: Helpers (inside the caller's transaction)

    static func termKey(_ text: String) throws -> String {
        let key = TermFold.key(text)
        guard !key.isEmpty, (1...maximumTermLength).contains(text.count) else { throw StoreError.invalidText }
        return key
    }

    private static func snippetKey(_ trigger: String, expansion: String) throws -> String {
        let key = SnippetFold.key(trigger)
        guard !key.isEmpty, (1...maximumTermLength).contains(trigger.count),
            (1...maximumExpansionLength).contains(expansion.count)
        else { throw StoreError.invalidText }
        return key
    }

    private static func entryID(_ db: Database, key: String) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT id FROM dictionary_entry WHERE folded = ? AND trashed_at IS NULL", arguments: [key])
    }

    private static func insertEntry(
        _ db: Database, _ journal: inout PersonalizationJournal, term: String, source: VocabularySource,
        starred: Bool, stamp: String
    ) throws -> String {
        let key = try termKey(term)
        if let existing = try String.fetchOne(
            db, sql: "SELECT term FROM dictionary_entry WHERE folded = ? AND trashed_at IS NULL", arguments: [key])
        {
            throw StoreError.duplicate(existingTerm: existing)
        }
        let id = newID()
        try journal.track(db, .dictionaryEntry, id: id) {
            try db.execute(
                sql: """
                    INSERT INTO dictionary_entry (id, term, folded, source, starred, created_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [id, term, key, source.rawValue, starred ? 1 : 0, stamp])
        }
        return id
    }

    /// Inserts an alias, or, when the entry already has one with this key and `countSighting` is true, counts one
    /// more sighting. Returns the alias id.
    private static func upsertAlias(
        _ db: Database, _ journal: inout PersonalizationJournal, entryID: String, text: String,
        source: VocabularySource, via: LearnedVia?, stamp: String, countSighting: Bool = true
    ) throws -> String {
        let key = try termKey(text)
        if let existing = try String.fetchOne(
            db,
            sql: """
                SELECT id FROM dictionary_alias
                WHERE entry_id = ? AND folded = ? AND trashed_at IS NULL
                """,
            arguments: [entryID, key])
        {
            if countSighting {
                try journal.track(db, .dictionaryAlias, id: existing) {
                    try db.execute(
                        sql: "UPDATE dictionary_alias SET count = count + 1, last_seen_at = ? WHERE id = ?",
                        arguments: [stamp, existing])
                }
            }
            return existing
        }
        let id = newID()
        try journal.track(db, .dictionaryAlias, id: id) {
            try db.execute(
                sql: """
                    INSERT INTO dictionary_alias (id, entry_id, text, folded, source, learned_via, last_seen_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [id, entryID, text, key, source.rawValue, via?.rawValue, stamp])
        }
        return id
    }

    /// Applies one pair. A matching suggestion is removed, and the word and spelling take over its dictations; with a
    /// suggestion no dictation can take away, they stay too. A dismissed one says nothing about where they came from.
    private static func applyLearned(
        _ db: Database, _ journal: inout PersonalizationJournal, pair: LearnedPair, via: LearnedVia,
        from source: LearnedSources.Source, stamp: String
    ) throws {
        let rightKey = try termKey(pair.right)
        let wrongKey = try termKey(pair.wrong)
        let candidates = try Row.fetchAll(
            db,
            sql: """
                SELECT id, dismissed FROM learn_candidate
                WHERE wrong_folded = ? AND right_text = ? AND trashed_at IS NULL
                """,
            arguments: [wrongKey, pair.right]
        ).map { (id: $0["id"] as String, isDismissed: $0["dismissed"] as Int != 0) }
        var sources = [source]
        for (id, isDismissed) in candidates where !isDismissed {
            let dictations = try LearnedSources.dictations(db, .learnCandidate, id: id)
            if dictations.isEmpty { sources = [.permanent] } else { sources += dictations.map { .dictation($0) } }
        }
        if case .permanent = source { sources = [.permanent] }

        let knownEntry = try entryID(db, key: rightKey)
        let entryID =
            try knownEntry
            ?? insertEntry(db, &journal, term: pair.right, source: .learned, starred: false, stamp: stamp)
        var aliasID: String?
        var knownAlias: String?
        if wrongKey != rightKey {
            knownAlias = try String.fetchOne(
                db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ? AND folded = ? AND trashed_at IS NULL",
                arguments: [entryID, wrongKey])
            aliasID = try upsertAlias(
                db, &journal, entryID: entryID, text: pair.wrong, source: .learned, via: via, stamp: stamp)
        }
        for (kind, id, isNew) in [
            (PersonalizationKind.dictionaryEntry, entryID, knownEntry == nil),
            (.dictionaryAlias, aliasID ?? "", aliasID != nil && knownAlias == nil),
        ] where !id.isEmpty {
            for source in sources {
                try LearnedSources.record(db, kind, id: id, isNew: isNew, from: source)
            }
        }
        for (id, _) in candidates {
            try journal.delete(db, .learnCandidate, id: id)
        }
    }

    /// The owner edited or starred a word: it, and with `spellings` its spellings, no longer depend on a dictation.
    private static func confirmWord(_ db: Database, id: String, spellings: Bool) throws {
        try LearnedSources.confirm(db, .dictionaryEntry, id: id)
        guard spellings else { return }
        for alias in try String.fetchAll(db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ?", arguments: [id])
        {
            try LearnedSources.confirm(db, .dictionaryAlias, id: alias)
        }
    }

    /// The owner asked by hand for a word the dictionary may already have: that word, and those of the given
    /// spellings it has, no longer depend on a dictation. Returns the word as written there, or nil without one.
    private static func keepExisting(
        _ db: Database, term: String, spellings: [String], except id: String? = nil
    ) throws -> String? {
        guard let entry = try entryID(db, key: termKey(term)), entry != id else { return nil }
        try LearnedSources.confirm(db, .dictionaryEntry, id: entry)
        for spelling in spellings {
            if let alias = try String.fetchOne(
                db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ? AND folded = ? AND trashed_at IS NULL",
                arguments: [entry, TermFold.key(spelling)])
            {
                try LearnedSources.confirm(db, .dictionaryAlias, id: alias)
            }
        }
        return try String.fetchOne(db, sql: "SELECT term FROM dictionary_entry WHERE id = ?", arguments: [entry])
    }

    private static func trashEntry(
        _ db: Database, _ journal: inout PersonalizationJournal, id: String, at stamp: String
    ) throws {
        let aliasIDs = try String.fetchAll(
            db,
            sql: "SELECT id FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NULL ORDER BY rowid",
            arguments: [id])
        for aliasID in aliasIDs {
            try journal.trash(db, .dictionaryAlias, id: aliasID, at: stamp)
        }
        try journal.trash(db, .dictionaryEntry, id: id, at: stamp)
    }

    private static func trashAll(
        _ db: Database, _ journal: inout PersonalizationJournal, _ kind: PersonalizationKind, at stamp: String
    ) throws {
        for id in try String.fetchAll(
            db, sql: "SELECT id FROM \(kind.table) WHERE trashed_at IS NULL ORDER BY rowid")
        {
            try journal.trash(db, kind, id: id, at: stamp)
        }
    }

    private static func restoreEntry(_ db: Database, _ journal: inout PersonalizationJournal, id: String) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT term, folded, trashed_at FROM dictionary_entry WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidJournal }
        let trashed: String? = row["trashed_at"]
        guard trashed != nil else { throw StoreError.invalidJournal }
        let folded: String = row["folded"]
        if let existing = try String.fetchOne(
            db, sql: "SELECT term FROM dictionary_entry WHERE folded = ? AND id != ? AND trashed_at IS NULL",
            arguments: [folded, id])
        {
            throw StoreError.duplicate(existingTerm: existing)
        }
        let aliases = try Row.fetchAll(
            db, sql: "SELECT id, text, folded FROM dictionary_alias WHERE entry_id = ? AND trashed_at IS NOT NULL",
            arguments: [id])
        for alias in aliases {
            let aliasFolded: String = alias["folded"]
            if let existing = try String.fetchOne(
                db,
                sql: """
                    SELECT text FROM dictionary_alias
                    WHERE entry_id = ? AND folded = ? AND trashed_at IS NULL
                    """,
                arguments: [id, aliasFolded])
            {
                throw StoreError.duplicate(existingTerm: existing)
            }
        }
        try journal.untrash(db, .dictionaryEntry, id: id)
        for alias in aliases {
            try journal.untrash(db, .dictionaryAlias, id: alias["id"])
        }
    }

    private static func restoreAlias(_ db: Database, _ journal: inout PersonalizationJournal, id: String) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT entry_id, text, folded, trashed_at FROM dictionary_alias WHERE id = ?",
                arguments: [id])
        else { throw StoreError.invalidJournal }
        let trashed: String? = row["trashed_at"]
        guard trashed != nil else { throw StoreError.invalidJournal }
        let entryID: String = row["entry_id"]
        let folded: String = row["folded"]
        let entryLive =
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM dictionary_entry WHERE id = ? AND trashed_at IS NULL)",
                arguments: [entryID]) ?? false
        guard entryLive else { throw StoreError.invalidJournal }
        if let existing = try String.fetchOne(
            db,
            sql: """
                SELECT text FROM dictionary_alias
                WHERE entry_id = ? AND folded = ? AND id != ? AND trashed_at IS NULL
                """,
            arguments: [entryID, folded, id])
        {
            throw StoreError.duplicate(existingTerm: existing)
        }
        try journal.untrash(db, .dictionaryAlias, id: id)
    }

    private static func restoreCandidate(_ db: Database, _ journal: inout PersonalizationJournal, id: String) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT wrong_folded, right_text, trashed_at FROM learn_candidate WHERE id = ?",
                arguments: [id])
        else { throw StoreError.invalidJournal }
        let trashed: String? = row["trashed_at"]
        guard trashed != nil else { throw StoreError.invalidJournal }
        let wrong: String = row["wrong_folded"]
        let right: String = row["right_text"]
        let taken =
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (
                      SELECT 1 FROM learn_candidate
                      WHERE wrong_folded = ? AND right_text = ? AND id != ? AND trashed_at IS NULL
                    )
                    """,
                arguments: [wrong, right, id]) ?? false
        if taken { throw StoreError.duplicate(existingTerm: right) }
        try journal.untrash(db, .learnCandidate, id: id)
    }

    private static func restoreSnippet(_ db: Database, _ journal: inout PersonalizationJournal, id: String) throws {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT trigger_phrase, folded, trashed_at FROM snippet WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidJournal }
        let trashed: String? = row["trashed_at"]
        guard trashed != nil else { throw StoreError.invalidJournal }
        let folded: String = row["folded"]
        if let existing = try String.fetchOne(
            db, sql: "SELECT trigger_phrase FROM snippet WHERE folded = ? AND id != ? AND trashed_at IS NULL",
            arguments: [folded, id])
        {
            throw StoreError.duplicate(existingTerm: existing)
        }
        try journal.untrash(db, .snippet, id: id)
    }

    private static func removeEntry(_ db: Database, _ journal: inout PersonalizationJournal, id: String) throws {
        let aliasIDs = try String.fetchAll(
            db, sql: "SELECT id FROM dictionary_alias WHERE entry_id = ? ORDER BY rowid", arguments: [id])
        for aliasID in aliasIDs {
            try journal.delete(db, .dictionaryAlias, id: aliasID)
        }
        try journal.delete(db, .dictionaryEntry, id: id)
    }

    private static func removeAll(
        _ db: Database, _ journal: inout PersonalizationJournal, _ kind: PersonalizationKind
    ) throws {
        for id in try String.fetchAll(db, sql: "SELECT id FROM \(kind.table) ORDER BY rowid") {
            try journal.delete(db, kind, id: id)
        }
    }

    private static func insertSnippet(
        _ db: Database, _ journal: inout PersonalizationJournal, trigger: String, expansion: String, stamp: String
    ) throws {
        // Control characters never reach the library, from the editor or an import (D14).
        let expansion = SnippetFold.cleanExpansion(expansion)
        let key = try snippetKey(trigger, expansion: expansion)
        if let existing = try String.fetchOne(
            db, sql: "SELECT trigger_phrase FROM snippet WHERE folded = ? AND trashed_at IS NULL",
            arguments: [key])
        {
            throw StoreError.duplicate(existingTerm: existing)
        }
        let id = newID()
        try journal.track(db, .snippet, id: id) {
            try db.execute(
                sql: """
                    INSERT INTO snippet (id, trigger_phrase, folded, expansion, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [id, trigger, key, expansion, stamp, stamp])
        }
    }

    /// Deletes, through the journal, the tombstones for each (span, term) pair the user has just stated in the
    /// dictionary, so a replacement they undid in Dictations applies again (add-personalization D10).
    private static func liftTombstones(
        _ db: Database, _ journal: inout PersonalizationJournal, spans: [String], term: String
    ) throws {
        let termKey = TermFold.key(term)
        for span in spans {
            let ids = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM vocabulary_tombstone
                    WHERE span_folded = ? AND term_folded = ? AND trashed_at IS NULL
                    """,
                arguments: [TermFold.key(span), termKey])
            for id in ids {
                try journal.delete(db, .vocabularyTombstone, id: id)
            }
        }
    }

    static func insertTombstone(_ db: Database, span: String, term: String, stamp: String) throws {
        let spanKey = TermFold.key(span)
        let termKey = TermFold.key(term)
        guard !spanKey.isEmpty, !termKey.isEmpty else { return }
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO vocabulary_tombstone (id, span_folded, term_folded, created_at)
                VALUES (?, ?, ?, ?)
                """,
            arguments: [newID(), spanKey, termKey, stamp])
    }

    private static func commitIfChanged(
        _ db: Database, _ journal: PersonalizationJournal, _ key: String, _ author: ChangeAuthor, _ turnID: String?,
        _ stamp: String
    ) throws -> String? {
        if journal.changes.isEmpty { return nil }
        return try journal.commit(db, messageKey: key, author: author, turnID: turnID, createdAt: stamp)
    }
}
