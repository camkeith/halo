import Foundation
import GRDB
import Testing

@testable import HaloData

/// add-notes-editor D16 at the store level: one daily note per date whatever its title, and templates that are
/// journaled notes left out of the library's rows and search.
@Suite struct DailyTemplateStoreTests {
    /// notes-daily "Format changed later": the date, not the title, finds today's note.
    @Test func theDailyNoteIsFoundByDateAfterItsTitleChanges() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-07T09:00:00Z")
            let today = try await store.createNote(title: "2026-12-07", dailyDate: "2026-12-07", at: when)
            #expect(try await store.dailyNoteID(for: "2026-12-07") == today)

            try await store.commitNote(id: today, title: "Monday 7 December", body: "", author: .owner, at: when)
            #expect(try await store.dailyNoteID(for: "2026-12-07") == today)
            #expect(try await store.dailyNoteID(for: "2026-12-08") == nil)
        }
    }

    @Test func aSecondDailyNoteForTheSameDateThrows() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-07T09:00:00Z")
            try await store.createNote(title: "2026-12-07", dailyDate: "2026-12-07", at: when)
            await #expect(throws: StoreError.dailyNoteExists) {
                try await store.createNote(title: "Another", dailyDate: "2026-12-07", at: when)
            }
            #expect(try await store.noteID(forTitleKey: "another") == nil)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.createNote(title: "Bad", dailyDate: "7 Dec 2026", at: when)
            }
            await #expect(throws: StoreError.invalidJournal) {
                try await store.createNote(title: "Both", dailyDate: "2026-12-09", isTemplate: true, at: when)
            }
        }
    }

    @Test func aTrashedDailyNoteGivesUpItsDate() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-07T09:00:00Z")
            let old = try await store.createNote(title: "2026-12-07", dailyDate: "2026-12-07", at: when)
            try await store.trashNote(id: old, at: when)
            #expect(try await store.dailyNoteID(for: "2026-12-07") == nil)

            let fresh = try await store.createNote(title: "2026-12-07", dailyDate: "2026-12-07", at: when)
            #expect(try await store.dailyNoteID(for: "2026-12-07") == fresh)
            try await store.restoreNote(id: old, at: when)
            #expect(try await store.dailyNoteID(for: "2026-12-07") == fresh)
            #expect(try await store.libraryRows(.note).first { $0.id == old }?.title == "2026-12-07 2")
        }
    }

    @Test func aTemplateIsLeftOutOfRowsAndSearch() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-07T09:00:00Z")
            let template = try await store.createNote(
                title: "Meeting template", body: "Agenda zebra", isTemplate: true, at: when)
            let note = try await store.createNote(title: "Zebra notes", body: "zebra crossing", at: when)

            #expect(try await store.libraryRows(.note).map(\.id) == [note])
            #expect(try await store.search(.note, query: "zebra") == [note])
            let calendar = Calendar(identifier: .gregorian)
            let results = try await store.searchLibrary(
                SearchQuery.parse("zebra", visibleKinds: [.note]), kinds: [.note], calendar: calendar)
            #expect(results.groups.flatMap(\.hits).map(\.id) == [note])
            #expect(try await store.templates().map(\.id) == [template])
            #expect(try await store.templates().map(\.title) == ["Meeting template"])
        }
    }

    @Test func aTemplateEditIsAVersion() async throws {
        try await withIndexedStore { store, _ in
            let when = try storeInstant("2026-12-07T09:00:00Z")
            let template = try await store.createNote(
                title: "Daily", body: "# {{date}}", isTemplate: true, at: when)
            let before = try await store.noteVersions(id: template).count
            let set = try await store.commitNote(
                id: template, title: "Daily", body: "# {{date}}\n\n## Tasks", author: .owner,
                at: try storeInstant("2026-12-07T09:05:00Z"))
            let versions = try await store.noteVersions(id: template)
            #expect(versions.count == before + 1)
            #expect(versions.first?.changeSetID == set)
            #expect(try await store.templates().map(\.id) == [template])
        }
    }
}
