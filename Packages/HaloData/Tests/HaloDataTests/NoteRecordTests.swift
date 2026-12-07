import Foundation
import Testing

@testable import HaloData

/// The reads the App's notes coordinator makes before a write (add-notes-editor D6, D13, D15).
@Suite struct NoteRecordTests {
    @Test func recordHoldsTitleBodyVersionAndPlace() async throws {
        try await withIndexedStore { store, _ in
            let now = try storeInstant("2026-12-07T10:00:00Z")
            let id = try await store.createNote(title: "Q1 plan", body: "Goals", dailyDate: "2026-12-07", at: now)
            let record = try #require(try await store.noteRecord(id: id))
            #expect(record.title == "Q1 plan")
            #expect(record.body == "Goals")
            #expect(record.versionID == (try await store.noteVersionID(id: id)))
            #expect(record.dailyDate == "2026-12-07")
            #expect(!record.isTemplate)
            #expect(!record.isTrashed)
            #expect(record.createdAt == now)

            try await store.trashNote(id: id, at: now.addingTimeInterval(1))
            #expect(try await store.noteRecord(id: id)?.isTrashed == true)
            #expect(try await store.noteRecord(id: "missing") == nil)
        }
    }

    @Test func tagPathsAndTaggedNotes() async throws {
        try await withIndexedStore { store, _ in
            let now = try storeInstant("2026-12-07T10:00:00Z")
            let a = try await store.createNote(title: "A", body: "#project/halo and #review", at: now)
            let b = try await store.createNote(title: "B", body: "#project", at: now.addingTimeInterval(1))
            let c = try await store.createNote(title: "C", body: "#projects", at: now.addingTimeInterval(2))
            #expect(try await store.noteTagPaths(id: a) == ["project/halo", "review"])
            #expect(try await store.noteIDs(taggedWith: "project", includingDescendants: false) == [b])
            #expect(try await store.noteIDs(taggedWith: "Project", includingDescendants: true) == [a, b])
            #expect(try await store.noteIDs(taggedWith: "#review", includingDescendants: true) == [a])

            try await store.trashNote(id: b, at: now.addingTimeInterval(3))
            #expect(try await store.noteIDs(taggedWith: "project", includingDescendants: true) == [a])
            #expect(try await store.noteIDs(taggedWith: "projects", includingDescendants: true) == [c])
        }
    }
}
