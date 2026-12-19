import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// add-small-requests D2: what Halo learned from a dictation is forgotten with it, and what the owner added or
/// confirmed is not.
@Suite struct LearnedSourcesTests {
    private let pair = LearnedPair(wrong: "Shivon", right: "Siobhan")

    private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
    }

    private func dictation(_ store: LocalStore, _ words: String = "ask Shivon") async throws -> String {
        let uuid = UUID()
        try await beginJournal(store, id: uuid, at: Date())
        try await appendInChunks(store, id: uuid, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: uuid, text: textFields(words))
        return LocalStore.key(uuid)
    }

    private func words(_ store: LocalStore) async throws -> [String] {
        try await store.dictionaryEntries().map(\.term).sorted()
    }

    private func spellings(_ store: LocalStore) async throws -> [String] {
        try await store.aliases().map(\.text).sorted()
    }

    /// Every stored copy of a word, in the tables and in the journal.
    private func copies(_ store: LocalStore, of word: String) async throws -> Int {
        try await store.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT count(*) FROM dictionary_entry WHERE term = :word)
                      + (SELECT count(*) FROM dictionary_alias WHERE text = :word)
                      + (SELECT count(*) FROM learn_candidate WHERE right_text = :word OR wrong_text = :word)
                      + (SELECT count(*) FROM change_field
                         WHERE instr(COALESCE(before_value, '') || COALESCE(after_value, ''), :word) > 0)
                    """,
                arguments: ["word": word]) ?? -1
        }
    }

    @Test func trashForgetsTheLearnedWordAndUndoBringsItBack() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            let moved = try #require(try await store.trashDictations(ids: [id], at: Date()))
            #expect(try await words(store).isEmpty)
            #expect(try await spellings(store).isEmpty)
            _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
            _ = try await store.trashDictations(ids: [id], at: Date())
            _ = try await store.restoreDictations(ids: [id], at: Date())
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
        }
    }

    @Test(arguments: ["delete", "erase all", "empty trash"])
    func erasingTheDictationErasesEveryCopyOfWhatItTaught(_ path: String) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            #expect(try await copies(store, of: "Siobhan") > 0)
            switch path {
            case "delete": try await store.deleteDictation(id: id)
            case "erase all": _ = try await store.deleteAllDictations()
            default:
                _ = try await store.trashDictations(ids: [id], at: Date())
                try await store.emptyTrash()
            }
            #expect(try await copies(store, of: "Siobhan") == 0)
            #expect(try await copies(store, of: "Shivon") == 0)
            #expect(try await store.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM learned_source") } == 0)
        }
    }

    @Test func aWordTaughtByTwoDictationsStaysUntilBothAreDeleted() async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: first) == 1)
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: second) == 2)
            _ = try await store.learn(pairs: [pair], via: .field, from: second)
            try await store.deleteDictation(id: second)
            #expect(try await words(store) == ["Siobhan"])
            _ = try await store.trashDictations(ids: [first], at: Date())
            #expect(try await words(store).isEmpty)
        }
    }

    @Test func aSuggestionGoesWithItsDictation() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: id)
            let moved = try #require(try await store.trashDictations(ids: [id], at: Date()))
            #expect(try await store.learnCandidates().isEmpty)
            _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            #expect(try await store.learnCandidates().count == 1)
            try await store.deleteDictation(id: id)
            #expect(try await copies(store, of: "Siobhan") == 0)
        }
    }

    @Test(arguments: ["star", "edit", "teach", "import", "suggestion", "put back"])
    func confirmingByHandKeepsTheWord(_ action: String) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            if action == "suggestion" {
                _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: id)
                let candidate = try #require(try await store.learnCandidates().first)
                _ = try await store.addCandidateAsWord(id: candidate.id)
            } else {
                _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            }
            let entry = try #require(try await store.dictionaryEntries().first)
            switch action {
            case "star": _ = try await store.setStarred(id: entry.id, starred: true)
            case "edit": _ = try await store.editWord(id: entry.id, term: "Siobhan", aliases: ["Shivon", "Shavon"])
            case "teach": _ = try await store.teach(term: "Siobhan", alias: "Shivon")
            case "import": _ = try await store.importWords([.alias(wrong: "Shivon", right: "Siobhan")])
            case "put back":
                _ = try await store.trashDictations(ids: [id], at: Date())
                try await store.restorePersonalization(id: entry.id, kind: .word)
            default: break
            }
            try await store.deleteDictation(id: id)
            #expect(try await words(store) == ["Siobhan"])
            // A star confirms the word, not the misspelling Halo heard.
            #expect(try await spellings(store).contains("Shivon") == (action != "star"))
        }
    }

    @Test func aWordTheOwnerAddedLosesOnlyItsLearnedSpelling() async throws {
        try await withStore { store in
            _ = try await store.addWord(term: "Siobhan", aliases: ["Shavon"])
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            #expect(try await spellings(store) == ["Shavon", "Shivon"])
            try await store.deleteDictation(id: id)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shavon"])
        }
    }

    @Test func wordsLearnedWithNoKnownDictationStay() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction)
            // A later sighting from a known dictation does not make the older word depend on it.
            _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            try await store.deleteDictation(id: id)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
        }
    }

    @Test(arguments: [false, true])
    func expiryKeepsTheWordUnlessTheOwnerHadDeletedTheDictation(_ trashed: Bool) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            if trashed { _ = try await store.trashDictations(ids: [id], at: Date()) }
            try await store.write { db in
                try db.execute(
                    sql: "UPDATE dictation SET expires_at = ? WHERE id = ?",
                    arguments: [StoreTime.string(from: Date().addingTimeInterval(-60)), id])
            }
            try await store.runRetention(at: Date())
            #expect(try await store.dictation(id: id) == nil)
            #expect(try await words(store) == (trashed ? [] : ["Siobhan"]))
            #expect(try await (copies(store, of: "Shivon") > 0) == !trashed)
        }
    }

    @Test func aWordAddedAgainMeanwhileWinsOverTheForgottenOne() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: id)
            let moved = try #require(try await store.trashDictations(ids: [id], at: Date()))
            _ = try await store.addWord(term: "Siobhan")
            _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await store.dictionaryEntries().first?.source == .manual)
        }
    }
}
