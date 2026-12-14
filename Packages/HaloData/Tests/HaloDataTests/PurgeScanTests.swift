import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct PurgeScanTests {
    /// Commit the purge, truncate the WAL, then read every application text column and every decrypted page.
    /// `sqlite_dbpage` uses the pager, so the walk includes freelist pages. A tombstone may remain.
    @Test func purgedTokenIsAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let secure = try await store.withDatabase { db in
            try Int.fetchOne(db, sql: "PRAGMA secure_delete")
        }
        #expect(secure == 1)
        let token = purgeToken()
        let note = try await store.insertNote(title: nil, body: token, createdAt: Date())
        #expect(try await store.noteBody(id: note) == token)
        #expect(try await textHit(store, token: token) == "note.body")
        let needle = Data(token.utf8)
        #expect(contains(needle, in: try await decryptedPages(store)))

        try await store.deleteNoteNow(id: note)
        let counts = try await store.walTruncateCounts()
        #expect(counts.walFrameCount == 0)
        #expect(counts.checkpointedFrameCount == 0)

        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.noteBody(id: note) == nil)
        #expect(try await textHit(reopened, token: token) == nil)
        let coverage = try await pageCoverage(reopened)
        #expect(coverage.walked == coverage.pages)
        #expect(coverage.pages > 0)
        #expect(!contains(needle, in: try await decryptedPages(reopened)))
        let tombstones = try await reopened.withDatabase { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM change_set WHERE undo_state = 'tombstone'") ?? 0
        }
        #expect(tombstones > 0)
    }

    /// The same scan for a dictation with a corrected text and a replacement log: every copy goes with the delete,
    /// including `dictation_replacement` and the rebuilt `dictation_fts`.
    @Test func purgedDictationTokenIsAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let tables = Set(try await applicationTables(store))
        for table in [
            "dictation_replacement", "dictionary_entry", "dictionary_alias", "vocabulary_tombstone",
            "learn_candidate", "snippet",
        ] {
            #expect(tables.contains(table), "the scan walks \(table)")
        }
        let token = purgeToken()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        var fields = textFields("said \(token)")
        fields.replacements = [
            StoredReplacement(original: token, replacement: "Siobhan", occurrence: 0, kind: .alias, source: .dictionary)
        ]
        try await store.finishDictationJournal(id: id, text: fields)
        let key = LocalStore.key(id)
        try await store.setCorrectedText(id: key, text: "corrected \(token)")
        #expect(try await textHit(store, token: token) != nil)

        try await store.deleteDictation(id: key)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await textHit(reopened, token: token) == nil)
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(reopened)))
    }

    @Test func deleteNowOfAFiledAndTaggedNoteLeavesNoTokenAndNoTagRows() async throws {
        try await withStore { store in
            let when = try at("2026-11-01T00:00:00Z")
            let token = purgeToken()
            let note = try await store.insertNote(title: nil, body: token, createdAt: when)
            try await store.createFolder(name: "Clients", parentID: nil, at: when)
            let clients = try #require(try await store.folders().first).id
            try await store.fileNotes(ids: [note], folderID: clients, at: when)
            try await indexTag(store, noteID: note, path: "review")
            try await indexTag(store, noteID: note, path: "project/halo")
            #expect(try await tagRowCount(store, noteID: note) == 2)
            #expect(contains(Data(token.utf8), in: try await decryptedPages(store)))

            try await store.deleteNoteNow(id: note)
            #expect(try await tagRowCount(store, noteID: note) == 0)
            #expect(try await tokensRemain(store, [token]) == false)
        }
    }

    @Test func emptyTrashLeavesNoToken() async throws {
        try await withStore { store in
            let when = try at("2026-11-01T00:00:00Z")
            var tokens: [String] = []
            for _ in 0..<4 {
                let token = purgeToken()
                let note = try await store.insertNote(title: nil, body: token, createdAt: when)
                try await store.trashNote(id: note, at: when)
                tokens.append(token)
            }
            #expect(try await tokensRemain(store, tokens))

            try await store.emptyTrash()
            #expect(try await store.trashRows().isEmpty)
            #expect(try await tokensRemain(store, tokens) == false)
        }
    }

    @Test func expiredFolderNamesLeaveNoToken() async throws {
        try await withStore { store in
            let first = purgeToken()
            let second = purgeToken()
            let when = try at("2026-01-01T00:00:00Z")
            try await store.createFolder(name: first, parentID: nil, at: when)
            let folder = try #require(try await store.folders().first).id
            try await store.renameFolder(id: folder, name: second, at: when)
            try await store.deleteFolder(id: folder, at: when)
            #expect(try await tokensRemain(store, [first, second]))

            try await store.runRetention(at: try at("2026-01-31T00:00:00Z"))
            #expect(try await tokensRemain(store, [first, second]) == false)
        }
    }

    /// Undoing a create deletes the folder, and its name expires like a deleted folder's.
    @Test func undoneFolderCreateNameExpires() async throws {
        try await withStore { store in
            let name = purgeToken()
            let when = try at("2026-01-01T00:00:00Z")
            let created = try await store.createFolder(name: name, parentID: nil, at: when)
            _ = try await store.undoChangeSet(id: created, at: when)
            #expect(try await store.folders().isEmpty)
            #expect(try await tokensRemain(store, [name]))

            try await store.runRetention(at: try at("2026-01-31T00:00:00Z"))
            #expect(try await tokensRemain(store, [name]) == false)
        }
    }

    /// Title, body, alias, property name and value, a link target that only names a ghost, a body tag and an
    /// attachment name each carry their own token. After Delete Now none of them is in any table or decrypted page.
    @Test func purgedIndexNamesAreAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let title = purgeToken()
        let body = purgeToken()
        let alias = purgeToken()
        let propertyName = purgeToken()
        let propertyValue = purgeToken()
        let ghost = purgeToken()
        let tag = purgeToken()
        let attachment = purgeToken()
        let text =
            "---\naliases: \(alias)\n\(propertyName): \(propertyValue)\n---\n\(body) [[\(ghost)]] #\(tag)"
            + " ![[\(attachment).png]]"
        let keep = try await store.createNote(title: "Keep", body: "unrelated", at: Date())
        let note = try await store.createNote(title: title, body: text, at: Date())
        try await store.setPropertyType(name: propertyName, type: .number, at: Date())
        try await store.addAttachment(
            noteID: note, name: "\(attachment).png", contentType: "image/png", data: Data([1, 2, 3]),
            taint: .thirdParty, at: Date())
        for token in [title, body, alias, propertyName, ghost, tag, attachment] {
            #expect(try await textHit(store, token: token) != nil)
        }

        try await store.deleteNoteNow(id: note)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        let pages = try await decryptedPages(reopened)
        for token in [title, body, alias, propertyName, propertyValue, ghost, tag, attachment] {
            #expect(try await textHit(reopened, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: pages))
        }
        #expect(try await reopened.noteBody(id: keep) == "unrelated")
    }

    @Test func purgedNamesDoNotLinger() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let note = try await store.createNote(title: "Pay", body: "---\nsalary_bob: 1\n---\n", at: Date())
        #expect(try await store.propertyTypes().map(\.nameKey) == ["salary_bob"])
        try await store.deleteNoteNow(id: note)
        let named = try await store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT COUNT(*) FROM property_type WHERE name_key = 'salary_bob' OR name = 'salary_bob')
                      + (SELECT COUNT(*) FROM note_property WHERE name_key = 'salary_bob')
                    """) ?? -1
        }
        #expect(named == 0)
    }
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func at(_ text: String) throws -> Date {
    try #require(StoreTime.date(from: text))
}

private func tagRowCount(_ store: LocalStore, noteID: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_tag WHERE note_id = ?", arguments: [noteID]) ?? 0
    }
}

/// True when any token is in an application text column or a decrypted page. Truncates the WAL first.
private func tokensRemain(_ store: LocalStore, _ tokens: [String]) async throws -> Bool {
    let counts = try await store.walTruncateCounts()
    #expect(counts.walFrameCount == 0)
    let pages = try await decryptedPages(store)
    for token in tokens {
        if try await textHit(store, token: token) != nil { return true }
        if contains(Data(token.utf8), in: pages) { return true }
    }
    return false
}

/// Every application table the scan reads, from `sqlite_master`.
private func applicationTables(_ store: LocalStore) async throws -> [String] {
    try await store.withDatabase { db in
        try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
    }
}

private func purgeToken() -> String {
    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return "halopurge\(hex.prefix(16))"
}

/// First `table.column` whose text contains `token`, or nil. Tables come from `sqlite_master`, skipping `sqlite_*`.
private func textHit(_ store: LocalStore, token: String) async throws -> String? {
    try await store.withDatabase { db in
        let tables = try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                ORDER BY name
                """
        )
        for table in tables {
            let info = try Row.fetchAll(db, sql: "PRAGMA table_info(\(quote(table)))")
            for column in info {
                let name: String = column["name"]
                let declared: String = column["type"]
                guard isText(declared) else { continue }
                // CAST keeps an integer stored in an untyped column from failing the text read.
                let rows = try Row.fetchAll(
                    db, sql: "SELECT CAST(\(quote(name)) AS TEXT) AS value FROM \(quote(table))")
                for row in rows {
                    let stored: (any DatabaseValueConvertible)? = row["value"]
                    if let value = stored as? String, value.contains(token) { return "\(table).\(name)" }
                }
            }
        }
        return nil
    }
}

private func pageCoverage(_ store: LocalStore) async throws -> (pages: Int, walked: Int) {
    try await store.withDatabase { db in
        let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
        let walked =
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_dbpage WHERE schema = 'main'") ?? 0
        return (pages, walked)
    }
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
