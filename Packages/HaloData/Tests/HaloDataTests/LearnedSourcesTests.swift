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
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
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
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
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
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(first)) == 1)
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(second)) == 2)
            _ = try await store.learn(pairs: [pair], via: .field, from: .dictation(second))
            try await store.deleteDictation(id: second)
            #expect(try await words(store) == ["Siobhan"])
            _ = try await store.trashDictations(ids: [first], at: Date())
            #expect(try await words(store).isEmpty)
        }
    }

    @Test func aSuggestionGoesWithItsDictation() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(id))
            let moved = try #require(try await store.trashDictations(ids: [id], at: Date()))
            #expect(try await store.learnCandidates().isEmpty)
            _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            #expect(try await store.learnCandidates().count == 1)
            try await store.deleteDictation(id: id)
            #expect(try await copies(store, of: "Siobhan") == 0)
        }
    }

    @Test(arguments: ["star", "edit", "teach", "teach words", "import", "suggestion", "put back"])
    func confirmingByHandKeepsTheWord(_ action: String) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            if action == "suggestion" {
                _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(id))
                let candidate = try #require(try await store.learnCandidates().first)
                _ = try await store.addCandidateAsWord(id: candidate.id)
            } else {
                _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
            }
            let entry = try #require(try await store.dictionaryEntries().first)
            switch action {
            case "star": _ = try await store.setStarred(id: entry.id, starred: true)
            case "edit": _ = try await store.editWord(id: entry.id, term: "Siobhan", aliases: ["Shivon", "Shavon"])
            case "teach": _ = try await store.teach(term: "Siobhan", alias: "Shivon")
            case "teach words":
                // Nil: the word and spelling are there already, and choosing them again still confirms both.
                _ = try await store.teachWords([
                    .init(term: "Siobhan", spellings: [.init(text: "Shivon", isCommon: false)])
                ])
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

    /// Dictation 2 teaches the word again while dictation 1 is in Trash; with 1 back, deleting 2 takes nothing 1 taught.
    @Test(arguments: ["Shivon", "Shavon"], ["put back", "undo"])
    func aWordTaughtAgainMeanwhileKeepsTheRestoredDictation(_ heardNext: String, _ way: String) async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(first))
            let moved = try #require(try await store.trashDictations(ids: [first], at: Date()))
            _ = try await store.learn(
                pairs: [LearnedPair(wrong: heardNext, right: "Siobhan")], via: .correction, from: .dictation(second))
            if way == "undo" {
                _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            } else {
                _ = try await store.restoreDictations(ids: [first], at: Date())
            }
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == Set(["Shivon", heardNext]).sorted())
            try await store.deleteDictation(id: second)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
            // And it still goes with the last dictation that taught it, leaving no copy.
            try await store.deleteDictation(id: first)
            #expect(try await words(store).isEmpty)
            #expect(try await copies(store, of: "Siobhan") == 0)
        }
    }

    @Test func aSuggestionSeenAgainMeanwhileCountsTheRestoredDictation() async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(first))
            _ = try await store.trashDictations(ids: [first], at: Date())
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(second))
            _ = try await store.restoreDictations(ids: [first], at: Date())
            #expect(try await store.learnCandidates().map(\.count) == [2])
            try await store.deleteDictation(id: second)
            #expect(try await store.learnCandidates().map(\.count) == [1])
        }
    }

    /// Undo of a learned word gives back Halo's own guess, which still follows its dictations.
    @Test func aSuggestionBroughtBackByUndoFollowsItsDictations() async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(first))
            let learned = try #require(try await store.learnInField(pairs: [pair], from: .dictation(second)))
            _ = try await store.trashDictations(ids: [first, second], at: Date())
            _ = try await store.undoChangeSet(learned.changeSetID)
            #expect(try await words(store).isEmpty)
            #expect(try await store.learnCandidates().isEmpty)
            _ = try await store.restoreDictations(ids: [first], at: Date())
            #expect(try await store.learnCandidates().map(\.count) == [1])
            try await store.deleteDictation(id: first)
            #expect(try await store.learnCandidates().isEmpty)
        }
    }

    /// Add makes the word the owner's. Its Undo gives back the guess, with the dictation it came from.
    @Test(arguments: ["after undo", "before undo", "in trash"])
    func anAddedSuggestionBroughtBackByUndoFollowsItsDictation(_ deletedWhen: String) async throws {
        try await withStore { store in
            let first = try await dictation(store)
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(first))
            let id = try #require(try await store.learnCandidates().first).id
            let added = try await store.addCandidateAsWord(id: id)
            switch deletedWhen {
            case "before undo":
                try await store.deleteDictation(id: first)
                #expect(try await words(store) == ["Siobhan"])
                #expect(try await spellings(store) == ["Shivon"])
                _ = try await store.undoChangeSet(added)
            case "in trash":
                _ = try await store.trashDictations(ids: [first], at: Date())
                #expect(try await words(store) == ["Siobhan"])
                _ = try await store.undoChangeSet(added)
                #expect(try await store.learnCandidates().isEmpty)
                _ = try await store.restoreDictations(ids: [first], at: Date())
                #expect(try await store.learnCandidates().map(\.count) == [1])
                try await store.deleteDictation(id: first)
            default:
                _ = try await store.undoChangeSet(added)
                #expect(try await store.learnCandidates().map(\.count) == [1])
                try await store.deleteDictation(id: first)
            }
            #expect(try await words(store).isEmpty)
            #expect(try await store.learnCandidates().isEmpty)
            let left = try await store.read { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM learn_candidate")
            }
            #expect(left == 0)
        }
    }

    /// The word was learned again while the cleared one was in Trash. Undo asks for the word, so the live one stays for
    /// good, and the cleared copies stay in Trash until their dictation is erased.
    @Test(arguments: ["Shivon", "Shavon"])
    func undoOfClearConfirmsTheWordLearnedAgain(_ heardNext: String) async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(first))
            let cleared = try #require(try await store.clearLearned())
            _ = try await store.learn(
                pairs: [LearnedPair(wrong: heardNext, right: "Siobhan")], via: .correction, from: .dictation(second))
            _ = try await store.undoChangeSet(cleared)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == [heardNext])
            try await store.deleteDictation(id: second)
            #expect(try await words(store) == ["Siobhan"])
            // The spelling Undo asked for stays. Another one still goes with its dictation.
            #expect(try await spellings(store) == (heardNext == "Shivon" ? ["Shivon"] : []))
            try await store.deleteDictation(id: first)
            #expect(try await words(store) == ["Siobhan"])
            let trashed = try await store.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT (SELECT count(*) FROM dictionary_entry WHERE trashed_at IS NOT NULL)
                          + (SELECT count(*) FROM dictionary_alias WHERE trashed_at IS NOT NULL)
                        """)
            }
            #expect(trashed == 0)
        }
    }

    /// The same for one spelling of a word the owner added, cleared or removed, then learned again.
    @Test(arguments: ["clear", "remove"])
    func undoConfirmsASpellingLearnedAgain(_ way: String) async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            _ = try await store.addWord(term: "Siobhan")
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(first))
            let gone: String?
            if way == "clear" {
                gone = try await store.clearLearned()
            } else {
                let entry = try #require(try await store.dictionaryEntries().first)
                gone = try await store.editWord(id: entry.id, term: "Siobhan", aliases: [])
            }
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(second))
            _ = try await store.undoChangeSet(try #require(gone))
            try await store.deleteDictation(id: second)
            #expect(try await spellings(store) == ["Shivon"])
        }
    }

    /// What a dismissal keeps is the pair it blocks: no dictation, no count and no time it was heard.
    @Test func aDismissalKeepsOnlyThePairItBlocks() async throws {
        try await withStore { store in
            let heard = Date(timeIntervalSince1970: 1_000)
            let dismissed = Date(timeIntervalSince1970: 2_000)
            let first = try await dictation(store)
            _ = try await store.recordCandidate(wrong: "Shívon", right: "Siobhan", from: .dictation(first), at: heard)
            let id = try #require(try await store.learnCandidates().first).id
            try await store.dismissCandidate(id: id, at: dismissed)
            try await store.deleteDictation(id: first)
            let kept = try #require(try await store.learnCandidates().first)
            #expect(kept.dismissed && kept.rightText == "Siobhan" && kept.wrongText == TermFold.key("Shívon"))
            #expect(kept.count == 0)
            #expect(kept.firstSeenAt == dismissed && kept.lastSeenAt == dismissed)

            // A correction is the owner's own, and its word still goes with its dictation.
            let second = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(second))
            #expect(try await words(store) == ["Siobhan"])
            try await store.deleteDictation(id: second)
            #expect(try await words(store).isEmpty)
        }
    }

    @Test func aWordTheOwnerAddedLosesOnlyItsLearnedSpelling() async throws {
        try await withStore { store in
            _ = try await store.addWord(term: "Siobhan", aliases: ["Shavon"])
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
            #expect(try await spellings(store) == ["Shavon", "Shivon"])
            try await store.deleteDictation(id: id)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shavon"])
        }
    }

    @Test func wordsLearnedWithNoKnownDictationStay() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .notKept)
            // A later sighting from a known dictation does not make the older word depend on it.
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
            try await store.deleteDictation(id: id)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
        }
    }

    @Test(arguments: [false, true])
    func expiryKeepsTheWordUnlessTheOwnerHadDeletedTheDictation(_ trashed: Bool) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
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
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
            let moved = try #require(try await store.trashDictations(ids: [id], at: Date()))
            _ = try await store.addWord(term: "Siobhan")
            _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await store.dictionaryEntries().first?.source == .manual)
        }
    }

    // MARK: Learning after the dictation changed (a late read of the field)

    private func remove(_ store: LocalStore, _ id: String, by path: String) async throws {
        switch path {
        case "trash": _ = try await store.trashDictations(ids: [id], at: Date())
        case "delete": try await store.deleteDictation(id: id)
        case "erase all": _ = try await store.deleteAllDictations()
        default:
            try await store.write { db in
                try db.execute(
                    sql: "UPDATE dictation SET expires_at = ? WHERE id = ?",
                    arguments: [StoreTime.string(from: Date().addingTimeInterval(-60)), id])
            }
            try await store.runRetention(at: Date())
        }
    }

    @Test(arguments: ["trash", "delete", "erase all", "trash, then expire"])
    func aDictationRemovedBeforeLearningTeachesNothing(_ path: String) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            for step in path.components(separatedBy: ", then ") { try await remove(store, id, by: step) }
            #expect(try await store.learn(pairs: [pair], via: .correction, from: .dictation(id)) == nil)
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(id)) == 0)
            #expect(try await store.learnCandidates().isEmpty)
            #expect(try await copies(store, of: "Siobhan") == 0)
        }
    }

    @Test func aDictationThatExpiredBeforeLearningTeachesAWordThatStays() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            try await remove(store, id, by: "expire")
            #expect(try await store.dictation(id: id) == nil)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
        }
    }

    @Test(arguments: [false, true])
    func aPendingDictationIsStillASource(_ settled: Bool) async throws {
        try await withStore { store in
            try await store.enableIndependentJournalForTesting()
            let uuid = UUID()
            let id = LocalStore.key(uuid)
            try await beginJournal(store, id: uuid)
            try await appendInChunks(store, id: uuid, samples: sineSamples(16_000))
            try await store.finishDictationJournal(id: uuid, text: textFields("ask Shivon"))
            // With its outcome the journal can be published; without one it stays pending.
            if settled { try await store.setDictationOutcome(id: uuid, .inserted) }
            #expect(try await store.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM dictation") } == 0)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(id))
            #expect(try await words(store) == ["Siobhan"])

            // Another source leaving does not take a word a pending dictation still holds.
            let otherID = UUID()
            let other = LocalStore.key(otherID)
            try await beginJournal(store, id: otherID)
            try await store.finishDictationJournal(id: otherID, text: textFields("ask Shivon"))
            try await store.setDictationOutcome(id: otherID, .inserted)
            _ = try await store.learn(pairs: [pair], via: .correction, from: .dictation(other))
            #expect(try await store.trashDictations(ids: [other], at: Date()) != nil)
            #expect(try await words(store) == ["Siobhan"])

            if !settled { try await store.setDictationOutcome(id: uuid, .inserted) }
            try await store.deleteDictation(id: id)
            #expect(try await words(store).isEmpty)
            #expect(try await spellings(store).isEmpty)
        }
    }

    @Test func aDeletedSightingDoesNotCount() async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            let third = try await dictation(store)
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(first)) == 1)
            // One dictation is one sighting, however often it is read.
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(first)) == 1)
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(second)) == 2)
            try await store.deleteDictation(id: first)
            #expect(try await store.learnCandidates().map(\.count) == [1])
            let moved = try #require(try await store.trashDictations(ids: [second], at: Date()))
            _ = try await store.undoChangeSet(id: moved.changeSetID, at: Date())
            #expect(try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(third)) == 2)
            _ = try await store.trashDictations(ids: [second], at: Date())
            #expect(try await store.learnCandidates().map(\.count) == [1])
        }
    }

    @Test func aPairSeenInTwoKeptDictationsIsLearnedWithTheSourcesLeft() async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            let third = try await dictation(store)
            #expect(try await store.learnInField(pairs: [pair], from: .dictation(first)) == nil)
            _ = try await store.recordCandidate(wrong: "Shivon", right: "Siobhan", from: .dictation(second))
            try await store.deleteDictation(id: first)
            // The deleted sighting is gone, so the second dictation alone does not promote the pair.
            #expect(try await store.learnInField(pairs: [pair], from: .dictation(second)) == nil)
            #expect(try await store.learnInField(pairs: [pair], from: .dictation(third))?.pairs == [pair])
            try await store.deleteDictation(id: third)
            #expect(try await words(store) == ["Siobhan"])
            try await store.deleteDictation(id: second)
            #expect(try await words(store).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aPairAlsoTaughtWithHistoryOffStays(_ offFirst: Bool) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            let origins: [LearnedOrigin] = offFirst ? [.notKept, .dictation(id)] : [.dictation(id), .notKept]
            #expect(try await store.learnInField(pairs: [pair], from: origins[0]) == nil)
            #expect(try await store.learnInField(pairs: [pair], from: origins[1])?.pairs == [pair])
            try await store.deleteDictation(id: id)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
        }
    }

    @Test(arguments: ["trash", "delete"])
    func aWordTheOwnerAddedSurvivesALateRead(_ path: String) async throws {
        try await withStore { store in
            _ = try await store.addWord(term: "Siobhan", aliases: ["Shivon"])
            let id = try await dictation(store)
            try await remove(store, id, by: path)
            #expect(try await store.learn(pairs: [pair], via: .correction, from: .dictation(id)) == nil)
            #expect(try await words(store) == ["Siobhan"])
            #expect(try await spellings(store) == ["Shivon"])
        }
    }
}
