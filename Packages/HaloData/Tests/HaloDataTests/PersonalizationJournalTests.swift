import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct PersonalizationJournalTests {
    private let stamp = "2026-12-06T09:00:00Z"

    @Test func addThenUndoLeavesNoRow() async throws {
        try await withJournalStore { store in
            let set = try await store.withWrite { db in
                var journal = PersonalizationJournal()
                try journal.track(db, .dictionaryEntry, id: "e1") {
                    try insertEntry(db, id: "e1", term: "Siobhan", folded: "siobhan")
                }
                return try journal.commit(
                    db, messageKey: "added-word", author: .owner, turnID: nil, createdAt: stamp)
            }
            #expect(try await rowCount(store, "dictionary_entry") == 1)
            let result = try await store.undoChangeSet(id: set, at: Date())
            #expect(result.state == .undone)
            #expect(result.recordedChangeSetID == nil)
            #expect(try await rowCount(store, "dictionary_entry") == 0)
            #expect(try await store.changeMessage(id: set) == "Added a word")
        }
    }

    @Test func removeWithTwoAliasesThenUndoRestoresEveryRowByteForByte() async throws {
        try await withJournalStore { store in
            try await store.withWrite { db in
                try insertEntry(db, id: "e1", term: "Siobhan", folded: "siobhan", starred: 1, hits: 7)
                try insertAlias(db, id: "a1", entryID: "e1", text: "Shivon", folded: "shivon", count: 3)
                try insertAlias(db, id: "a2", entryID: "e1", text: "Chevonne", folded: "chevonne", via: "field")
            }
            let before = try await dump(store)
            let set = try await store.withWrite { db in
                var journal = PersonalizationJournal()
                for alias in ["a1", "a2"] {
                    try journal.delete(db, .dictionaryAlias, id: alias)
                }
                try journal.delete(db, .dictionaryEntry, id: "e1")
                return try journal.commit(
                    db, messageKey: "removed-word", author: .owner, turnID: nil, createdAt: stamp)
            }
            #expect(try await rowCount(store, "dictionary_entry") == 0)
            #expect(try await rowCount(store, "dictionary_alias") == 0)
            let fields = try await store.withDatabase { db in
                try Row.fetchAll(
                    db, sql: "SELECT field_name, after_value FROM change_field WHERE change_set_id = ?",
                    arguments: [set]
                ).map { row -> String in
                    let name: String = row["field_name"]
                    let after: String? = row["after_value"]
                    return "\(name):\(after ?? "nil")"
                }
            }
            #expect(fields == ["row:nil", "row:nil", "row:nil"])
            _ = try await store.undoChangeSet(id: set, at: Date())
            #expect(try await dump(store) == before)
        }
    }

    @Test func editThenUndoRestoresTheOldTerm() async throws {
        try await withJournalStore { store in
            try await store.withWrite { db in
                try insertEntry(db, id: "e1", term: "Shivon", folded: "shivon")
            }
            let before = try await dump(store)
            let set = try await store.withWrite { db in
                var journal = PersonalizationJournal()
                try journal.track(db, .dictionaryEntry, id: "e1") {
                    try db.execute(
                        sql: "UPDATE dictionary_entry SET term = 'Siobhan', folded = 'siobhan' WHERE id = 'e1'")
                }
                return try journal.commit(
                    db, messageKey: "edited-word", author: .owner, turnID: nil, createdAt: stamp)
            }
            _ = try await store.undoChangeSet(id: set, at: Date())
            #expect(try await dump(store) == before)
        }
    }

    @Test func undoTwiceReturnsUndoneAndWritesNothing() async throws {
        try await withJournalStore { store in
            let set = try await store.withWrite { db in
                var journal = PersonalizationJournal()
                try journal.track(db, .snippet, id: "s1") {
                    try db.execute(
                        sql: """
                            INSERT INTO snippet (id, trigger_phrase, folded, expansion, created_at, updated_at)
                            VALUES ('s1', 'my address', 'my address', '1 Main St', ?, ?)
                            """,
                        arguments: [stamp, stamp])
                }
                return try journal.commit(
                    db, messageKey: "added-snippet", author: .owner, turnID: nil, createdAt: stamp)
            }
            #expect(try await store.undoChangeSet(id: set, at: Date()).state == .undone)
            let sets = try await rowCount(store, "change_set")
            let after = try await dump(store)
            let again = try await store.undoChangeSet(id: set, at: Date())
            #expect(again.state == .undone)
            #expect(again.recordedChangeSetID == nil)
            #expect(try await rowCount(store, "change_set") == sets)
            #expect(try await dump(store) == after)
        }
    }

    @Test func restoringAKeyAnotherEntryTookNamesThatEntry() async throws {
        try await withJournalStore { store in
            try await store.withWrite { db in
                try insertEntry(db, id: "e1", term: "pgvector", folded: "pgvector")
            }
            let set = try await store.withWrite { db in
                var journal = PersonalizationJournal()
                try journal.delete(db, .dictionaryEntry, id: "e1")
                return try journal.commit(
                    db, messageKey: "removed-word", author: .owner, turnID: nil, createdAt: stamp)
            }
            try await store.withWrite { db in
                try insertEntry(db, id: "e2", term: "PG Vector", folded: "pgvector")
            }
            await #expect(throws: StoreError.duplicate(existingTerm: "PG Vector")) {
                try await store.undoChangeSet(id: set, at: Date())
            }
            let state = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [set])
            }
            #expect(state == "available")
        }
    }

    /// A cleared candidate, tombstone and learned alias that come back before Undo (dictation records candidates and
    /// tombstones on its own) do not block it: the rows that exist stand, the candidate keeps the higher count.
    @Test func undoingAClearAfterThePairsCameBackSucceeds() async throws {
        try await withJournalStore { store in
            _ = try await store.recordCandidate(wrong: "Marid", right: "Mairéad", from: .notKept)
            _ = try await store.recordCandidate(wrong: "Marid", right: "Mairéad", from: .notKept)
            try await addTombstone(store, span: "Shivon", term: "Siobhan")
            _ = try await store.learn(
                pairs: [LearnedPair(wrong: "Owen", right: "Eoin")], via: .correction, from: .notKept)
            let set = try #require(try await store.clearLearned())
            _ = try await store.recordCandidate(wrong: "Marid", right: "Mairéad", from: .notKept)
            try await addTombstone(store, span: "Shivon", term: "Siobhan")

            #expect(try await store.undoChangeSet(id: set, at: Date()).state == .undone)
            let candidates = try await store.learnCandidates()
            #expect(candidates.map(\.rightText) == ["Mairéad"])
            #expect(candidates.first?.count == 2)
            #expect(try await store.tombstones().count == 1)
            #expect(try await store.dictionaryEntries().map(\.term) == ["Eoin"])
        }
    }

    /// An alias whose entry was removed since is dropped on Undo; one the entry already has again is kept once.
    @Test func undoingAnAliasRemovalSkipsAnAliasThatExistsAgain() async throws {
        try await withJournalStore { store in
            try await store.withWrite { db in
                try insertEntry(db, id: "e1", term: "Siobhan", folded: "siobhan")
            }
            _ = try await store.editWord(id: "e1", term: "Siobhan", aliases: ["Shivon"])
            let removed = try #require(try await store.editWord(id: "e1", term: "Siobhan", aliases: []))
            _ = try await store.editWord(id: "e1", term: "Siobhan", aliases: ["Shivon"])
            #expect(try await store.undoChangeSet(id: removed, at: Date()).state == .undone)
            #expect(try await store.aliases(entryID: "e1").map(\.text) == ["Shivon"])
        }
    }

    /// Undo of a learn after a later edit of the same word keeps that edit and reports it, like the note journal: the
    /// later alias is not cascaded away, the star stays, and the later edit can still be undone.
    @Test func undoingALearnKeepsALaterEditOfTheSameWord() async throws {
        try await withJournalStore { store in
            let learned = try #require(
                try await store.learn(
                    pairs: [LearnedPair(wrong: "Shivon", right: "Siobhan")], via: .correction, from: .notKept))
            let entry = try #require(try await store.dictionaryEntries().first)
            let edited = try #require(
                try await store.editWord(id: entry.id, term: "Siobhan", aliases: ["Shivon", "Shiv"]))
            let result = try await store.undoChangeSet(id: learned, at: Date())
            #expect(result.state == .undone)
            #expect(result.keptFields == ["dictionary_entry"])
            #expect(try await store.dictionaryEntries().map(\.term) == ["Siobhan"])
            #expect(try await store.aliases(entryID: entry.id).map(\.text) == ["Shiv"])
            #expect(try await store.undoChangeSet(id: edited, at: Date()).keptFields.isEmpty)
            #expect(try await store.aliases(entryID: entry.id).isEmpty)
        }
    }

    /// An edited column changed again since is kept and named; usage written since is neither reverted nor blocking.
    @Test func undoingAnEditKeepsLaterValuesAndUsage() async throws {
        try await withJournalStore { store in
            try await store.withWrite { db in
                try insertEntry(db, id: "e1", term: "Siobhan", folded: "siobhan")
            }
            let starred = try #require(try await store.setStarred(id: "e1", starred: true))
            let renamed = try #require(try await store.editWord(id: "e1", term: "Siobhán"))
            try await store.recordUse(entryIDs: ["e1"])
            let first = try await store.undoChangeSet(id: renamed, at: Date())
            #expect(first.keptFields.isEmpty)
            let second = try await store.undoChangeSet(id: starred, at: Date())
            #expect(second.keptFields.isEmpty)
            let entry = try #require(try await store.dictionaryEntries().first)
            #expect(entry.term == "Siobhan")
            #expect(entry.starred == false)
            #expect(entry.hitCount == 1)

            let renamedAgain = try #require(try await store.editWord(id: "e1", term: "Siobhán"))
            _ = try await store.editWord(id: "e1", term: "Shevaun")
            let kept = try await store.undoChangeSet(id: renamedAgain, at: Date())
            #expect(kept.keptFields.contains("term"))
            #expect(try await store.dictionaryEntries().first?.term == "Shevaun")
        }
    }

    @Test func aSetMixingNotesAndPersonalizationIsRefused() async throws {
        try await withJournalStore { store in
            let note = try await store.insertNote(title: nil, body: "alpha\n", createdAt: Date())
            let set = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT id FROM change_set ORDER BY seq DESC LIMIT 1")
            }
            let id = try #require(set)
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        INSERT INTO change_field (id, change_set_id, object_kind, object_id, field_name, after_value)
                        VALUES ('mixed', ?, 'dictionary_entry', 'e1', 'row', '{}')
                        """,
                    arguments: [id])
            }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.undoChangeSet(id: id, at: Date())
            }
            #expect(try await store.noteBody(id: note) == "alpha\n")
        }
    }

    @Test func aCommitWithoutChangesIsRefused() async throws {
        try await withJournalStore { store in
            await #expect(throws: StoreError.invalidJournal) {
                try await store.withWrite { db in
                    try PersonalizationJournal().commit(
                        db, messageKey: "added-word", author: .owner, turnID: nil, createdAt: stamp)
                }
            }
        }
    }

    @Test func everyMessageKeyHasATemplateAndAnUndoName() throws {
        #expect(ChangeMessage.personalizationKeys.count == 18)
        for key in ChangeMessage.personalizationKeys {
            let name = try #require(ChangeMessage.undoName(forKey: key))
            #expect(!name.isEmpty)
            let text = try ChangeMessage.text(key: key, noteExists: false, title: nil)
            #expect(!text.isEmpty)
        }
        #expect(ChangeMessage.undoName(forKey: "added-word") == "Add Word")
        #expect(ChangeMessage.undoName(forKey: "imported-words") == "Import Words")
        #expect(ChangeMessage.undoName(forKey: "edited-snippet") == "Edit Snippet")
        #expect(ChangeMessage.undoName(forKey: "edited-note") == nil)
    }
}

private func withJournalStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func insertEntry(
    _ db: Database, id: String, term: String, folded: String, starred: Int = 0, hits: Int = 0
) throws {
    try db.execute(
        sql: """
            INSERT INTO dictionary_entry (id, term, folded, source, starred, created_at, last_used_at, hit_count)
            VALUES (?, ?, ?, 'manual', ?, '2026-12-01T08:00:00Z', NULL, ?)
            """,
        arguments: [id, term, folded, starred, hits])
}

private func insertAlias(
    _ db: Database, id: String, entryID: String, text: String, folded: String, via: String? = nil, count: Int = 1
) throws {
    try db.execute(
        sql: """
            INSERT INTO dictionary_alias (id, entry_id, text, folded, source, learned_via, count, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, '2026-12-02T08:00:00Z')
            """,
        arguments: [id, entryID, text, folded, via == nil ? "manual" : "learned", via, count])
}

private func rowCount(_ store: LocalStore, _ table: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
    }
}

/// Every personalization row, in id order, as its journal JSON.
private func dump(_ store: LocalStore) async throws -> [String] {
    try await store.withDatabase { db in
        var rows: [String] = []
        for kind in PersonalizationKind.allCases {
            let ids = try String.fetchAll(db, sql: "SELECT id FROM \(kind.table) ORDER BY id")
            for id in ids {
                rows.append(try PersonalizationJournal.snapshot(db, kind, id: id) ?? "")
            }
        }
        return rows
    }
}
