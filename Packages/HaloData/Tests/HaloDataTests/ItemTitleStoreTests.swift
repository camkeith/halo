import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct ItemTitleStoreTests {
    private static let words = """
        I need to move the dentist appointment from Thursday to the following week, and Cameron said the clinic \
        opens at eight.
        """

    @Test func listsOnlyItemsLongerThanFortyCharactersNewestFirst() async throws {
        try await withStore { store in
            let early = try at("2026-12-01T09:00:00Z")
            let late = try at("2026-12-02T09:00:00Z")
            let short = try await store.insertDictation(
                rawText: "On my way", cleanedText: nil, bundleID: nil, createdAt: early)
            let older = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: early)
            let newer = try await store.insertDictation(
                rawText: "The grey tiles arrive on Monday, so the blue ones go back.", cleanedText: nil,
                bundleID: nil, createdAt: late)
            let items = try await store.itemsNeedingTitles(since: .distantPast, limit: 10)
            #expect(items.map(\.itemID) == [newer, older])
            #expect(!items.map(\.itemID).contains(short))
            #expect(items.first?.source.hasPrefix("The grey tiles") == true)
            #expect(items.allSatisfy { $0.kind == .dictation })
        }
    }

    @Test func sinceAndLimitBoundTheList() async throws {
        try await withStore { store in
            let old = try at("2026-11-01T09:00:00Z")
            let fresh = try at("2026-12-02T09:00:00Z")
            try await store.insertDictation(rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: old)
            let kept = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: fresh)
            let day = try at("2026-12-01T09:00:00Z")
            #expect(try await store.itemsNeedingTitles(since: day, limit: 10).map(\.itemID) == [kept])
            #expect(try await store.itemsNeedingTitles(since: .distantPast, limit: 1).count == 1)
        }
    }

    @Test func anItemWithARowIsNotListedAgain() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            #expect(
                try await store.saveItemTitle(
                    "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen",
                    at: Date()))
            #expect(try await store.itemsNeedingTitles(since: .distantPast, limit: 10).isEmpty)

            let refused = try await store.insertDictation(
                rawText: "The grey tiles arrive on Monday, so the blue ones go back.", cleanedText: nil,
                bundleID: nil, createdAt: Date())
            let other = try #require(try await store.titleSource(kind: .dictation, id: refused))
            try await store.saveItemTitle(
                nil, for: .dictation, id: refused, source: other, model: "qwen", at: Date())
            #expect(try await store.itemsNeedingTitles(since: .distantPast, limit: 10).isEmpty)
            #expect(try await store.writtenTitles(kind: .dictation, ids: [refused]).isEmpty)
        }
    }

    @Test func aTrashedItemHasNoSourceAndIsNotListed() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            _ = try await store.trashDictations(ids: [id], at: Date())
            #expect(try await store.titleSource(kind: .dictation, id: id) == nil)
            #expect(try await store.itemsNeedingTitles(since: .distantPast, limit: 10).isEmpty)
        }
    }

    @Test func aTitleTypedWhileTheModelWroteIsNotOverwritten() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            // The person corrected the words while the request ran: the save reads them again and writes nothing.
            try await store.setCorrectedText(id: id, text: "A different sentence about the clinic on Thursday.")
            #expect(
                try await store.saveItemTitle(
                    "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen",
                    at: Date()) == false)
            #expect(try await store.itemTitleRecord(kind: .dictation, id: id) == nil)
        }
    }

    @Test func aChangeOfTheWordsErasesTheTitle() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            try await store.saveItemTitle(
                "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen", at: Date())
            #expect(try await store.writtenTitles(kind: .dictation, ids: [id])[id] != nil)
            try await store.setCorrectedText(id: id, text: "The clinic opens at eight on Thursday this week.")
            #expect(try await store.itemTitleRecord(kind: .dictation, id: id) == nil)
        }
    }

    @Test func deletingTheItemTakesItsTitleAlong() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            try await store.saveItemTitle(
                "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen", at: Date())
            try await store.deleteDictation(id: id)
            #expect(try await store.itemTitleRecord(kind: .dictation, id: id) == nil)
        }
    }

    @Test func removeReturnsTheTitleAndStopsANewOne() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            try await store.saveItemTitle(
                "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen", at: Date())
            #expect(try await store.removeItemTitle(kind: .dictation, id: id) == "Moving the dentist appointment")
            let row = try #require(try await store.itemTitleRecord(kind: .dictation, id: id))
            #expect(row.removed && row.title == nil)
            #expect(try await store.writtenTitles(kind: .dictation, ids: [id]).isEmpty)
            #expect(try await store.itemsNeedingTitles(since: .distantPast, limit: 10).isEmpty)
            #expect(try await store.removeItemTitle(kind: .dictation, id: id) == nil)
        }
    }

    @Test func undoOfARemovalPutsTheTitleBack() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            try await store.saveItemTitle(
                "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen", at: Date())
            _ = try await store.removeItemTitle(kind: .dictation, id: id)
            #expect(
                try await store.restoreItemTitle(
                    "Moving the dentist appointment", for: .dictation, id: id, source: source))
            #expect(try await store.writtenTitles(kind: .dictation, ids: [id])[id] == "Moving the dentist appointment")
        }
    }

    @Test func undoOfARemovalAfterTheWordsChangedLeavesTheTitleAway() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            try await store.saveItemTitle(
                "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen", at: Date())
            _ = try await store.removeItemTitle(kind: .dictation, id: id)
            try await store.setCorrectedText(id: id, text: "The clinic opens at eight on Thursday this week.")
            #expect(
                try await store.restoreItemTitle(
                    "Moving the dentist appointment", for: .dictation, id: id, source: source) == false)
            #expect(try await store.writtenTitles(kind: .dictation, ids: [id]).isEmpty)
            // The removal survived the change, so no second title is written for the item either.
            let row = try #require(try await store.itemTitleRecord(kind: .dictation, id: id))
            #expect(row.title == nil)
        }
    }

    @Test func turningTheSettingOffDeletesWrittenTitlesAndKeepsRemovals() async throws {
        try await withStore { store in
            let kept = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            let removed = try await store.insertDictation(
                rawText: "The grey tiles arrive on Monday, so the blue ones go back.", cleanedText: nil,
                bundleID: nil, createdAt: Date())
            for id in [kept, removed] {
                let source = try #require(try await store.titleSource(kind: .dictation, id: id))
                try await store.saveItemTitle(
                    "Moving the dentist appointment", for: .dictation, id: id, source: source, model: "qwen",
                    at: Date())
            }
            _ = try await store.removeItemTitle(kind: .dictation, id: removed)
            #expect(try await store.deleteWrittenTitles() == 1)
            #expect(try await store.itemTitleRecord(kind: .dictation, id: kept) == nil)
            #expect(try await store.itemTitleRecord(kind: .dictation, id: removed)?.removed == true)
            #expect(try await store.itemsNeedingTitles(since: .distantPast, limit: 10).map(\.itemID) == [kept])
        }
    }

    @Test func aRemovedRowHoldsNoTitle() async throws {
        try await withStore { store in
            let id = try await store.insertDictation(
                rawText: Self.words, cleanedText: nil, bundleID: nil, createdAt: Date())
            await #expect(throws: DatabaseError.self) {
                try await store.withWrite { db in
                    try db.execute(
                        sql: """
                            INSERT INTO item_title (kind, item_id, title, removed, model_id, created_at)
                            VALUES ('dictation', ?, 'Moving the dentist appointment', 1, 'qwen', '2026-12-21')
                            """, arguments: [id])
                }
            }
        }
    }

    @Test func aDeletedDictationLeavesNoTitleInTheLibraryFile() async throws {
        try await withStore { store in
            let title = "Moving the \(uniqueToken("halotitle")) appointment"
            let id = try await store.insertDictation(
                rawText: "I need to move the \(title.split(separator: " ")[2]) appointment from Thursday to the "
                    + "following week.", cleanedText: nil, bundleID: nil, createdAt: Date())
            let source = try #require(try await store.titleSource(kind: .dictation, id: id))
            try await store.saveItemTitle(
                title, for: .dictation, id: id, source: source, model: "qwen", at: Date())
            #expect(contains(Data(title.utf8), in: try await decryptedPages(store)))
            try await store.deleteDictation(id: id)
            #expect(!contains(Data(title.utf8), in: try await decryptedPages(store)))
        }
    }
}

private func at(_ text: String) throws -> Date {
    try #require(StoreTime.date(from: text))
}

private func uniqueToken(_ prefix: String) -> String {
    prefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}
