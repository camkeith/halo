import Foundation
import GRDB
import Testing

@testable import HaloData

/// The tag index read by `tags()` (add-library-views D11, add-notes-editor D13): the rows come from note text
/// through the indexer, so these tests tag notes with front matter `tags`. The tag actions are the App's
/// (`NotesCoordinatorTests`), and their index writes are covered by `IndexCoverageTests`.
@Suite struct TagTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func memberships(_ store: LocalStore) async throws -> Int {
        try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM note_tag") ?? 0 }
    }

    @Test func pathRules() async throws {
        try await withIndexedStore { store, _ in
            let invalid = ["2026", "#2026", "1/2", "#", "a//b", "/a", "a/", "a b", "a.b", "a#b", "##a"]
            _ = try await store.createNote(
                title: "A", body: "---\ntags: \(invalid.joined(separator: ", "))\n---\na", at: now)
            #expect(try await store.tags().isEmpty)
            #expect(try await memberships(store) == 0)

            _ = try await store.createNote(
                title: "B", body: "---\ntags: y2026, 2026/q1, a_b-c, Café, #Project/Halo\n---\nb", at: now)
            #expect(try await store.tags().map(\.path) == ["2026/q1", "a_b-c", "Café", "Project/Halo", "y2026"])
        }
    }

    @Test func pathsAreUniqueWithoutRegardToCase() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "A", body: "#project/halo", at: now)
            _ = try await store.createNote(title: "B", body: "#PROJECT/HALO", at: now)
            let tags = try await store.tags()
            #expect(tags.map(\.path) == ["project/halo"])
            #expect(tags.first?.noteCount == 2)
            let id = try #require(tags.first).id
            let rows = try await store.libraryRows(.note)
            #expect(rows.allSatisfy { $0.tagIDs == [id] })
        }
    }

    @Test func fortyEightNotesShareOneTag() async throws {
        try await withIndexedStore { store, _ in
            for index in 0..<48 {
                _ = try await store.createNote(title: "N\(index)", body: "n #review #review", at: now)
            }
            #expect(try await store.tags().first?.noteCount == 48)
            #expect(try await memberships(store) == 48)
        }
    }

    @Test func countsExcludeTrashedNotes() async throws {
        try await withIndexedStore { store, _ in
            var notes: [String] = []
            for title in ["A", "B", "C"] {
                notes.append(try await store.createNote(title: title, body: "#review", at: now))
            }
            #expect(try await store.tags().first?.noteCount == 3)
            try await store.trashNote(id: notes[0], at: now)
            #expect(try await store.tags().first?.noteCount == 2)
            #expect(try await memberships(store) == 3)
        }
    }
}
