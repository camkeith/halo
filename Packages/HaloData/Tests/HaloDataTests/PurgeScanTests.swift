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
            "vocabulary_tombstone", "learn_candidate", "snippet", "writing_sign",
        ] {
            #expect(tables.contains(table), "the scan walks \(table)")
        }
        let token = purgeToken()
        let id = UUID()
        try await beginJournal(store, id: id)
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        var fields = textFields("said \(token)")
        fields.replacements = [
            StoredReplacement(original: token, replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary)
        ]
        try await store.finishDictationJournal(id: id, text: fields)
        let key = LocalStore.key(id)
        try await store.setCorrectedText(id: key, text: "corrected \(token)")
        try await store.retryDictation(id: key, fields: textFields("retried words"))
        try await store.recordWritingSigns(
            [StyleSign(trait: .finalPeriod, value: .never)], kind: .email, source: .field, from: .dictation(key))
        #expect(try await textHit(store, token: token) != nil)

        try await store.deleteDictation(id: key)
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await textHit(reopened, token: token) == nil)
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(reopened)))
        // Its style signs go with it, and no page keeps the dictation's id for them.
        #expect(try await reopened.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM writing_sign") } == 0)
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

extension PurgeScanTests {
    /// The vectors go in the erase's own transaction. Refused, the note keeps them and nothing is reported erased. When
    /// only the cleanup after it fails, the erase is reported, and the next retention pass finishes it.
    @Test(arguments: [true, false])
    func anEraseThatStopsAtTheVectorsIsReportedTruthfully(refused: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await store.setNoteIndexer(FakeNoteIndexer())
        try await store.open()
        let token = purgeToken()
        let id = try await store.createNote(title: "Plan", body: "\(token) roof", at: Date())
        let vector = try #require(try await indexedVectors(store).first)
        let reported = EraseReport()
        func erase() async throws { try await store.deleteNoteNow(id: id, onErase: { reported.count += 1 }) }

        if refused {
            try await store.write { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER refuse_delete BEFORE DELETE ON semantic_passage BEGIN
                          SELECT RAISE(ABORT, 'refused');
                        END
                        """)
            }
            await #expect(throws: (any Error).self) { try await erase() }
            #expect(await reported.count == 0)
            #expect(try await tokensRemain(store, [token]))
            #expect(try await passageCount(store) == 1)
            try await store.write { db in try db.execute(sql: "DROP TRIGGER refuse_delete") }
            try await erase()
        } else {
            // An open read in another store keeps the log from being truncated after the erase commits.
            let peer = fixture.store()
            try await peer.open()
            let hold = ReadHold()
            let reading = Task {
                try await peer.read { db in
                    _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note")
                    hold.markEntered()
                    hold.block()
                }
            }
            await hold.waitUntilEntered()
            await #expect(throws: StoreError.checkpointIncomplete) { try await erase() }
            #expect(await reported.count == 1)
            #expect(try await passageCount(store) == 0)
            let log = URL(filePath: fixture.databaseURL.path + "-wal")
            #expect(try Data(contentsOf: log).isEmpty == false)
            hold.unblock()
            try await reading.value
            await peer.close()
            try await store.runRetention(at: Date())
            #expect(try Data(contentsOf: log).isEmpty)
        }
        #expect(await reported.count == 1)
        #expect(try await passageCount(store) == 0)
        #expect(!contains(vector, in: try await decryptedPages(store)))
        await store.close()
    }
}

@MainActor private final class EraseReport {
    var count = 0
    nonisolated init() {}
}

/// Indexes every source by meaning and returns the stored vectors, so that a scan can look for their bytes.
private func indexedVectors(_ store: LocalStore) async throws -> [Data] {
    try await indexEverything(store, FakePassageEmbedder())
    return try await store.withDatabase { try Data.fetchAll($0, sql: "SELECT embedding FROM semantic_passage") }
}

private func passageCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { try Int.fetchOne($0, sql: "SELECT count(*) FROM semantic_passage") ?? 0 }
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
func textHit(_ store: LocalStore, token: String) async throws -> String? {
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

extension PurgeScanTests {
    /// What the dictations of one learned-word path leave behind once they are erased (add-small-requests D2).
    enum LearnedPath: String, CaseIterable, Sendable {
        case correct, promote, add, addThenUndoLast, addAndStar, addTrashedSpelling, calibrate, calibrateKnown,
            importNew
        case importKnown, clear, clearThenLearnAgain, remove, edit
    }

    /// Every path that puts a learned word in the library, undone, and its dictations erased each way: the word and the
    /// heard spellings are in no text column and no decrypted page, except those the owner kept.
    @Test(arguments: LearnedPath.allCases, ["delete", "trash, then empty", "trash, then expire", "erase all"])
    func erasedDictationsLeaveNoLearnedWord(_ path: LearnedPath, _ erasing: String) async throws {
        try await withStore { store in
            let (word, heard, other) = (purgeToken(), purgeToken(), purgeToken())
            let pair = LearnedPair(wrong: heard, right: word)
            let otherPair = LearnedPair(wrong: other, right: word)
            let first = try await heardDictation(store, "ask \(heard)")
            let second = try await heardDictation(store, "ask \(other)")
            var kept: [String] = []
            var undoneLast: String?

            func add() async throws -> String {
                _ = try await store.recordCandidate(wrong: heard, right: word, from: .dictation(first))
                return try await store.addCandidateAsWord(id: try #require(try await store.learnCandidates().first).id)
            }
            func learn(_ pair: LearnedPair, from id: String) async throws -> String {
                try #require(try await store.learn(pairs: [pair], via: .correction, from: .dictation(id)))
            }
            switch path {
            case .correct:
                try await store.undoChangeSet(try await learn(pair, from: first))
            case .promote:
                _ = try await store.recordCandidate(wrong: heard, right: word, from: .dictation(first))
                let learned = try #require(try await store.learnInField(pairs: [pair], from: .dictation(second)))
                try await store.undoChangeSet(learned.changeSetID)
            case .add:
                try await store.undoChangeSet(try await add())
            case .addThenUndoLast:
                undoneLast = try await add()
            case .addAndStar:
                // Changed and changed back, so Undo of the add still removes the word.
                let added = try await add()
                let id = try #require(try await store.dictionaryEntries().first).id
                _ = try await store.setStarred(id: id, starred: true)
                _ = try await store.setStarred(id: id, starred: false)
                try await store.undoChangeSet(added)
            case .addTrashedSpelling:
                // Clear Learned Words takes the spelling of a word the owner added. Undo of the word takes both.
                let added = try await store.addWord(term: word)
                _ = try await learn(pair, from: first)
                _ = try await store.clearLearned()
                try await store.undoChangeSet(added)
            case .calibrate, .calibrateKnown:
                if path == .calibrateKnown { _ = try await learn(pair, from: first) }
                let taught = [LocalStore.TaughtWord(term: word, spellings: [.init(text: other, isCommon: false)])]
                let saved = try #require(try await store.teachWords(taught))
                _ = try await store.undoTeachWords(changeSetID: saved, words: taught)
                // Undo there also tells Halo never to learn the pair again, and Clear Learned Words forgets that.
                #expect(try await textHit(store, token: other) != nil)
                if path == .calibrateKnown {
                    kept = [word, other]
                } else {
                    _ = try await store.clearLearned()
                    try await store.emptyTrash()
                }
            case .importNew, .importKnown:
                if path == .importKnown {
                    _ = try await learn(pair, from: first)
                    kept = [word]  // The file names it.
                }
                let imported = try await store.importWords([.alias(wrong: other, right: word)])
                try await store.undoChangeSet(try #require(imported))
            case .clear:
                _ = try await learn(pair, from: first)
                _ = try await store.clearLearned()
            case .clearThenLearnAgain:
                _ = try await learn(pair, from: first)
                let cleared = try #require(try await store.clearLearned())
                _ = try await learn(otherPair, from: second)
                try await store.undoChangeSet(cleared)
                kept = [word]  // Undo asked for it.
            case .remove:
                _ = try await learn(pair, from: first)
                _ = try await store.removeWords(ids: try await store.dictionaryEntries().map(\.id))
            case .edit:
                _ = try await learn(pair, from: first)
                let id = try #require(try await store.dictionaryEntries().first).id
                _ = try await store.editWord(id: id, term: word, aliases: [])
                kept = [word]
            }
            #expect(try await tokensRemain(store, [heard]))
            let vectors = try await indexedVectors(store)
            #expect(vectors.count == 2)

            try await erase([first, second], in: store, by: erasing)
            if let undoneLast { try await store.undoChangeSet(undoneLast) }
            _ = try await store.walTruncateCounts()
            let pages = try await decryptedPages(store)
            #expect(try await passageCount(store) == 0)
            for vector in vectors { #expect(!contains(vector, in: pages)) }
            for (name, token) in [("word", word), ("heard", heard), ("other", other)] {
                let hit = try await textHit(store, token: token)
                if kept.contains(token) {
                    #expect(hit != nil, "\(name)")
                } else {
                    #expect(hit == nil, "\(name)")
                    #expect(!contains(Data(token.utf8), in: pages), "\(name)")
                }
            }
        }
    }

    enum NameReview: CaseIterable, Sendable { case offered, dismissed, answered, answerUndone, linked }
    enum SourceErasing: CaseIterable, Sendable { case deleteNow, deleteFromTrash, emptyTrash, thirtyDays }

    /// Halo found names in a note and a meeting, and the owner reviewed them. Erasing both leaves none of the words,
    /// no answer and no code for a name, in any text column or decrypted page (add-knowledge-graph D17).
    @Test(arguments: NameReview.allCases, SourceErasing.allCases)
    func erasedSourcesLeaveNoFoundName(_ review: NameReview, _ erasing: SourceErasing) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let (found, shared, said) = (purgeToken(), purgeToken(), purgeToken())
        var owners: [GraphOwnerIdentity] = []
        for name in ["Jon Rivera", "Cameron Park"] {
            owners.append(try await store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity)
        }
        // One owner's alias links at once. Two owners' alias is a question for the Inbox.
        var aliases: [String] = []
        for owner in review == .linked ? Array(owners.prefix(1)) : owners {
            aliases.append(try await store.confirmGraphAlias(shared, for: owner, at: f.start).revision)
        }
        let note = try await store.createNote(title: "Plan", body: "\(found) and \(shared) \(said)", at: f.start)
        let meeting = try await f.meeting("\(found) met \(shared) \(said)")
        try await f.index(.init(detects: [(found, .person)]))
        while try await store.advanceRetrievalBackfill(mayProceed: { true }) != .idle {}
        let codes = try await store.read { db in
            try String.fetchSet(db, sql: "SELECT name_hash FROM graph_name_candidate")
        }
        #expect(!codes.isEmpty)
        switch review {
        case .offered: #expect(!(try await store.graphNameSuggestions(scope: f.scope).isEmpty))
        case .linked: #expect(try await f.linked(to: owners[0].id).count == 2)
        case .dismissed:
            let suggestion = try #require(
                try await store.graphNameSuggestions(scope: f.scope).first { $0.name == found })
            _ = try await store.dismissGraphNameSuggestion(suggestion, at: f.start)
        case .answered, .answerUndone:
            let asked = try await store.graphInbox(scope: f.scope)
            #expect(asked.count == 2)
            for item in asked {
                let set = try await store.answerGraphInboxItem(item, with: owners[0], scope: f.scope, at: f.start)
                if review == .answerUndone { _ = try await store.undoChangeSet(id: set, at: f.start) }
            }
            try await f.index(.init(detects: [(found, .person)]))
        }
        // The aliases belong to the people, who stay, so only what the sources hold is left to scan.
        for alias in aliases { _ = try await store.undoChangeSet(id: alias, at: f.start) }
        let before = try await store.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM retrieval_chunk WHERE body LIKE ?", arguments: ["%\(said)%"])
        }
        #expect(before == 2)
        let vectors = try await indexedVectors(store)
        #expect(vectors.count == 2)

        if erasing != .deleteNow {
            try await store.trashNote(id: note, at: f.start)
            try await store.trashMeeting(id: meeting, at: f.start)
        }
        switch erasing {
        case .deleteNow:
            try await store.deleteNoteNow(id: note)
            try await store.deleteMeetingNow(id: meeting)
        case .deleteFromTrash:
            #expect(try await store.deleteTrashedItem(id: note, kind: .note))
            #expect(try await store.deleteTrashedItem(id: meeting, kind: .meeting))
        case .emptyTrash: try await store.emptyTrash()
        case .thirtyDays: try await store.runRetention(at: f.start.addingTimeInterval(31 * 86_400))
        }
        _ = try await store.walTruncateCounts()
        let pages = try await decryptedPages(store)
        for token in [found, said] + codes {
            #expect(try await textHit(store, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: pages))
        }
        for vector in vectors { #expect(!contains(vector, in: pages)) }
        let rows = try await store.read { db in
            try [
                "graph_name_candidate", "graph_name_scan", "graph_name_choice", "graph_name_dismissal",
                "graph_name_dismissal_source", "mention", "retrieval_chunk", "semantic_passage",
            ].filter { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") != 0 }
        }
        #expect(rows.isEmpty)
        for owner in owners { #expect(try await store.ownerGraphIdentity(id: owner.id) != nil) }
        await store.close()
    }

    /// A learned word can also be a person's name. Each erasure takes its own copy, and after both none is left.
    @Test(arguments: [true, false])
    func aLearnedWordAndAPersonAreErasedSeparately(wordFirst: Bool) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        let (word, heard) = (purgeToken(), purgeToken())
        let dictation = try await heardDictation(store, "ask \(heard)")
        _ = try await store.learn(
            pairs: [LearnedPair(wrong: heard, right: word)], via: .correction, from: .dictation(dictation))
        let person = try await store.createGraphIdentity(kind: .person, displayName: word, at: f.start).identity
        let vectors = try await indexedVectors(store)
        #expect(vectors.count == 1)
        func forget() async throws {
            try await store.forgetGraphIdentity(id: person.id, expectedRevision: person.revision, at: f.start)
        }
        if wordFirst {
            try await store.deleteDictation(id: dictation)
            #expect(try await store.dictionaryEntries().isEmpty)
            #expect(try await store.ownerGraphIdentity(id: person.id) == person)
            #expect(try await textHit(store, token: heard) == nil)
            try await forget()
        } else {
            try await forget()
            #expect(try await store.dictionaryEntries().map(\.term) == [word])
            try await store.deleteDictation(id: dictation)
        }
        _ = try await store.walTruncateCounts()
        let pages = try await decryptedPages(store)
        for token in [word, heard] {
            #expect(try await textHit(store, token: token) == nil)
            #expect(!contains(Data(token.utf8), in: pages))
        }
        #expect(try await passageCount(store) == 0)
        for vector in vectors { #expect(!contains(vector, in: pages)) }
        await store.close()
    }

    private func heardDictation(_ store: LocalStore, _ words: String) async throws -> String {
        let id = UUID()
        try await beginJournal(store, id: id, at: Date())
        try await appendInChunks(store, id: id, samples: sineSamples(16_000))
        try await store.finishDictationJournal(id: id, text: textFields(words))
        return LocalStore.key(id)
    }

    private func erase(_ ids: [String], in store: LocalStore, by path: String) async throws {
        switch path {
        case "delete": for id in ids { try await store.deleteDictation(id: id) }
        case "erase all": _ = try await store.deleteAllDictations()
        case "trash, then empty":
            _ = try await store.trashDictations(ids: ids, at: Date())
            try await store.emptyTrash()
        default:
            _ = try await store.trashDictations(ids: ids, at: Date())
            try await store.write { db in
                try db.execute(
                    sql: "UPDATE dictation SET expires_at = ?",
                    arguments: [StoreTime.string(from: Date().addingTimeInterval(-60))])
            }
            try await store.runRetention(at: Date())
        }
    }
}

extension PurgeScanTests {
    enum TaskDecision: CaseIterable, Sendable { case suggested, added, dismissed, addedThenUndone, changedThenUndone }

    /// A task, its owner, what the person decided about it and the copies kept for Undo go with the meeting, whichever
    /// way it is erased (add-meeting-notes D7).
    @Test(arguments: TaskDecision.allCases, SourceErasing.allCases)
    func anErasedMeetingLeavesNoTask(_ decision: TaskDecision, _ erasing: SourceErasing) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try at("2026-11-01T00:00:00Z")
        let (task, owner, changed, said) = (purgeToken(), purgeToken(), purgeToken(), purgeToken())
        let meeting = try await summarized(store, at: start, saying: said, task: task, owner: owner)
        let line = try #require(try await store.meetingSummary(meetingID: meeting)?.lines.first).id
        func edit(_ edit: MeetingSummaryEdit) async throws -> String {
            try #require(try await store.editMeetingSummaryLine(id: line, edit, at: start))
        }
        switch decision {
        case .suggested: break
        case .added: _ = try await edit(.status(.open))
        case .dismissed: _ = try await edit(.status(.dismissed))
        case .addedThenUndone: _ = try await store.undoChangeSet(id: try await edit(.status(.open)), at: start)
        case .changedThenUndone:
            _ = try await store.undoChangeSet(id: try await edit(.text(changed)), at: start)
            _ = try await store.undoChangeSet(id: try await edit(.owner(changed)), at: start)
            #expect(try await textHit(store, token: changed)?.hasPrefix("change_field.") == true)
        }
        // A second version keeps copies of its own.
        try await summarize(store, meeting, task: task, owner: owner, at: start)
        for token in [task, owner] { #expect(try await textHit(store, token: token) != nil) }

        if erasing != .deleteNow { try await store.trashMeeting(id: meeting, at: start) }
        switch erasing {
        case .deleteNow: try await store.deleteMeetingNow(id: meeting)
        case .deleteFromTrash: #expect(try await store.deleteTrashedItem(id: meeting, kind: .meeting))
        case .emptyTrash: try await store.emptyTrash()
        case .thirtyDays: try await store.runRetention(at: start.addingTimeInterval(31 * 86_400))
        }
        _ = try await store.walTruncateCounts()
        #expect(try await tokensRemain(store, [task, owner, changed, said]) == false)
        await store.close()
    }

    /// Delete Immediately reports an erase once the tasks are gone, also when only the old audio could not be removed,
    /// and reports none when the tasks could not be erased: then everything is still there.
    @Test(arguments: [true, false])
    func anEraseThatStopsAtTheTasksIsReportedTruthfully(refused: Bool) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = try at("2026-11-01T00:00:00Z")
        let task = purgeToken()
        let meeting = try await summarized(store, at: start, saying: "We plan the fair", task: task, owner: "Jon")
        let recording = try #require(try await store.meeting(id: meeting)?.recordings.first)
        try await store.trashMeeting(id: meeting, at: start)
        if refused {
            try await store.withWrite { db in
                try db.execute(
                    sql: """
                        CREATE TEMP TRIGGER refuse_tasks BEFORE DELETE ON meeting_summary_line
                        BEGIN SELECT RAISE(ABORT, 'refused'); END
                        """)
            }
        } else {
            try FileManager.default.createDirectory(
                at: fixture.root.appending(path: "Staging/\(recording.id).haloaudio"),
                withIntermediateDirectories: false)
        }
        let reported = EraseReport()
        await #expect(throws: (any Error).self) {
            try await store.deleteTrashedItem(id: meeting, kind: .meeting, onErase: { reported.count += 1 })
        }
        #expect(await reported.count == (refused ? 0 : 1))
        #expect(try await tokensRemain(store, [task]) == refused)
        await store.close()
    }

    private func summarized(_ store: LocalStore, at start: Date, saying: String, task: String, owner: String)
        async throws -> String
    {
        let id = try await finishedMeeting(store, at: start, seconds: 2)
        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 100, endMs: 600, text: saying)], engine: "ultra", ms: 1)
        try await summarize(store, id, task: task, owner: owner, at: start)
        return id
    }

    private func summarize(_ store: LocalStore, _ id: String, task: String, owner: String, at time: Date) async throws {
        let input = try #require(try await store.meetingSummaryInput(id: id))
        let cited = try #require(input.segments.first).id
        try await store.saveMeetingSummary(
            .init(
                template: "general", modelID: "m", milliseconds: 1, droppedLines: 0,
                lines: [.init(kind: .action, text: task, owner: owner, segmentIDs: [cited])]), for: input, at: time)
    }
}

/// Every way a conversation goes for good (add-always-on D9).
enum HeardErasing: String, CaseIterable, Sendable {
    case deleteNow, deleteAll, emptyTrash, trashPurge, textLimit, audioLimit, audioLimitUntranscribed
}

extension PurgeScanTests {
    /// Its words, its old and new titles, its audio and its keys are in no table, page, log or file afterwards, and the
    /// same scan finds each of them before. The audio limit takes the audio and its keys and leaves the words.
    @Test(arguments: HeardErasing.allCases) func anErasedConversationLeavesNothing(_ erasing: HeardErasing) async throws
    {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        // In the future: writing the words sweeps at the real time.
        let start = try meetingDate("2100-04-01T09:00:00Z")
        let limit = start.addingTimeInterval(86_400)
        let (spoken, oldTitle, newTitle) = (purgeToken(), purgeToken(), purgeToken())
        let id = try await store.createHeard(
            startedAt: start, language: "en", textExpiresAt: erasing == .textLimit ? limit : nil)
        let expires = [.audioLimit, .audioLimitUntranscribed].contains(erasing) ? limit : nil
        try await heardPiece(store, id, samples: rampSamples(48_000), createdAt: start, audioExpiresAt: expires)
        // A late zero moved this piece to a second file and key; the first pair is gone already.
        try await heardPiece(store, id, at: 9, samples: sineSamples(48_000), createdAt: start, audioExpiresAt: expires)
        try await store.zeroHeard(id: id, samples: 150_000..<160_000)
        try await store.finishHeard(id: id, endedAt: start.addingTimeInterval(12))
        if erasing != .audioLimitUntranscribed { try await heardWords(store, id, [(0, 900, spoken)]) }
        _ = try await store.renameMeeting(id: id, title: oldTitle, at: start)
        _ = try await store.renameMeeting(id: id, title: newTitle, at: start)
        let words = [oldTitle, newTitle] + (erasing == .audioLimitUntranscribed ? [] : [spoken])
        let keys = try await store.withDatabase { try Data.fetchAll($0, sql: "SELECT wrapped_file_key FROM recording") }
        func files() -> [URL] {
            ["Audio", "Staging"].flatMap { regularFiles(under: fixture.root.appending(path: $0)) }
        }
        let sealed = try files().map { try Data(contentsOf: $0).dropFirst(AudioFile.headerLength + 100).prefix(64) }
        #expect(keys.count == 2 && sealed.count == 2)
        func remains() async throws -> (words: Int, keys: Int, audio: Int) {
            let pages = try await decryptedPages(store)
            let contents = try files().map { try Data(contentsOf: $0) }
            return (
                words.count { contains(Data($0.utf8), in: pages) }, keys.count { contains($0, in: pages) },
                sealed.count { contains(Data($0), in: contents) }
            )
        }
        #expect(try await remains() == (words.count, 2, 2))

        switch erasing {
        case .deleteNow: try await store.deleteMeetingNow(id: id)
        case .deleteAll: #expect(try await store.deleteAllHeardNow() == 1)
        case .emptyTrash:
            try await store.trashMeeting(id: id, at: start)
            try await store.emptyTrash()
        case .trashPurge:
            try await store.trashMeeting(id: id, at: start)
            try await store.runRetention(at: start.addingTimeInterval(StoreTime.retentionSeconds))
        case .textLimit, .audioLimit, .audioLimitUntranscribed: try await store.runRetention(at: limit)
        }

        let keepsWords = erasing == .audioLimit
        #expect(try await remains() == (keepsWords ? words.count : 0, 0, 0))
        #expect(files().isEmpty)
        #expect(try Data(contentsOf: fixture.root.appending(path: "halo.db-wal")).isEmpty)
        #expect(try await (store.meeting(id: id) != nil) == keepsWords)
        for word in words { #expect(try await (textHit(store, token: word) != nil) == keepsWords) }
        await store.close()
    }
}
