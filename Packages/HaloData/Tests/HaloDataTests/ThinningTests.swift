import Foundation
import Testing

@testable import HaloData

@Suite struct ThinningTests {
    @Test func youngPairBothStay() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: nil, body: "", createdAt: at("2026-06-15T11:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "young-b\n", author: .owner, at: at("2026-06-15T11:30:00Z"))
            _ = try await store.thinHistory(at: at("2026-06-15T12:00:00Z"), capBytes: nil)
            #expect(try await versionTimes(store, noteID: note) == ["2026-06-15T11:00:00Z", "2026-06-15T11:30:00Z"])
        }
    }

    @Test func oneHourKeepsItsLastVersion() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: nil, body: "", createdAt: at("2026-03-01T10:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "hour-b\n", author: .owner, at: at("2026-03-01T10:20:00Z"))
            let last = try await store.commitNote(
                id: note, title: nil, body: "hour-c\n", author: .owner, at: at("2026-03-01T10:40:00Z"))
            _ = try await store.thinHistory(at: at("2026-03-02T10:40:01Z"), capBytes: nil)
            #expect(try await versionTimes(store, noteID: note) == ["2026-03-01T10:40:00Z"])
            let undone = try await store.undoChangeSet(id: last, at: at("2026-03-02T10:40:02Z"))
            #expect(undone.state == .expired)
            #expect(undone.recordedChangeSetID == nil)
            #expect(try await store.noteBody(id: note) == "hour-c\n")
        }
    }

    @Test func oneDayKeepsItsLastVersion() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "", createdAt: at("2026-01-15T10:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "day-b\n", author: .owner, at: at("2026-01-15T18:00:00Z"))
            _ = try await store.thinHistory(at: at("2026-02-15T00:00:00Z"), capBytes: nil)
            #expect(try await versionTimes(store, noteID: note) == ["2026-01-15T18:00:00Z"])
            #expect(try await store.noteBody(id: note) == "day-b\n")
        }
    }

    @Test func agentPinKeepsTheVersionInsideTwelveMonths() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "alpha\n", createdAt: at("2026-01-15T11:00:00Z"))
            let agent = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\n", author: .agent, at: at("2026-01-15T12:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\ngamma\n", author: .owner,
                at: at("2026-01-15T18:00:00Z"))
            _ = try await store.thinHistory(at: at("2026-02-24T00:00:00Z"), capBytes: nil)
            let times = try await versionTimes(store, noteID: note)
            #expect(times.contains("2026-01-15T12:00:00Z"))
            #expect(times.contains("2026-01-15T18:00:00Z"))
            let undone = try await store.undoChangeSet(id: agent, at: at("2026-02-24T00:00:01Z"))
            #expect(undone.state == .undone)
            #expect(try await store.noteBody(id: note) == "alpha\ngamma\n")
        }
    }

    @Test func agentPinExpiresAtTwelveMonths() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "alpha\n", createdAt: at("2026-01-15T11:00:00Z"))
            let agent = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\n", author: .agent, at: at("2026-01-15T12:00:00Z"))
            _ = try await store.commitNote(
                id: note, title: nil, body: "alpha\nbeta\ngamma\n", author: .owner,
                at: at("2026-01-15T18:00:00Z"))
            _ = try await store.thinHistory(at: at("2027-01-15T12:00:00Z"), capBytes: nil)
            #expect(try await versionTimes(store, noteID: note) == ["2026-01-15T18:00:00Z"])
            #expect(try await undoState(store, id: agent) == "expired")
            let undone = try await store.undoChangeSet(id: agent, at: at("2027-01-15T12:00:01Z"))
            #expect(undone.state == .expired)
            #expect(undone.recordedChangeSetID == nil)
            #expect(try await store.noteBody(id: note) == "alpha\nbeta\ngamma\n")
        }
    }

    @Test func reopenAppliesTheHorizon() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let raw = StoreTime.string(from: Date().addingTimeInterval(-2 * 86_400))
        let hour = String(raw.prefix(13))
        let early = try #require(StoreTime.date(from: hour + ":00:00Z"))
        let later = try #require(StoreTime.date(from: hour + ":20:00Z"))
        let note = try await store.insertNote(title: nil, body: "", createdAt: early)
        _ = try await store.commitNote(id: note, title: nil, body: "kept\n", author: .owner, at: later)
        await store.close()
        let again = fixture.store()
        try await again.open()
        #expect(try await versionTimes(again, noteID: note) == [StoreTime.string(from: later)])
        #expect(try await again.noteBody(id: note) == "kept\n")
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

private func versionTimes(_ store: LocalStore, noteID: String) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: "SELECT created_at FROM note_version WHERE note_id = ? ORDER BY created_at, id",
            arguments: [noteID]
        )
    }
}

private func undoState(_ store: LocalStore, id: String) async throws -> String {
    try await store.withDatabase { db in
        guard
            let state = try String.fetchOne(
                db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [id])
        else { throw StoreError.invalidJournal }
        return state
    }
}
