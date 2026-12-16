import Foundation
import Testing

@testable import HaloData

@Suite struct AsOfTests {
    @Test func betweenTwoVersionsReturnsTheEarlierBody() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "earlier\n", createdAt: at("2026-05-01T00:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "later\n", author: .owner, at: at("2026-05-01T01:00:00Z"))
            let between = try await store.noteText(id: note, asOf: at("2026-05-01T00:30:00Z"))
            #expect(between == "earlier\n")
            #expect(try await store.noteBody(id: note) == "later\n")
            let current = try await currentVersion(store, noteID: note)
            #expect(try await store.noteVersionBody(id: current) == "later\n")
        }
    }

    @Test func beforeTheNoteReturnsNothing() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "earlier\n", createdAt: at("2026-05-01T00:00:00Z"))
            let missing = try await store.noteText(id: note, asOf: at("2026-04-30T23:59:59Z"))
            #expect(missing == nil)
        }
    }

    @Test func trashStillReadsUntilPurge() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "earlier\n", createdAt: at("2026-05-01T00:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "later\n", author: .owner, at: at("2026-05-01T01:00:00Z"))
            try await store.trashNote(id: note, at: at("2026-05-01T02:00:00Z"))
            #expect(try await store.noteText(id: note, asOf: at("2026-05-01T01:00:00Z")) == "later\n")
            try await store.deleteNoteNow(id: note)
            #expect(try await store.noteText(id: note, asOf: at("2026-05-01T01:00:00Z")) == nil)
            #expect(try await store.noteBody(id: note) == nil)
        }
    }
}

private func at(_ text: String) -> Date {
    guard let date = StoreTime.date(from: text) else {
        preconditionFailure("bad instant")
    }
    return date
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func currentVersion(_ store: LocalStore, noteID: String) async throws -> String {
    try await store.withDatabase { db in
        guard
            let id = try String.fetchOne(
                db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [noteID])
        else { throw StoreError.invalidJournal }
        return id
    }
}
