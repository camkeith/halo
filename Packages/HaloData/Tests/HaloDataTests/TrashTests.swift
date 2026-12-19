import Compression
import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct TrashTests {
    @Test func searchHidesATrashedNoteUntilRestore() async throws {
        try await withStore { store in
            let token = uniqueToken("halotrash")
            let body = "body \(token)"
            let when = try at("2026-01-01T00:00:00Z")
            let note = try await store.insertNote(title: "Trash Title", body: body, createdAt: when)
            let versions = try await versionCount(store, noteID: note)
            #expect(try await store.search(.note, query: token) == [note])

            try await store.trashNote(id: note, at: when)
            #expect(try await store.search(.note, query: token).isEmpty)
            #expect(try await store.noteBody(id: note) == body)
            #expect(try await versionCount(store, noteID: note) == versions)
            let trashed = try await changeRow(store, key: "trashed-note")
            #expect(trashed.author == "owner")
            #expect(trashed.pinUntil == nil)
            #expect(try await fieldText(store).contains(token) == false)

            try await store.restoreNote(id: note, at: when)
            #expect(try await store.search(.note, query: token) == [note])
            #expect(try await store.noteBody(id: note) == body)
            let restored = try await changeRow(store, key: "restored-note")
            #expect(restored.author == "owner")
            #expect(restored.pinUntil == nil)
            let stamp = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [note])
            }
            #expect(stamp == nil)
        }
    }

    @Test func trashPurgesOnTheThirtiethDay() async throws {
        try await withStore { store in
            let token = uniqueToken("halotrashdue")
            let body = "body \(token)"
            let note = try await store.insertNote(
                title: nil, body: body, createdAt: try at("2026-01-01T00:00:00Z"))
            try await store.trashNote(id: note, at: try at("2026-01-01T00:00:00Z"))

            try await store.runRetention(at: try at("2026-01-30T23:59:59Z"))
            #expect(try await store.noteBody(id: note) == body)
            #expect(try await store.search(.note, query: token).isEmpty)

            try await store.runRetention(at: try at("2026-01-31T00:00:00Z"))
            let read = try await store.noteBody(id: note)
            if let read {
                #expect(!read.contains(token))
            }
            #expect(read == nil)
            #expect(try await store.search(.note, query: token).isEmpty)
            await #expect(throws: StoreError.invalidJournal) {
                try await store.restoreNote(id: note, at: try at("2026-01-31T00:00:00Z"))
            }
            #expect(try await store.noteBody(id: note) == nil)
        }
    }

    @Test func deleteNowDoesNotComeBackThroughRestore() async throws {
        try await withStore { store in
            let token = uniqueToken("halodelete")
            let note = try await store.insertNote(title: nil, body: token, createdAt: try at("2026-03-01T00:00:00Z"))
            #expect(try await store.noteBody(id: note) == token)

            try await store.deleteNoteNow(id: note)
            #expect(try await store.noteBody(id: note) == nil)
            #expect(try await store.search(.note, query: token).isEmpty)
            let rows = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE id = ?", arguments: [note]) ?? 0
            }
            #expect(rows == 0)

            await #expect(throws: StoreError.invalidJournal) {
                try await store.restoreNote(id: note, at: try at("2026-03-01T00:00:01Z"))
            }
            #expect(try await store.noteBody(id: note) == nil)
            let after = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE id = ?", arguments: [note]) ?? 0
            }
            #expect(after == 0)
        }
    }

    @Test func confirmedTrashDeleteKeepsANoteRestoredByAnotherStore() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let confirming = fixture.store()
        let restoring = fixture.store()
        try await confirming.open()
        try await restoring.open()

        let when = try at("2026-11-01T00:00:00Z")
        let body = uniqueToken("halorestored")
        let restored = try await confirming.insertNote(title: nil, body: body, createdAt: when)
        let stillTrashed = try await confirming.insertNote(title: nil, body: "Still in Trash", createdAt: when)
        try await confirming.trashNote(id: restored, at: when)
        try await confirming.trashNote(id: stillTrashed, at: when)
        let shown = try #require(try await confirming.trashRows().first { $0.id == restored })

        try await restoring.restoreNote(id: restored, at: when)
        try await confirming.deleteTrashedNoteNow(id: shown.id)
        #expect(try await restoring.noteBody(id: restored) == body)
        #expect(try await confirming.search(.note, query: body) == [restored])

        try await confirming.deleteTrashedNoteNow(id: stillTrashed)
        #expect(try await restoring.noteBody(id: stillTrashed) == nil)
        try await confirming.deleteTrashedNoteNow(id: stillTrashed)
        #expect(try await confirming.trashRows().isEmpty)
        await restoring.close()
        await confirming.close()
    }

    @Test func anUntrashedNoteStaysPastTheDictationClock() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: nil, body: "kept-note", createdAt: try at("2026-01-01T00:00:00Z"))
            try await store.runRetention(at: try at("2026-01-31T00:00:00Z"))
            #expect(try await store.noteBody(id: note) == "kept-note")
            let stamp = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [note])
            }
            #expect(stamp == nil)
        }
    }

    @Test func dictationExpiryWritesNoChangeSet() async throws {
        try await withStore { store in
            let created = try at("2026-01-01T00:00:00Z")
            let id = try await store.insertDictation(
                rawText: "expire-me", cleanedText: nil, bundleID: nil, createdAt: created)
            try await store.runRetention(at: try at("2026-01-31T00:00:00Z"))
            #expect(try await store.dictationRawText(id: id) == nil)
            let trashRows = try await store.withDatabase { db in
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM change_set WHERE message_key = 'trashed-note'") ?? 0
            }
            #expect(trashRows == 0)
            let sets = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
            }
            #expect(sets == 0)
            let notes = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note") ?? 0
            }
            #expect(notes == 0)
        }
    }

    @Test func deleteNowOverridesAnAgentPin() async throws {
        try await withStore { store in
            let token = uniqueToken("haloagent")
            let created = try at("2026-01-15T12:00:00Z")
            let note = try await store.insertNote(title: nil, body: "owner base", createdAt: created)
            let agent = try await store.commitNote(
                id: note, title: nil, body: token, author: .agent, at: created)
            let pin = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT pin_until FROM change_set WHERE id = ?", arguments: [agent])
            }
            #expect(pin == "2027-01-15T12:00:00Z")
            #expect(try #require(pin) > "2026-06-01T00:00:00Z")
            #expect(try await store.noteBody(id: note) == token)

            try await store.deleteNoteNow(id: note)
            #expect(try await store.noteBody(id: note) == nil)
            let state = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id = ?", arguments: [agent])
            }
            #expect(state == "tombstone")
            let stillPinned = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT pin_until FROM change_set WHERE id = ?", arguments: [agent])
            }
            #expect(stillPinned == "2027-01-15T12:00:00Z")

            let sets = try await changeSetCount(store)
            let result = try await store.undoChangeSet(id: agent, at: try at("2026-06-01T00:00:00Z"))
            #expect(result.state == .tombstone)
            #expect(result.recordedChangeSetID == nil)
            #expect(try await changeSetCount(store) == sets)
            #expect(try await store.noteBody(id: note) == nil)
            #expect(try await sectionBlobsContain(store, token: token) == false)
            #expect(try await fieldText(store).contains(token) == false)
        }
    }

    @Test func trashRowsAreNewestTrashFirst() async throws {
        try await withStore { store in
            let created = try at("2026-11-01T00:00:00Z")
            let first = try await store.insertNote(title: "First", body: "a", createdAt: created)
            let second = try await store.insertNote(title: "  ", body: "b", createdAt: created)
            let third = try await store.insertNote(title: "Third", body: "c", createdAt: created)
            _ = try await store.insertNote(title: "Kept", body: "d", createdAt: created)
            try await store.trashNote(id: second, at: try at("2026-11-02T00:00:00Z"))
            try await store.trashNote(id: first, at: try at("2026-11-03T00:00:00Z"))
            try await store.trashNote(id: third, at: try at("2026-11-01T12:00:00Z"))

            let rows = try await store.trashRows()
            #expect(rows.map(\.id) == [first, second, third])
            #expect(rows.map(\.title) == ["First", "Note", "Third"])
            #expect(rows[0].trashedAt == (try at("2026-11-03T00:00:00Z")))
        }
    }

    @Test func eraseDayIsThirtyDaysAfterTrash() async throws {
        try await withStore { store in
            let note = try await store.insertNote(
                title: "Q1 planning", body: "x", createdAt: try at("2026-11-01T00:00:00Z"))
            try await store.trashNote(id: note, at: try at("2026-11-20T12:00:00Z"))
            let row = try #require(try await store.trashRows().first)
            #expect(row.eraseAt == (try at("2026-12-20T12:00:00Z")))
        }
    }

    @Test func restoreAfterATopLevelFolderWasDeletedLandsAtTheTopLevel() async throws {
        try await withStore { store in
            let when = try at("2026-11-01T00:00:00Z")
            let clients = try await folder(store, "Clients", parent: nil, at: when)
            let note = try await store.insertNote(title: "a", body: "a", createdAt: when)
            try await store.fileNotes(ids: [note], folderID: clients, at: when)
            try await store.trashNote(id: note, at: when)
            try await store.deleteFolder(id: clients, at: when)

            try await store.restoreNote(id: note, at: when)
            #expect(try await folderOf(store, note) == nil)
            #expect(try await trashedAt(store, note) == nil)
            #expect(try await store.trashRows().isEmpty)
        }
    }

    @Test func restoreAfterANestedFolderWasDeletedLandsInItsParent() async throws {
        try await withStore { store in
            let when = try at("2026-11-01T00:00:00Z")
            let work = try await folder(store, "Work", parent: nil, at: when)
            let clients = try await folder(store, "Clients", parent: work, at: when)
            let note = try await store.insertNote(title: "a", body: "a", createdAt: when)
            try await store.fileNotes(ids: [note], folderID: clients, at: when)
            try await store.trashNote(id: note, at: when)
            try await store.deleteFolder(id: clients, at: when)

            try await store.restoreNote(id: note, at: when)
            #expect(try await folderOf(store, note) == work)
            #expect(try await trashedAt(store, note) == nil)
        }
    }

    @Test func emptyTrashPurgesEveryTrashedNoteAndReturns() async throws {
        try await withStore { store in
            let when = try at("2026-11-01T00:00:00Z")
            var trashed: [String] = []
            for index in 0..<4 {
                let note = try await store.insertNote(title: "n\(index)", body: "b\(index)", createdAt: when)
                try await store.trashNote(id: note, at: when)
                trashed.append(note)
            }
            let kept = try await store.insertNote(title: "kept", body: "kept", createdAt: when)

            let finished = Flag()
            let work = Task {
                try await store.emptyTrash()
                await finished.set()
            }
            let deadline = ContinuousClock.now + waitLimit(.seconds(5))
            while await !finished.value, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard await finished.value else {
                Issue.record("emptyTrash did not return in time")
                return
            }
            try await work.value

            #expect(try await store.trashRows().isEmpty)
            for note in trashed {
                #expect(try await store.noteBody(id: note) == nil)
            }
            let rows = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note") ?? 0
            }
            #expect(rows == 1)
            #expect(try await store.noteBody(id: kept) == "kept")
            let counts = try await store.walTruncateCounts()
            #expect(counts.walFrameCount == 0)
        }
    }

    @Test func undoAndRedoOfTrash() async throws {
        try await withStore { store in
            let when = try at("2026-11-01T00:00:00Z")
            let note = try await store.insertNote(title: "a", body: "a", createdAt: when)
            let trash = try await store.trashNote(id: note, at: when)

            let undo = try await store.undoChangeSet(id: trash, at: when)
            #expect(undo.state == .undone)
            #expect(try await trashedAt(store, note) == nil)

            let redoID = try #require(undo.recordedChangeSetID)
            let redo = try await store.undoChangeSet(id: redoID, at: when)
            #expect(redo.state == .undone)
            #expect(try await trashedAt(store, note) == StoreTime.string(from: when))
            #expect(try await store.trashRows().map(\.id) == [note])
        }
    }

    @Test func undoAndRedoOfRestore() async throws {
        try await withStore { store in
            let trashedWhen = try at("2026-11-01T00:00:00Z")
            let restoredWhen = try at("2026-11-02T00:00:00Z")
            let note = try await store.insertNote(title: "a", body: "a", createdAt: trashedWhen)
            try await store.trashNote(id: note, at: trashedWhen)
            let restore = try await store.restoreNote(id: note, at: restoredWhen)

            let undo = try await store.undoChangeSet(id: restore, at: restoredWhen)
            #expect(undo.state == .undone)
            #expect(try await trashedAt(store, note) == StoreTime.string(from: trashedWhen))
            #expect(try await store.trashRows().map(\.id) == [note])

            let redoID = try #require(undo.recordedChangeSetID)
            let redo = try await store.undoChangeSet(id: redoID, at: restoredWhen)
            #expect(redo.state == .undone)
            #expect(try await trashedAt(store, note) == nil)
            #expect(try await store.trashRows().isEmpty)
        }
    }
}

private actor Flag {
    private(set) var value = false
    func set() { value = true }
}

private func folder(_ store: LocalStore, _ name: String, parent: String?, at time: Date) async throws -> String {
    try await store.createFolder(name: name, parentID: parent, at: time)
    let match = try await store.folders().first { $0.name == name && $0.parentID == parent }
    return try #require(match).id
}

private func folderOf(_ store: LocalStore, _ noteID: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT folder_id FROM note WHERE id = ?", arguments: [noteID])
    }
}

private func trashedAt(_ store: LocalStore, _ noteID: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT trashed_at FROM note WHERE id = ?", arguments: [noteID])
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

private func changeSetCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM change_set") ?? 0
    }
}

private struct TrashChangeRow {
    var author: String
    var pinUntil: String?
}

private func changeRow(_ store: LocalStore, key: String) async throws -> TrashChangeRow {
    try await store.withDatabase { db in
        guard
            let row = try Row.fetchOne(
                db,
                sql: "SELECT author, pin_until FROM change_set WHERE message_key = ?",
                arguments: [key]
            )
        else { throw StoreError.invalidJournal }
        let author: String = row["author"]
        let pinUntil: String? = row["pin_until"]
        return TrashChangeRow(author: author, pinUntil: pinUntil)
    }
}

private func fieldText(_ store: LocalStore) async throws -> String {
    try await store.withDatabase { db in
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT COALESCE(before_value, '') AS before_value, COALESCE(after_value, '') AS after_value
                FROM change_field
                """
        )
        return rows.map { row in
            let before: String = row["before_value"]
            let after: String = row["after_value"]
            return before + "\n" + after
        }.joined(separator: "\n")
    }
}

/// True when the token is still stored in a section blob, compressed or as plaintext bytes.
private func sectionBlobsContain(_ store: LocalStore, token: String) async throws -> Bool {
    let blobs = try await store.withDatabase { db in
        try Data.fetchAll(db, sql: "SELECT compressed FROM section_blob")
    }
    let needle = Data(token.utf8)
    for blob in blobs {
        if blob.range(of: needle) != nil { return true }
        if try decodeLZFSE(blob).contains(token) { return true }
    }
    return false
}

private func decodeLZFSE(_ source: Data) throws -> String {
    if source.isEmpty { return "" }
    let algorithm = COMPRESSION_LZFSE
    var capacity = 4_096
    let limit = 1_048_576
    while capacity <= limit {
        var destination = Data(count: capacity)
        let written = destination.withUnsafeMutableBytes { dst -> Int in
            source.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase.assumingMemoryBound(to: UInt8.self),
                    capacity,
                    srcBase.assumingMemoryBound(to: UInt8.self),
                    source.count,
                    nil,
                    algorithm
                )
            }
        }
        if written > 0, written < capacity {
            return String(decoding: destination.prefix(written), as: UTF8.self)
        }
        if written == 0 { throw StoreError.invalidJournal }
        capacity *= 2
    }
    throw StoreError.invalidJournal
}
