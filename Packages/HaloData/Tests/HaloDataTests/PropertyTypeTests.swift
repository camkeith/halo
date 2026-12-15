import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct PropertyTypeTests {
    @Test func firstUseSetsTheType() async throws {
        try await withIndexedStore { store, _ in
            #expect(try await store.propertyTypes().isEmpty)
            _ = try await store.createNote(title: "A", body: "---\ndue: 2026-12-10\n---\n", at: Date())
            #expect(
                try await store.propertyTypes() == [PropertyTypeRow(name: "due", nameKey: "due", type: .date)])
        }
    }

    @Test func laterConflictingValueKeepsTheType() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "A", body: "---\ndue: 2026-12-10\n---\n", at: Date())
            let b = try await store.createNote(title: "B", body: "---\nDue: next week\n---\n", at: Date())
            #expect(try await store.propertyTypes().map(\.type) == [.date])
            #expect(try await store.noteBody(id: b) == "---\nDue: next week\n---\n")
        }
    }

    @Test func setPropertyTypeThenUndo() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "A", body: "---\npriority: 2\n---\n", at: Date())
            #expect(try await store.propertyTypes().map(\.type) == [.number])
            let set = try #require(try await store.setPropertyType(name: "Priority", type: .text, at: Date()))
            #expect(try await store.propertyTypes().map(\.type) == [.text])
            #expect(try await store.setPropertyType(name: "priority", type: .text, at: Date()) == nil)
            #expect(try await store.changeMessage(id: set) == "Changed a property type")
            let undone = try await store.undoChangeSet(id: set, at: Date())
            #expect(undone.state == .undone)
            #expect(undone.keptFields.isEmpty)
            #expect(try await store.propertyTypes().map(\.type) == [.number])
            let again = try await store.undoChangeSet(id: set, at: Date())
            #expect(again.state == .undone)
            #expect(again.recordedChangeSetID == nil)
        }
    }

    @Test func pruneAfterTheLastUseIsRemoved() async throws {
        try await withIndexedStore { store, _ in
            let a = try await store.createNote(title: "A", body: "---\nsalary_bob: 1\n---\n", at: Date())
            let b = try await store.createNote(title: "B", body: "---\nsalary_bob: 2\n---\n", at: Date())
            try await store.setPropertyType(name: "salary_bob", type: .text, at: Date())
            try await store.commitNote(id: a, title: "A", body: "gone", author: .owner, at: Date())
            #expect(try await store.propertyTypes().map(\.nameKey) == ["salary_bob"])
            try await store.commitNote(id: b, title: "B", body: "gone too", author: .owner, at: Date())
            #expect(try await store.propertyTypes().isEmpty)
            let named = try await rowCount(
                store, "SELECT COUNT(*) FROM change_field WHERE object_kind = 'property' AND object_id = ?",
                ["salary_bob"])
            #expect(named == 0)
        }
    }
}
