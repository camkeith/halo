import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct TagTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func tagID(_ store: LocalStore, path: String) async throws -> String {
        let match = try await store.tags().first { $0.path == path }
        return try #require(match).id
    }

    private func memberships(_ store: LocalStore) async throws -> Int {
        try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM note_tag") ?? 0 }
    }

    @Test func pathRules() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.insertNote(title: "A", body: "a", createdAt: now)
        for path in ["2026", "#2026", "1/2", "", "#", "a//b", "/a", "a/", "a b", "a.b", "a#b", "##a"] {
            await #expect(throws: StoreError.invalidTag) {
                try await store.tagNotes(ids: [note], path: path, at: now)
            }
        }
        #expect(try await store.tags().isEmpty)
        #expect(try await memberships(store) == 0)

        for path in ["y2026", "2026/q1", "a_b-c", "Café"] {
            try await store.tagNotes(ids: [note], path: path, at: now)
        }
        #expect(try await store.tags().map(\.path) == ["2026/q1", "a_b-c", "Café", "y2026"])
    }

    @Test func leadingHashIsStripped() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.insertNote(title: "A", body: "a", createdAt: now)
        try await store.tagNotes(ids: [note], path: "#Project/Halo", at: now)
        #expect(try await store.tags().map(\.path) == ["Project/Halo"])
    }

    @Test func pathsAreUniqueWithoutRegardToCase() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.insertNote(title: "A", body: "a", createdAt: now)
        let second = try await store.insertNote(title: "B", body: "b", createdAt: now)
        try await store.tagNotes(ids: [first], path: "project/halo", at: now)
        try await store.tagNotes(ids: [second], path: "PROJECT/HALO", at: now)
        let tags = try await store.tags()
        #expect(tags.map(\.path) == ["project/halo"])
        #expect(tags.first?.noteCount == 2)
        let id = try #require(tags.first).id
        let rows = try await store.libraryRows(.note)
        #expect(rows.allSatisfy { $0.tagIDs == [id] })
    }

    @Test func renameRewritesDescendantsAndKeepsMemberships() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.insertNote(title: "A", body: "a", createdAt: now)
        let second = try await store.insertNote(title: "B", body: "b", createdAt: now)
        try await store.tagNotes(ids: [first], path: "project", at: now)
        try await store.tagNotes(ids: [second], path: "project/halo", at: now)
        try await store.tagNotes(ids: [second], path: "projects", at: now)
        let project = try await tagID(store, path: "project")
        let halo = try await tagID(store, path: "project/halo")

        try await store.renameTag(id: project, path: "work", at: now)

        let tags = try await store.tags()
        #expect(tags.map(\.path) == ["projects", "work", "work/halo"])
        #expect(tags.first { $0.id == project }?.path == "work")
        #expect(tags.first { $0.id == halo }?.path == "work/halo")
        let rows = try await store.libraryRows(.note)
        #expect(rows.first { $0.id == first }?.tagIDs == [project])
        #expect(rows.first { $0.id == second }?.tagIDs.contains(halo) == true)
        #expect(tags.allSatisfy { $0.noteCount == 1 })
    }

    @Test func renameMatchesDescendantsLiterally() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.insertNote(title: "A", body: "a", createdAt: now)
        try await store.tagNotes(ids: [note], path: "a_b", at: now)
        try await store.tagNotes(ids: [note], path: "a_b/x", at: now)
        try await store.tagNotes(ids: [note], path: "axb/x", at: now)
        let ab = try await tagID(store, path: "a_b")

        try await store.renameTag(id: ab, path: "c", at: now)

        #expect(try await store.tags().map(\.path) == ["axb/x", "c", "c/x"])
    }

    @Test func renameOntoAnExistingPathThrowsAndWritesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.insertNote(title: "A", body: "a", createdAt: now)
        try await store.tagNotes(ids: [note], path: "project", at: now)
        try await store.tagNotes(ids: [note], path: "project/halo", at: now)
        try await store.tagNotes(ids: [note], path: "work/halo", at: now)
        try await store.tagNotes(ids: [note], path: "review", at: now)
        let project = try await tagID(store, path: "project")
        let review = try await tagID(store, path: "review")

        await #expect(throws: StoreError.tagExists) {
            try await store.renameTag(id: review, path: "PROJECT", at: now)
        }
        // The parent's new path is free, but its descendant's new path is taken.
        await #expect(throws: StoreError.tagExists) {
            try await store.renameTag(id: project, path: "work", at: now)
        }
        await #expect(throws: StoreError.invalidTag) {
            try await store.renameTag(id: project, path: "2026", at: now)
        }
        #expect(try await store.tags().map(\.path) == ["project", "project/halo", "review", "work/halo"])

        try await store.renameTag(id: project, path: "Project", at: now)
        #expect(try await store.tags().map(\.path) == ["Project", "Project/halo", "review", "work/halo"])
    }

    @Test func fortyEightNotesTaggedAtOnce() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        var notes: [String] = []
        for index in 0..<48 {
            notes.append(try await store.insertNote(title: "N\(index)", body: "n", createdAt: now))
        }
        try await store.tagNotes(ids: notes + [notes[0]], path: "review", at: now)
        #expect(try await store.tags().first?.noteCount == 48)
        #expect(try await memberships(store) == 48)

        let review = try await tagID(store, path: "review")
        try await store.untagNotes(ids: Array(notes.prefix(10)), tagID: review, at: now)
        #expect(try await store.tags().first?.noteCount == 38)
    }

    @Test func countsExcludeTrashedNotes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let notes = [
            try await store.insertNote(title: "A", body: "a", createdAt: now),
            try await store.insertNote(title: "B", body: "b", createdAt: now),
            try await store.insertNote(title: "C", body: "c", createdAt: now),
        ]
        try await store.tagNotes(ids: notes, path: "review", at: now)
        #expect(try await store.tags().first?.noteCount == 3)
        try await store.trashNote(id: notes[0], at: now)
        #expect(try await store.tags().first?.noteCount == 2)
        #expect(try await memberships(store) == 3)
    }

    @Test func deleteRemovesEveryMembership() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.insertNote(title: "A", body: "a", createdAt: now)
        let second = try await store.insertNote(title: "B", body: "b", createdAt: now)
        try await store.tagNotes(ids: [first, second], path: "review", at: now)
        try await store.tagNotes(ids: [first], path: "review/later", at: now)
        try await store.trashNote(id: second, at: now)
        let review = try await tagID(store, path: "review")

        try await store.deleteTag(id: review, at: now)

        #expect(try await store.tags().map(\.path) == ["review/later"])
        let remaining = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM note_tag WHERE tag_id = ?", arguments: [review]) ?? 0
        }
        #expect(remaining == 0)
        #expect(try await memberships(store) == 1)
        await #expect(throws: StoreError.invalidTag) {
            try await store.deleteTag(id: review, at: now)
        }
    }

    @Test func unknownTargetsThrow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.insertNote(title: "A", body: "a", createdAt: now)
        await #expect(throws: StoreError.invalidJournal) {
            try await store.tagNotes(ids: [note, "missing"], path: "review", at: now)
        }
        await #expect(throws: StoreError.invalidJournal) {
            try await store.tagNotes(ids: [], path: "review", at: now)
        }
        #expect(try await store.tags().isEmpty)
        await #expect(throws: StoreError.invalidTag) {
            try await store.untagNotes(ids: [note], tagID: "missing", at: now)
        }
        await #expect(throws: StoreError.invalidTag) {
            try await store.renameTag(id: "missing", path: "work", at: now)
        }
    }
}
