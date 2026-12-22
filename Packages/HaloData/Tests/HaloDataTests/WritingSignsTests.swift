import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The stored signs of writing style (add-writing-styles-and-languages D9): codes and a day, gated and forgotten as
/// learned spellings are.
@Suite struct WritingSignsTests {
    private static let keep = StyleSign(trait: .finalPeriod, value: .keep)
    private static let never = StyleSign(trait: .finalPeriod, value: .never)
    private static let lower = StyleSign(trait: .lowercase, value: .on)

    private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
    }

    private func dictation(_ store: LocalStore) async throws -> String {
        let uuid = UUID()
        try await beginJournal(store, id: uuid, at: Date())
        try await store.finishDictationJournal(id: uuid, text: textFields("on my way"))
        return LocalStore.key(uuid)
    }

    /// Every stored row as "kind trait value source", with "-" for a row without a dictation.
    private func rows(_ store: LocalStore) async throws -> [String] {
        try await store.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM writing_sign ORDER BY id").map { row in
                let columns: [String] = [row["kind"], row["trait"], row["value"], row["source"]]
                return columns.joined(separator: " ") + ((row["dictation_id"] as String?) == nil ? " -" : "")
            }
        }
    }

    @Test func aSignKeepsACodeADayAndItsDictation() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
            // 05:00 UTC on the 22nd is still the 21st in California.
            let time = try #require(StoreTime.date(from: "2026-12-22T05:00:00Z"))
            let added = try await store.recordWritingSigns(
                [Self.keep, Self.lower], kind: .workChat, source: .field, from: .dictation(id), at: time,
                calendar: calendar)
            #expect(added == 2)
            #expect(try await rows(store) == ["workChat finalPeriod keep field", "workChat lowercase on field"])
            let expected = [
                RecordedStyleSign(kind: .workChat, trait: .lowercase, value: .on, day: "2026-12-21"),
                RecordedStyleSign(kind: .workChat, trait: .finalPeriod, value: .keep, day: "2026-12-21"),
            ]
            #expect(try await store.writingSigns() == expected)
        }
    }

    /// The day is all Halo keeps of when a sign came (the privacy policy says so): no column holds a time, neither
    /// for a kept dictation nor after it expired or was never kept.
    @Test func noColumnHoldsATime() async throws {
        try await withStore { store in
            let time = try #require(StoreTime.date(from: "2026-12-22T09:09:40Z"))
            let id = try await dictation(store)
            try await store.recordWritingSigns(
                [Self.keep], kind: .email, source: .field, from: .dictation(id), at: time)
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .notKept, at: time)
            let values = try await store.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM writing_sign").flatMap { row in
                    row.map { ($0.0, String.fromDatabaseValue($0.1)) }
                }
            }
            #expect(values.contains { $0.0 == "day" && $0.1 != nil })
            for (column, value) in values where column != "dictation_id" {
                #expect(value?.contains(":") != true, "\(column) holds a time")
            }
        }
    }

    @Test func aLaterSignOfTheSameDictationReplacesItAndIsTheNewest() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .dictation(id))
            try await store.recordWritingSigns([Self.never], kind: .email, source: .correction, from: .dictation(id))
            #expect(try await rows(store) == ["email finalPeriod never correction"])
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .notKept)
            try await store.recordWritingSigns([Self.never], kind: .email, source: .field, from: .dictation(id))
            #expect(try await store.writingSigns().map(\.value) == [.never, .keep])
        }
    }

    @Test func everywhereElseAndNoSignsStoreNothing() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            #expect(
                try await store.recordWritingSigns([Self.keep], kind: .other, source: .field, from: .dictation(id)) == 0
            )
            #expect(try await store.recordWritingSigns([], kind: .email, source: .field, from: .dictation(id)) == 0)
            #expect(try await rows(store).isEmpty)
        }
    }

    @Test func onlyTheNewestTwentyOfAKindAndTraitStay() async throws {
        try await withStore { store in
            let start = Date().addingTimeInterval(-10_000)
            for index in 0..<25 {
                try await store.recordWritingSigns(
                    [index < 5 ? Self.never : Self.keep], kind: .workChat, source: .field, from: .notKept,
                    at: start.addingTimeInterval(Double(index)))
            }
            try await store.recordWritingSigns([Self.lower], kind: .workChat, source: .field, from: .notKept)
            try await store.recordWritingSigns([Self.never], kind: .email, source: .field, from: .notKept)
            let signs = try await store.writingSigns()
            #expect(signs.count { $0.kind == .workChat && $0.trait == .finalPeriod } == LocalStore.writingSignLimit)
            #expect(!signs.contains { $0.kind == .workChat && $0.value == .never })
            #expect(signs.count == LocalStore.writingSignLimit + 2)
        }
    }

    @Test func aDictationInTrashDoesNotCountUntilItIsPutBack() async throws {
        try await withStore { store in
            let id = try await dictation(store)
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .dictation(id))
            _ = try await store.trashDictations(ids: [id], at: Date())
            #expect(try await store.writingSigns().isEmpty)
            #expect(try await rows(store).count == 1)
            _ = try await store.restoreDictations(ids: [id], at: Date())
            #expect(try await store.writingSigns().count == 1)
        }
    }

    /// The dictation taught no spelling, so nothing else reaches `willDelete`'s end for it.
    @Test(arguments: ["delete", "erase all", "empty trash"])
    func deletingTheDictationDeletesItsSigns(_ path: String) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .dictation(id))
            try await store.recordWritingSigns([Self.never], kind: .email, source: .field, from: .notKept)
            switch path {
            case "delete": try await store.deleteDictation(id: id)
            case "erase all": _ = try await store.deleteAllDictations()
            default:
                _ = try await store.trashDictations(ids: [id], at: Date())
                try await store.emptyTrash()
            }
            // The sign of a dictation that was never kept has nothing to go with.
            #expect(try await rows(store) == ["email finalPeriod never field -"])
        }
    }

    @Test(arguments: [false, true])
    func expiryLeavesTheCodeAndTheDayUnlessTheOwnerDeletedIt(_ trashed: Bool) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .dictation(id))
            if trashed { _ = try await store.trashDictations(ids: [id], at: Date()) }
            try await store.write { db in
                try db.execute(
                    sql: "UPDATE dictation SET expires_at = ? WHERE id = ?",
                    arguments: [StoreTime.string(from: Date().addingTimeInterval(-60)), id])
            }
            try await store.runRetention(at: Date())
            #expect(try await store.dictation(id: id) == nil)
            #expect(try await rows(store) == (trashed ? [] : ["email finalPeriod keep field -"]))
            #expect(try await store.writingSigns().count == (trashed ? 0 : 1))
        }
    }

    @Test(arguments: ["trash", "delete"])
    func aDeletedDictationTeachesNothing(_ path: String) async throws {
        try await withStore { store in
            let id = try await dictation(store)
            if path == "trash" {
                _ = try await store.trashDictations(ids: [id], at: Date())
            } else {
                try await store.deleteDictation(id: id)
            }
            #expect(
                try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .dictation(id)) == 0
            )
            #expect(try await rows(store).isEmpty)
        }
    }

    /// A dictation still in the journal has no row yet, and its signs count and go with it.
    @Test func aPendingDictationIsStillASource() async throws {
        try await withStore { store in
            try await store.enableIndependentJournalForTesting()
            let uuid = UUID()
            let id = LocalStore.key(uuid)
            try await beginJournal(store, id: uuid)
            try await store.finishDictationJournal(id: uuid, text: textFields("on my way"))
            try await store.recordWritingSigns([Self.keep], kind: .email, source: .field, from: .dictation(id))
            #expect(try await store.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM dictation") } == 0)
            #expect(try await store.writingSigns().count == 1)
            try await store.setDictationOutcome(id: uuid, .inserted)
            try await store.deleteDictation(id: id)
            #expect(try await rows(store).isEmpty)
        }
    }

    @Test func clearingTakesOneTraitOrTheWholeKind() async throws {
        try await withStore { store in
            for kind in [WritingKind.email, .workChat] {
                try await store.recordWritingSigns(
                    [Self.keep, Self.lower], kind: kind, source: .field, from: .notKept)
            }
            try await store.clearWritingSigns(kind: .email, trait: .finalPeriod)
            #expect(try await store.writingSigns().count { $0.kind == .email } == 1)
            try await store.clearWritingSigns(kind: .email)
            #expect(try await store.writingSigns().allSatisfy { $0.kind == .workChat })
            #expect(try await store.writingSigns().count == 2)
        }
    }

    @Test func undoOfACorrectionTakesOnlyItsSigns() async throws {
        try await withStore { store in
            let first = try await dictation(store)
            let second = try await dictation(store)
            try await store.recordWritingSigns([Self.never], kind: .email, source: .correction, from: .dictation(first))
            try await store.recordWritingSigns([Self.lower], kind: .email, source: .field, from: .dictation(first))
            try await store.recordWritingSigns(
                [Self.never], kind: .email, source: .correction, from: .dictation(second))
            try await store.removeCorrectionSigns(dictationID: first)
            #expect(
                try await rows(store) == ["email lowercase on field", "email finalPeriod never correction"])
        }
    }

    /// The table refuses what it must never hold: another kind, a value of the other trait, or any text at all.
    @Test(arguments: [
        ("other", "finalPeriod", "keep", "field"), ("email", "finalPeriod", "on", "field"),
        ("email", "lowercase", "never", "field"), ("email", "finalPeriod", "on my way", "field"),
        ("email", "finalPeriod", "keep", "Mail"),
    ])
    func theTableHoldsCodesOnly(kind: String, trait: String, value: String, source: String) async throws {
        try await withStore { store in
            await #expect(throws: (any Error).self) {
                try await store.write { db in
                    try db.execute(
                        sql: """
                            INSERT INTO writing_sign (kind, trait, value, source, dictation_id, day)
                            VALUES (?, ?, ?, ?, NULL, '2026-12-21')
                            """,
                        arguments: [kind, trait, value, source])
                }
            }
        }
    }

    @Test func aLibraryFromBeforeTheTableStillDeletesDictations() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v46-meeting-speakers")
        try await store.open()
        let id = try await dictation(store)
        try await store.deleteDictation(id: id)
        #expect(try await store.dictation(id: id) == nil)
        await store.close()
        // The same library then gets the table.
        let upgraded = fixture.store()
        try await upgraded.open()
        #expect(try await upgraded.migrationIdentifiers().contains("v53-writing-signs"))
        #expect(try await upgraded.writingSigns().isEmpty)
    }
}
