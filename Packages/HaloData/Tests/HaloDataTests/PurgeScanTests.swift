import Foundation
import GRDB
import HaloCore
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

    /// The same scan for a retried dictation with a corrected text and a replacement log: every copy goes with the
    /// delete, including `dictation_replacement`, the previous transcript and its log (v6) and the rebuilt
    /// `dictation_fts`.
    @Test func purgedDictationTokenIsAbsentFromTablesAndPages() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let tables = Set(try await applicationTables(store))
        for table in [
            "dictation_replacement", "dictation_previous_replacement", "dictionary_entry", "dictionary_alias",
            "vocabulary_tombstone", "learn_candidate", "snippet",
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
        try await store.retryDictation(id: key, fields: textFields("retried words"))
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

extension PurgeScanTests {
    /// Spec "Purge leaves no content": a renamed, labelled, trashed meeting purged at 30 days leaves no current or
    /// old title, speaker label or transcript text in any column or decrypted page; tombstones with null values stay.
    @Test func aPurgedMeetingLeavesNoContent() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let oldTitle = purgeToken()
        let newTitle = purgeToken()
        let label = purgeToken()
        let spoken = purgeToken()
        let live = purgeToken()
        let start = try meetingDate("2026-04-01T09:00:00Z")
        let id = try await finishedMeeting(store, at: start, title: oldTitle, state: .processing)
        try await store.insertLiveSegments(
            meetingID: id, track: .me, segments: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: live)],
            onSpeakers: false)
        try await store.replaceSegments(
            meetingID: id, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: spoken)],
            engine: "parakeetUltra", ms: 10)
        try await store.setMeetingState(id: id, .done)
        _ = try await store.renameMeeting(id: id, title: newTitle, at: start)
        _ = try await store.renameOthersSpeaker(id: id, label: label, at: start)
        let tokens = [oldTitle, newTitle, label, spoken, live]
        let pagesBefore = try await decryptedPages(store)
        for token in tokens {
            #expect(contains(Data(token.utf8), in: pagesBefore), "\(token)")
        }

        try await store.trashMeeting(id: id, at: start)
        try await store.runRetention(at: start.addingTimeInterval(30 * 86_400))
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.meeting(id: id) == nil)
        let pages = try await decryptedPages(reopened)
        for token in tokens {
            #expect(try await textHit(reopened, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: pages), "\(token)")
        }
        let journal = try await reopened.withDatabase { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT change_field.before_value, change_field.after_value, change_set.undo_state
                    FROM change_field JOIN change_set ON change_set.id = change_field.change_set_id
                    WHERE change_field.object_kind = 'meeting' AND change_field.object_id = ?
                    """,
                arguments: [id]
            ).map { row -> [String?] in [row["before_value"], row["after_value"], row["undo_state"]] }
        }
        #expect(journal.count == 3)
        #expect(journal.allSatisfy { $0[0] == nil && $0[1] == nil && $0[2] == "tombstone" })
    }
}

extension PurgeScanTests {
    /// Deleting or forgetting a source removes its passages and the bytes of its vectors from every page.
    @Test(arguments: ["note", "imported", "meeting", "dictation"])
    func aDeletedSourceLeavesNoPassageOrVector(kind: String) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await store.setNoteIndexer(FakeNoteIndexer())
        try await store.open()
        let token = purgeToken()
        let when = try at("2026-11-01T00:00:00Z")
        // A neighbour of each kind's table must stay searchable.
        let kept = try await store.insertDictation(
            rawText: "The boiler is old.", cleanedText: nil, bundleID: nil, createdAt: when)
        let id: String
        switch kind {
        case "note": id = try await store.createNote(title: "Plan", body: "\(token) roof", at: when)
        case "imported":
            id = "doc"
            try await store.beginVaultImport(sourceID: "batch", at: when)
            try await store.importVaultNote(
                VaultImportNote(
                    sourceID: "batch", entryID: id, noteID: id, title: "Plan", body: "\(token) roof", folders: [],
                    clipping: false, occurrences: []), at: when)
        case "meeting":
            id = try await finishedMeeting(store, at: when, state: .processing)
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "\(token) roof")], engine: "parakeetUltra",
                ms: 10)
            try await store.setMeetingState(id: id, .done)
        default:
            id = try await store.insertDictation(
                rawText: "\(token) roof", cleanedText: nil, bundleID: nil, createdAt: when)
        }
        let embedder = FakePassageEmbedder()
        try await indexEverything(store, embedder)
        let vectors = try await store.withDatabase { db in
            try Data.fetchAll(
                db,
                sql: """
                    SELECT embedding FROM semantic_passage
                    WHERE chunk_id IN (SELECT id FROM retrieval_chunk WHERE source_id = ?1) OR dictation_id = ?1
                    """, arguments: [id])
        }
        let vector = try #require(vectors.first)
        #expect(contains(vector, in: try await decryptedPages(store)))

        switch kind {
        case "note": try await store.deleteNoteNow(id: id)
        case "imported":
            let preview = try #require(try await store.vaultForgetPreview(sourceID: "batch"))
            _ = try await store.forgetVaultSource(confirming: preview)
        case "meeting": try await store.deleteMeetingNow(id: id)
        default: try await store.deleteDictation(id: id)
        }
        #expect(try await tokensRemain(store, [token]) == false)
        let pages = try await decryptedPages(store)
        for vector in vectors { #expect(!contains(vector, in: pages)) }
        let left = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT dictation_id FROM semantic_passage")
        }
        #expect(left == [kept])
        await store.close()
    }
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
