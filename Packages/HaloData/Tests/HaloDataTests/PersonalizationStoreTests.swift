import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct PersonalizationStoreTests {
    @Test func aWordWithTheSameKeyIsADuplicate() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "pgvector")
            await #expect(throws: StoreError.duplicate(existingTerm: "pgvector")) {
                try await store.addWord(term: "PG Vector")
            }
            #expect(try await store.dictionaryEntries().map(\.term) == ["pgvector"])
            #expect(String(describing: StoreError.duplicate(existingTerm: "pgvector")) == "duplicate")
        }
    }

    @Test func twoCyrillicNamesCoexist() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "Иван")
            _ = try await store.addWord(term: "Пётр")
            let entries = try await store.dictionaryEntries()
            #expect(Set(entries.map(\.term)) == ["Иван", "Пётр"])
            #expect(entries.allSatisfy { !$0.key.isEmpty })
            await #expect(throws: StoreError.duplicate(existingTerm: "Иван")) {
                try await store.addWord(term: "иван")
            }
        }
    }

    @Test func aTermWithoutALetterOrDigitIsRefused() async throws {
        try await withPersonalStore { store in
            await #expect(throws: StoreError.invalidText) { try await store.addWord(term: "--") }
            await #expect(throws: StoreError.invalidText) {
                try await store.addWord(term: String(repeating: "a", count: 61))
            }
            await #expect(throws: StoreError.invalidText) {
                try await store.addSnippet(trigger: "!!", expansion: "text")
            }
        }
    }

    @Test func learnCreatesALearnedEntryAndAliasInOneSet() async throws {
        try await withPersonalStore { store in
            let set = try #require(
                try await store.learn(
                    pairs: [LearnedPair(wrong: "Shivon", right: "Siobhan")], via: .correction, from: .notKept))
            let entry = try #require(try await store.dictionaryEntries().first)
            #expect(entry.term == "Siobhan")
            #expect(entry.source == .learned)
            let alias = try #require(try await store.aliases(entryID: entry.id).first)
            #expect(alias.text == "Shivon")
            #expect(alias.source == .learned)
            #expect(alias.learnedVia == .correction)
            #expect(alias.count == 1)
            #expect(try await fieldCount(store, set: set) == 2)
            #expect(try await setCount(store) == 1)

            _ = try await store.learn(
                pairs: [LearnedPair(wrong: "Shivon", right: "Siobhan")], via: .correction, from: .notKept)
            #expect(try await store.aliases(entryID: entry.id).first?.count == 2)
            #expect(try await store.dictionaryEntries().count == 1)
        }
    }

    @Test func anAccentFixLearnsOnlyTheEntry() async throws {
        try await withPersonalStore { store in
            _ = try await store.learn(
                pairs: [LearnedPair(wrong: "Joaquin", right: "Joaquín")], via: .correction, from: .notKept)
            #expect(try await store.dictionaryEntries().map(\.term) == ["Joaquín"])
            #expect(try await store.aliases().isEmpty)
        }
    }

    @Test func recordCandidateCountsSightings() async throws {
        try await withPersonalStore { store in
            #expect(try await store.recordCandidate(wrong: "Owen", right: "Eoin", from: .notKept) == 1)
            #expect(try await store.recordCandidate(wrong: "owen", right: "Eoin", from: .notKept) == 2)
            let candidate = try #require(try await store.learnCandidates().first)
            #expect(candidate.count == 2)
            try await store.dismissCandidate(id: candidate.id)
            #expect(try await store.recordCandidate(wrong: "Owen", right: "Eoin", from: .notKept) == 0)
            #expect(try await setCount(store) == 0)
        }
    }

    @Test func addingACandidateLearnsItFromTheField() async throws {
        try await withPersonalStore { store in
            _ = try await store.recordCandidate(wrong: "Owen", right: "Eoin", from: .notKept)
            let candidate = try #require(try await store.learnCandidates().first)
            let set = try await store.addCandidateAsWord(id: candidate.id)
            #expect(try await store.learnCandidates().isEmpty)
            #expect(try await store.aliases().first?.learnedVia == .field)
            try await store.undoChangeSet(set)
            #expect(try await store.dictionaryEntries().isEmpty)
            #expect(try await store.learnCandidates().map(\.id) == [candidate.id])
        }
    }

    @Test func clearLearnedRemovesLearnedRowsAndUndoRestoresThem() async throws {
        try await withPersonalStore { store in
            try await seedMixed(store)
            let before = try await personalDump(store)
            let set = try #require(try await store.clearLearned())
            #expect(try await store.dictionaryEntries().map(\.term) == ["Siobhan"])
            #expect(try await store.aliases().map(\.text) == ["Shivon"])
            #expect(try await store.learnCandidates().isEmpty)
            #expect(try await store.tombstones().isEmpty)
            #expect(try await store.changeMessage(id: set) == "Moved learned words to Trash")
            #expect(try await store.undoChangeSet(set).state == .undone)
            #expect(try await personalDump(store) == before)
        }
    }

    @Test func deleteAllWordsIsUndoable() async throws {
        try await withPersonalStore { store in
            try await seedMixed(store)
            let before = try await personalDump(store)
            let set = try #require(try await store.deleteAllWords())
            #expect(try await store.dictionaryEntries().isEmpty)
            #expect(try await store.aliases().isEmpty)
            #expect(try await store.learnCandidates().isEmpty)
            #expect(try await store.tombstones().isEmpty)
            try await store.undoChangeSet(set)
            #expect(try await personalDump(store) == before)
        }
    }

    @Test func editStarAndRemoveAreUndoable() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "Shivon", aliases: ["shiv on"])
            let entry = try #require(try await store.dictionaryEntries().first)
            let before = try await personalDump(store)
            let edit = try #require(try await store.editWord(id: entry.id, term: "Siobhan", aliases: ["Shivon"]))
            #expect(try await store.dictionaryEntries().first?.term == "Siobhan")
            #expect(try await store.aliases().map(\.text) == ["Shivon"])
            try await store.undoChangeSet(edit)
            #expect(try await personalDump(store) == before)
            #expect(try await store.editWord(id: entry.id, term: "Shivon") == nil)

            let star = try #require(try await store.setStarred(id: entry.id, starred: true))
            #expect(try await store.dictionaryEntries().first?.starred == true)
            #expect(try await store.setStarred(id: entry.id, starred: true) == nil)
            try await store.undoChangeSet(star)
            #expect(try await store.dictionaryEntries().first?.starred == false)

            let remove = try #require(try await store.removeWords(ids: [entry.id]))
            #expect(try await store.dictionaryEntries().isEmpty)
            try await store.undoChangeSet(remove)
            #expect(try await personalDump(store) == before)
        }
    }

    @Test func teachAddsTheTermAndATaughtAlias() async throws {
        try await withPersonalStore { store in
            let set = try #require(try await store.teach(term: "Siobhan", alias: "Shivon"))
            let alias = try #require(try await store.aliases().first)
            #expect(alias.learnedVia == .teach)
            #expect(try await store.dictionaryEntries().first?.source == .manual)
            #expect(try await store.teach(term: "Siobhan", alias: "Shivon") == nil)
            try await store.undoChangeSet(set)
            #expect(try await store.dictionaryEntries().isEmpty)
        }
    }

    @Test func importsSkipTakenKeysAndUndoAsOne() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "pgvector")
            let set = try #require(
                try await store.importWords([
                    .term("PG Vector"), .term("Bellwether"),
                    .alias(wrong: "c thirty", right: "calendly.com/call/30-mins"),
                ]))
            let terms = Set(try await store.dictionaryEntries().map(\.term))
            #expect(terms == ["pgvector", "Bellwether", "calendly.com/call/30-mins"])
            #expect(try await store.aliases().map(\.text) == ["c thirty"])
            try await store.undoChangeSet(set)
            #expect(try await store.dictionaryEntries().map(\.term) == ["pgvector"])

            let snippets = try #require(
                try await store.importSnippets([
                    .snippet(trigger: "my address", expansion: "1 Main St"),
                    .snippet(trigger: "My Address", expansion: "2 Main St"),
                ]))
            #expect(try await store.snippets().map(\.expansion) == ["1 Main St"])
            #expect(try await store.changeMessage(id: snippets) == "Imported snippets")
        }
    }

    @Test func snippetsAreJournaled() async throws {
        try await withPersonalStore { store in
            let add = try await store.addSnippet(trigger: "住所", expansion: "東京都")
            _ = try await store.addSnippet(trigger: "署名", expansion: "山田")
            await #expect(throws: StoreError.duplicate(existingTerm: "住所")) {
                try await store.addSnippet(trigger: "住所", expansion: "x")
            }
            let first = try #require(try await store.snippets().first { $0.trigger == "住所" })
            let edit = try #require(try await store.editSnippet(id: first.id, trigger: "住所", expansion: "大阪"))
            #expect(try await store.snippets().first { $0.id == first.id }?.expansion == "大阪")
            try await store.undoChangeSet(edit)
            #expect(try await store.snippets().first { $0.id == first.id }?.expansion == "東京都")
            let remove = try #require(try await store.removeSnippets(ids: [first.id]))
            #expect(try await store.snippets().count == 1)
            try await store.undoChangeSet(remove)
            try await store.undoChangeSet(add)
            #expect(try await store.snippets().map(\.trigger) == ["署名"])
            try await store.recordSnippetUse(ids: [try #require(try await store.snippets().first?.id)])
            #expect(try await store.snippets().first?.useCount == 1)
        }
    }

    /// The store keeps no control character in an expansion, whether added, edited or imported (D14).
    @Test func snippetExpansionsLoseControlCharacters() async throws {
        try await withPersonalStore { store in
            _ = try await store.addSnippet(trigger: "deploy", expansion: "make deploy\u{0F}")
            let snippet = try #require(try await store.snippets().first)
            #expect(snippet.expansion == "make deploy")
            _ = try await store.editSnippet(id: snippet.id, trigger: "deploy", expansion: "make\u{1B}[201~ ship")
            #expect(try await store.snippets().first?.expansion == "make[201~ ship")
        }
    }

    @Test func usageIsRecordedWithoutAChangeSet() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "Siobhan")
            let entry = try #require(try await store.dictionaryEntries().first)
            let sets = try await setCount(store)
            try await store.recordUse(entryIDs: [entry.id], at: Date(timeIntervalSince1970: 1_800_000_000))
            let used = try #require(try await store.dictionaryEntries().first)
            #expect(used.hitCount == 1)
            #expect(used.lastUsedAt == Date(timeIntervalSince1970: 1_800_000_000))
            try await addTombstone(store, span: "Shivon", term: "Siobhan")
            try await addTombstone(store, span: "shivon", term: "SIOBHAN")
            #expect(
                try await store.tombstones().map(\.pair) == [TombstonePair(spanFold: "shivon", termFold: "siobhan")])
            #expect(try await setCount(store) == sets)
        }
    }

    /// A replacement the user undid leaves a tombstone; stating the pair again in the dictionary (Add, Edit or Teach
    /// Halo) lifts it, and Undo of that edit puts it back. Other pairs stay blocked.
    @Test func statingAPairLiftsItsTombstone() async throws {
        try await withPersonalStore { store in
            let shivon = TombstonePair(spanFold: "shivon", termFold: "siobhan")
            let chevonne = TombstonePair(spanFold: "chevonne", termFold: "siobhan")
            try await addTombstone(store, span: "Shivon", term: "Siobhan")
            try await addTombstone(store, span: "Chevonne", term: "Siobhan")
            let added = try await store.addWord(term: "Siobhan", aliases: ["Shivon"])
            #expect(try await store.tombstones().map(\.pair) == [chevonne])
            try await store.undoChangeSet(added)
            #expect(Set(try await store.tombstones().map(\.pair)) == [shivon, chevonne])

            _ = try await store.addWord(term: "Siobhan")
            #expect(Set(try await store.tombstones().map(\.pair)) == [shivon, chevonne])
            let entry = try #require(try await store.dictionaryEntries().first)
            _ = try await store.editWord(id: entry.id, term: "Siobhan", aliases: ["Chevonne"])
            #expect(try await store.tombstones().map(\.pair) == [shivon])

            _ = try await store.teach(term: "Siobhan", alias: "Shivon")
            #expect(try await store.tombstones().isEmpty)
        }
    }

    @Test func anAgentAuthorAndTurnAreStored() async throws {
        try await withPersonalStore { store in
            let set = try await store.addWord(term: "Siobhan", author: .agent, turnID: "turn-1")
            let row = try await store.withDatabase { db -> [String?] in
                guard
                    let row = try Row.fetchOne(
                        db, sql: "SELECT author, turn_id, pin_until FROM change_set WHERE id = ?", arguments: [set])
                else { return [] }
                return [row["author"], row["turn_id"], row["pin_until"]]
            }
            #expect(row.count == 3)
            #expect(row[0] == "agent")
            #expect(row[1] == "turn-1")
            #expect(row[2] != nil)
        }
    }

    @Test func entriesSurviveAReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        _ = try await first.addWord(term: "Siobhan", aliases: ["Shivon"])
        await first.close()
        let second = fixture.store()
        try await second.open()
        let entry = try #require(try await second.dictionaryEntries().first)
        #expect(entry.term == "Siobhan")
        #expect(entry.source == .manual)
        let alias = try #require(try await second.aliases(entryID: entry.id).first)
        #expect(alias.text == "Shivon")
        #expect(alias.source == .manual)
    }

    @Test func clearLearnedMovesRowsToTrashAndPutBackRestoresSpellings() async throws {
        try await withPersonalStore { store in
            try await seedMixed(store)
            let when = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
            let set = try #require(try await store.clearLearned(at: when))
            #expect(try await store.dictionaryEntries().map(\.term) == ["Siobhan"])
            #expect(try await store.aliases().map(\.text) == ["Shivon"])
            #expect(try await store.learnCandidates().isEmpty)
            #expect(try await store.tombstones().isEmpty)
            let trash = try await store.trashRows()
            #expect(Set(trash.map(\.kind)) == Set([TrashKind.word, .spelling, .suggestion]))
            let word = try #require(trash.first { $0.kind == .word })
            #expect(word.title == "Eoin")
            let spelling = try #require(trash.first { $0.kind == .spelling })
            #expect(spelling.title == "Chevonne")
            #expect(trash.first { $0.kind == .suggestion }?.title == "Marid for Mairéad")
            #expect(word.eraseAt == when.addingTimeInterval(StoreTime.retentionSeconds))

            _ = try await store.restorePersonalization(id: word.id, kind: .word, at: when)
            #expect(try await store.dictionaryEntries().map(\.term).sorted() == ["Eoin", "Siobhan"])
            #expect(try await store.aliases(entryID: word.id).map(\.text) == ["Owen"])
            _ = try await store.restorePersonalization(id: spelling.id, kind: .spelling, at: when)
            #expect(try await store.aliases().map(\.text).sorted() == ["Chevonne", "Owen", "Shivon"])

            try await store.undoChangeSet(set)
            #expect(try await store.tombstones().count == 1)
            #expect(try await store.learnCandidates().count == 1)
        }
    }

    @Test func deleteAllWordsGoesToTrashAndALiveWordBlocksPutBack() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "Siobhan", aliases: ["Shivon"])
            let when = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
            _ = try #require(try await store.deleteAllWords(at: when))
            #expect(try await store.dictionaryEntries().isEmpty)
            let word = try #require(try await store.trashRows().first { $0.kind == .word })
            #expect(word.title == "Siobhan")
            _ = try await store.addWord(term: "Siobhan")
            await #expect(throws: StoreError.duplicate(existingTerm: "Siobhan")) {
                try await store.restorePersonalization(id: word.id, kind: .word, at: when)
            }
            #expect(try await store.dictionaryEntries().map(\.term) == ["Siobhan"])
            #expect(try await store.trashRows().contains { $0.id == word.id })
        }
    }

    @Test func oneSnippetDeletesAndSeveralMoveToTrashUntilPurge() async throws {
        try await withPersonalStore { store in
            _ = try await store.addSnippet(trigger: "address", expansion: "1 Main St")
            _ = try await store.addSnippet(trigger: "sign", expansion: "Thanks")
            let one = try #require(try await store.snippets().first { $0.trigger == "address" })
            _ = try #require(try await store.removeSnippets(ids: [one.id]))
            #expect(try await store.snippets().map(\.trigger) == ["sign"])
            #expect(try await store.trashRows().isEmpty)
            let kept = try #require(try await store.snippets().first)
            _ = try await store.addSnippet(trigger: "phone", expansion: "555")
            let phone = try #require(try await store.snippets().first { $0.trigger == "phone" })
            let when = try #require(StoreTime.date(from: "2026-01-01T00:00:00Z"))
            let bulk = try #require(try await store.removeSnippets(ids: [kept.id, phone.id], at: when))
            #expect(try await store.snippets().isEmpty)
            let trashed = try await store.trashRows().filter { $0.kind == .snippet }
            #expect(Set(trashed.map(\.title)) == ["sign", "phone"])
            _ = try await store.restorePersonalization(id: kept.id, kind: .snippet, at: when)
            #expect(try await store.snippets().map(\.trigger) == ["sign"])
            try await store.undoChangeSet(bulk)
            #expect(Set(try await store.snippets().map(\.trigger)) == ["sign", "phone"])

            _ = try #require(try await store.removeSnippets(ids: [kept.id, phone.id], at: when))
            try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-30T23:59:59Z")))
            #expect(try await store.trashRows().filter { $0.kind == .snippet }.count == 2)
            try await store.runRetention(at: try #require(StoreTime.date(from: "2026-01-31T00:00:00Z")))
            #expect(try await store.trashRows().isEmpty)
            #expect(try await store.snippets().isEmpty)
        }
    }

    @Test func emptyTrashAndDeleteNowEraseDictionaryRows() async throws {
        try await withPersonalStore { store in
            try await seedMixed(store)
            _ = try #require(try await store.clearLearned())
            let word = try #require(try await store.trashRows().first { $0.kind == .word })
            #expect(try await journalHolds(store, word.title))
            #expect(try await store.deleteTrashedItem(id: word.id, kind: .word))
            #expect(try await journalHolds(store, word.title) == false)
            #expect(try await store.trashRows().contains { $0.kind == .word } == false)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.restorePersonalization(id: word.id, kind: .word)
            }
            #expect(try await store.trashRows().isEmpty == false)
            _ = try await store.emptyTrash()
            #expect(try await store.trashRows().isEmpty)
            #expect(try await store.learnCandidates().isEmpty)
            #expect(try await store.tombstones().isEmpty)
            #expect(try await store.dictionaryEntries().map(\.term) == ["Siobhan"])
            #expect(try await journalHolds(store, "Siobhan"))
            for erased in ["Chevonne", "Owen", "Marid", "Mairéad", "bellwether", "nevewhether"] {
                #expect(try await journalHolds(store, erased) == false)
            }
        }
    }

    @Test func removingOneWordStillDeletesIt() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "Siobhan", aliases: ["Shivon"])
            let entry = try #require(try await store.dictionaryEntries().first)
            _ = try #require(try await store.removeWords(ids: [entry.id]))
            #expect(try await store.dictionaryEntries().isEmpty)
            #expect(try await store.trashRows().isEmpty)
            #expect(try await journalHolds(store, "Siobhan"))
            #expect(try await journalHolds(store, "Shivon"))
        }
    }
}

private func withPersonalStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

/// A manual entry with a manual alias and a learned alias, a learned entry with its alias, a candidate and a tombstone.
private func seedMixed(_ store: LocalStore) async throws {
    _ = try await store.addWord(term: "Siobhan", aliases: ["Shivon"])
    _ = try await store.learn(pairs: [LearnedPair(wrong: "Chevonne", right: "Siobhan")], via: .field, from: .notKept)
    _ = try await store.learn(pairs: [LearnedPair(wrong: "Owen", right: "Eoin")], via: .correction, from: .notKept)
    _ = try await store.recordCandidate(wrong: "Marid", right: "Mairéad", from: .notKept)
    try await addTombstone(store, span: "Neve whether", term: "Bellwether")
}

/// A tombstone as the store writes one when a replacement is undone (D10), without a dictation to undo it in.
func addTombstone(_ store: LocalStore, span: String, term: String) async throws {
    try await store.withWrite { db in
        try LocalStore.insertTombstone(db, span: span, term: term, stamp: StoreTime.string(from: Date()))
    }
}

private func setCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? -1 }
}

private func journalHolds(_ store: LocalStore, _ text: String) async throws -> Bool {
    try await store.withDatabase { db in
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM change_field
                  WHERE ifnull(before_value, '') LIKE '%' || ? || '%'
                     OR ifnull(after_value, '') LIKE '%' || ? || '%'
                )
                """,
            arguments: [text, text]) ?? false
    }
}

private func fieldCount(_ store: LocalStore, set: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_field WHERE change_set_id = ?", arguments: [set]) ?? -1
    }
}

/// Every personalization row, in id order, as its journal JSON: a byte-for-byte comparison of the tables.
private func personalDump(_ store: LocalStore) async throws -> [String] {
    try await store.withDatabase { db in
        var rows: [String] = []
        for kind in PersonalizationKind.allCases {
            for id in try String.fetchAll(db, sql: "SELECT id FROM \(kind.table) ORDER BY id") {
                rows.append(try PersonalizationJournal.snapshot(db, kind, id: id) ?? "")
            }
        }
        return rows
    }
}
