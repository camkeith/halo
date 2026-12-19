import Foundation
import HaloCore
import Testing

@testable import HaloData

/// One save of "Teach Halo your words" (add-word-calibration D7 to D9).
@Suite struct TeachWordsTests {
    private let words = [
        LocalStore.TaughtWord(
            term: "Priya", spellings: [.init(text: "Pria", isCommon: false), .init(text: "pre", isCommon: true)]),
        LocalStore.TaughtWord(term: "kubectl", spellings: [.init(text: "cube cuttle", isCommon: false)]),
        LocalStore.TaughtWord(term: "Northwind", spellings: []),
    ]

    @Test func oneSaveIsOneChangeMarkedAsTaught() async throws {
        try await withPersonalStore { store in
            let set = try #require(try await store.teachWords(words))
            #expect(try await store.changeMessage(id: set) == "Taught words")
            #expect(ChangeMessage.undoName(forKey: "taught-words") == "Teach Words")
            #expect(Set(try await store.dictionaryEntries().map(\.term)) == ["Priya", "kubectl", "Northwind"])
            #expect(try await store.dictionaryEntries().allSatisfy { $0.source == .manual })
            let aliases = try await store.aliases()
            #expect(aliases.allSatisfy { $0.learnedVia == .teach })
            #expect(Set(aliases.filter { $0.source == .learned }.map(\.text)) == ["Pria", "cube cuttle"])
            #expect(aliases.filter { $0.source == .manual }.map(\.text) == ["pre"])
            #expect(try await store.teachWords(words) == nil)
        }
    }

    @Test func anExistingWordKeepsItsRow() async throws {
        try await withPersonalStore { store in
            _ = try await store.addWord(term: "Priya", aliases: ["Preeya"])
            let before = try #require(try await store.dictionaryEntries().first)
            _ = try await store.teachWords([words[0]])
            #expect(try await store.dictionaryEntries().map(\.id) == [before.id])
            #expect(Set(try await store.aliases().map(\.text)) == ["Preeya", "Pria", "pre"])
        }
    }

    @Test func undoRemovesTheSaveAndThePairsNeverComeBack() async throws {
        try await withPersonalStore { store in
            let set = try #require(try await store.teachWords(words))
            #expect(try await store.undoTeachWords(changeSetID: set, words: words).state == .undone)
            #expect(try await store.dictionaryEntries().isEmpty)
            #expect(try await store.aliases().isEmpty)
            #expect(
                Set(try await store.tombstones().map(\.pair)) == [
                    TombstonePair(spanFold: "pria", termFold: "priya"),
                    TombstonePair(spanFold: "pre", termFold: "priya"),
                    TombstonePair(spanFold: "cubecuttle", termFold: "kubectl"),
                ])
            // Teaching them again adds the words and none of the undone spellings.
            #expect(try await store.teachWords(words) != nil)
            #expect(try await store.dictionaryEntries().count == 3)
            #expect(try await store.aliases().isEmpty)
            #expect(try await store.tombstones().count == 3)
        }
    }

    @Test func aSecondUndoWritesNothing() async throws {
        try await withPersonalStore { store in
            let set = try #require(try await store.teachWords([words[1]]))
            _ = try await store.undoTeachWords(changeSetID: set, words: [words[1]])
            _ = try await store.addWord(term: "kubectl", aliases: ["cube cuttle"])
            #expect(try await store.tombstones().isEmpty)
            _ = try await store.undoTeachWords(changeSetID: set, words: [words[1]])
            #expect(try await store.tombstones().isEmpty)
            #expect(try await store.aliases().map(\.text) == ["cube cuttle"])
        }
    }

    /// If the pairs cannot be remembered, the save stays too, so "couldn't undo" is true.
    @Test func anUndoThatCannotRememberItsPairsChangesNothing() async throws {
        try await withPersonalStore { store in
            let set = try #require(try await store.teachWords(words))
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER no_tombstones BEFORE INSERT ON vocabulary_tombstone
                        BEGIN SELECT RAISE(ABORT, 'full'); END
                        """)
            }
            await #expect(throws: (any Error).self) {
                try await store.undoTeachWords(changeSetID: set, words: words)
            }
            #expect(try await store.dictionaryEntries().count == 3)
            #expect(try await store.aliases().count == 3)
            try await store.withWrite { db in try db.execute(sql: "DROP TRIGGER no_tombstones") }
            #expect(try await store.undoTeachWords(changeSetID: set, words: words).state == .undone)
            #expect(try await store.aliases().isEmpty)
            #expect(try await store.tombstones().count == 3)
        }
    }

    @Test func spellingsRemovedByHandAreRemembered() async throws {
        try await withPersonalStore { store in
            _ = try await store.teachWords(words)
            let entry = try #require(try await store.dictionaryEntries().first { $0.term == "Priya" })
            #expect(try await store.removedSpellings(term: "Priya").isEmpty)
            _ = try await store.editWord(id: entry.id, term: "Priya", aliases: ["pre"])
            #expect(try await store.removedSpellings(term: "priya") == ["pria"])
            #expect(try await store.removedSpellings(term: "kubectl").isEmpty)
            _ = try await store.clearLearned()
            #expect(try await store.removedSpellings(term: "kubectl") == ["cubecuttle"])
            // Added again, it is not removed any more.
            _ = try await store.editWord(id: entry.id, term: "Priya", aliases: ["Pria"])
            #expect(try await store.removedSpellings(term: "Priya") == ["pre"])
            #expect(try await store.removedSpellings(term: "Nobody").isEmpty)
        }
    }

    /// Snap ignores a learned alias made of common words, so approving one that exists makes it manual.
    @Test func approvingAnExistingCommonSpellingMakesItWork() async throws {
        try await withPersonalStore { store in
            _ = try await store.teach(term: "Priya", alias: "pre")
            #expect(try await store.aliases().map(\.source) == [.learned])
            let word = LocalStore.TaughtWord(term: "Priya", spellings: [.init(text: "pre", isCommon: true)])
            let set = try #require(try await store.teachWords([word]))
            #expect(try await store.aliases().map(\.source) == [.manual])
            try await store.undoChangeSet(set)
            #expect(try await store.aliases().map(\.source) == [.learned])
        }
    }

    @Test func clearLearnedRemovesEveryTaughtSpelling() async throws {
        try await withPersonalStore { store in
            _ = try await store.teachWords([words[0]])
            _ = try await store.clearLearned()
            #expect(try await store.aliases().isEmpty)
            #expect(try await store.dictionaryEntries().map(\.term) == ["Priya"])
        }
    }
}
