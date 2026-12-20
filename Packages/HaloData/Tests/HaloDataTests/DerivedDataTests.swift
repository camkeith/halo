import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct DerivedDataTests {
    @Test func registeredHandlerSeesThePurge() async throws {
        try await withStore { store in
            let token = uniqueToken("haloderived")
            let handler = RecordingHandler()
            await store.registerDerivedData(handler)
            let note = try await store.insertNote(title: nil, body: token, createdAt: Date())
            try await store.deleteNoteNow(id: note)
            #expect(handler.calls() == [RecordedCall(event: .purge, noteID: note)])
            #expect(try await store.noteBody(id: note) == nil)
            #expect(try await journalTextContains(store, token: token) == false)
            #expect(try await sectionBlobsContain(store, token: token) == false)
        }
    }

    @Test func throwingHandlerLeavesTheBodyReadable() async throws {
        try await withStore { store in
            let body = "still here"
            let note = try await store.insertNote(title: nil, body: body, createdAt: Date())
            let versions = try await versionCount(store, noteID: note)
            await store.registerDerivedData(ThrowingHandler())
            await #expect(throws: StoreError.invalidJournal) {
                try await store.deleteNoteNow(id: note)
            }
            #expect(try await store.noteBody(id: note) == body)
            #expect(try await versionCount(store, noteID: note) == versions)
            let state = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set ORDER BY seq DESC LIMIT 1")
            }
            #expect(state == "available")
        }
    }

    @Test func removeHistoryDropsTheOlderTokenAndUndoSkips() async throws {
        try await withStore { store in
            let older = uniqueToken("haloolder")
            let current = uniqueToken("halolive")
            #expect(current.contains(older) == false)
            let created = try at("2026-05-01T00:00:00Z")
            let edited = try at("2026-05-01T00:00:01Z")
            let note = try await store.insertNote(title: nil, body: older, createdAt: created)
            let edit = try await store.commitNote(
                id: note, title: nil, body: current, author: .owner, at: edited)
            let handler = RecordingHandler()
            await store.registerDerivedData(handler)
            let sets = try await changeSetCount(store)
            try await store.removeNoteHistory(id: note)
            #expect(handler.calls() == [RecordedCall(event: .removeHistory, noteID: note)])
            #expect(try await store.noteBody(id: note) == current)
            #expect(try await versionBodies(store, noteID: note) == [current])
            #expect(try await sectionBlobsContain(store, token: older) == false)
            #expect(try await store.search(.note, query: current) == [note])
            #expect(try await store.search(.note, query: older).isEmpty)
            let state = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [edit])
            }
            #expect(state == "tombstone")
            let result = try await store.undoChangeSet(id: edit, at: try at("2026-05-01T00:00:02Z"))
            #expect(result.state == .tombstone)
            #expect(result.recordedChangeSetID == nil)
            #expect(try await changeSetCount(store) == sets)
            #expect(try await store.noteBody(id: note) == current)
            #expect(!contains(Data(older.utf8), in: try await decryptedPages(store)))
        }
    }

    /// A dictation's derived rows (its recording, its replacement logs and its full-text entry) go with its delete and
    /// with the retention sweep. The personalization tables hold library data, not a dictation's copy, and stay.
    @Test func dictationDerivedRowsGoWithTheDictation() async throws {
        try await withStore { store in
            let derived = ["recording", "dictation_replacement", "dictation_previous_replacement"]
            let library = [
                "dictionary_entry", "dictionary_alias", "vocabulary_tombstone", "learn_candidate", "snippet",
            ]
            _ = try await store.addWord(term: "Szaphir", aliases: ["Safeer"])
            let kept = try await counts(store, library)
            let token = uniqueToken("haloreplaced")
            let deleted = try await replacedDictation(store, token: token, at: Date())
            let created = try at("2026-01-01T00:00:00Z")
            let expired = try await replacedDictation(store, token: token, at: created)
            // A retry keeps the replaced log as the previous one (v6).
            for id in [deleted, expired] {
                var again = textFields("Szaphir again \(token)")
                again.replacements = [
                    StoredReplacement(
                        original: "Safeer", replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary)
                ]
                try await store.retryDictation(id: id, fields: again)
            }
            #expect(try await counts(store, derived) == [2, 2, 2])
            #expect(try await store.search(.dictation, query: token).count == 2)

            try await store.deleteDictation(id: deleted)
            try await store.runRetention(at: created.addingTimeInterval(31 * 86_400))
            #expect(try await store.dictation(id: expired) == nil)
            #expect(try await counts(store, derived) == [0, 0, 0])
            #expect(try await store.search(.dictation, query: token).isEmpty)
            #expect(try await counts(store, library) == kept)
        }
    }
}

/// A finished dictation with audio and one replacement whose original words are `token`.
private func replacedDictation(_ store: LocalStore, token: String, at date: Date) async throws -> String {
    let id = UUID()
    try await beginJournal(store, id: id, at: date)
    try await appendInChunks(store, id: id, samples: sineSamples(16_000))
    var fields = textFields("Szaphir \(token)")
    fields.replacements = [
        StoredReplacement(original: "Safeer", replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary)
    ]
    try await store.finishDictationJournal(id: id, text: fields)
    return LocalStore.key(id)
}

private func counts(_ store: LocalStore, _ tables: [String]) async throws -> [Int] {
    try await store.withDatabase { db in
        try tables.map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
    }
}

private final class RecordingHandler: DerivedDataHandler, @unchecked Sendable {
    let kind = "recording"
    private let lock = NSLock()
    private var recorded: [RecordedCall] = []

    func apply(event: DerivedDataEvent, noteID: String, db _: Database) {
        lock.lock()
        recorded.append(RecordedCall(event: event, noteID: noteID))
        lock.unlock()
    }

    func calls() -> [RecordedCall] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private struct RecordedCall: Equatable {
    var event: DerivedDataEvent
    var noteID: String
}

private struct ThrowingHandler: DerivedDataHandler {
    let kind = "throwing"

    func apply(event _: DerivedDataEvent, noteID _: String, db _: Database) throws {
        throw StoreError.invalidJournal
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

private func versionCount(_ store: LocalStore, noteID: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_version WHERE note_id = ?", arguments: [noteID]) ?? 0
    }
}

private func versionBodies(_ store: LocalStore, noteID: String) async throws -> [String] {
    let ids = try await store.withDatabase { db in
        try String.fetchAll(
            db,
            sql: "SELECT id FROM note_version WHERE note_id = ? ORDER BY created_at, id",
            arguments: [noteID]
        )
    }
    var bodies: [String] = []
    for id in ids {
        bodies.append(try await store.noteVersionBody(id: id))
    }
    return bodies
}

private func changeSetCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
    }
}

private func journalTextContains(_ store: LocalStore, token: String) async throws -> Bool {
    let tables = ["change_set", "change_field", "note", "note_version", "note_version_section", "section_seen"]
    return try await store.withDatabase { db in
        for table in tables {
            let info = try Row.fetchAll(db, sql: "PRAGMA table_info(\(quote(table)))")
            for column in info {
                let name: String = column["name"]
                let declared: String = column["type"]
                guard isText(declared) else { continue }
                let rows = try Row.fetchAll(db, sql: "SELECT \(quote(name)) AS value FROM \(quote(table))")
                for row in rows {
                    let value: String? = row["value"]
                    if let value, value.contains(token) { return true }
                }
            }
        }
        return false
    }
}

private func sectionBlobsContain(_ store: LocalStore, token: String) async throws -> Bool {
    let blobs = try await store.withDatabase { db in
        try Data.fetchAll(db, sql: "SELECT compressed FROM section_blob")
    }
    let needle = Data(token.utf8)
    return blobs.contains { $0.range(of: needle) != nil }
}

private func quote(_ identifier: String) -> String {
    "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

private func isText(_ declared: String) -> Bool {
    let type = declared.uppercased()
    if type.isEmpty { return true }
    if type.contains("INT") || type.contains("REAL") || type.contains("FLOA") || type.contains("DOUB")
        || type.contains("BLOB") || type.contains("NUM")
    {
        return false
    }
    return true
}
