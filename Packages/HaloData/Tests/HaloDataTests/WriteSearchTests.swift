import Foundation
import Testing

@testable import HaloData

@Suite struct WriteSearchTests {
    @Test func searchFindsEachKindAndRejectsAQuote() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let token = "halosearch\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let dictation = try await store.insertDictation(
            rawText: "hello \(token)", cleanedText: nil, bundleID: "example.app", createdAt: Date())
        let meeting = try await store.insertMeeting(title: "weekly \(token)", createdAt: Date())
        let note = try await store.insertNote(title: "note", body: "body \(token)", createdAt: Date())
        #expect(try await store.search(.dictation, query: token) == [dictation])
        #expect(try await store.search(.meeting, query: token) == [meeting])
        #expect(try await store.search(.note, query: token) == [note])
        await #expect(throws: StoreError.invalidQuery) {
            try await store.search(.dictation, query: "\"")
        }
        #expect(try await store.search(.dictation, query: token) == [dictation])
    }

    @Test func deleteDropsTheFtsRow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let token = "halofts\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let dictation = try await store.insertDictation(
            rawText: token, cleanedText: nil, bundleID: nil, createdAt: Date())
        let meeting = try await store.insertMeeting(title: token, createdAt: Date())
        let note = try await store.insertNote(title: token, body: "body", createdAt: Date())
        #expect(try await ftsCount(store, table: "dictation_fts", token: token) == 1)
        #expect(try await ftsCount(store, table: "meeting_fts", token: token) == 1)
        #expect(try await ftsCount(store, table: "note_fts", token: token) == 1)
        try await store.deleteDictation(id: dictation)
        try await store.withWrite { db in
            try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [meeting])
            try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [note])
        }
        #expect(try await ftsCount(store, table: "dictation_fts", token: token) == 0)
        #expect(try await ftsCount(store, table: "meeting_fts", token: token) == 0)
        #expect(try await ftsCount(store, table: "note_fts", token: token) == 0)
    }
}

private func ftsCount(_ store: LocalStore, table: String, token: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE \(table) MATCH ?", arguments: [token]) ?? 0
    }
}
