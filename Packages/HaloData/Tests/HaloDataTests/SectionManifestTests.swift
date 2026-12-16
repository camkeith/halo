import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct SectionManifestTests {
    @Test func longHeadingRoundTripsAsMoreThanOneSection() async throws {
        try await withStore { store in
            var bytes = Data("# heading\n".utf8)
            let emojiAt = 8_190
            bytes.append(Data(repeating: 0x61, count: emojiAt - bytes.count))
            bytes.append(contentsOf: [0xF0, 0x9F, 0x98, 0x80])
            let tail = 8_193
            let afterHeading = bytes.count - Data("# heading\n".utf8).count
            bytes.append(Data(repeating: 0x62, count: tail - afterHeading))
            let body = String(decoding: bytes, as: UTF8.self)
            #expect(body.utf8.count - Data("# heading\n".utf8).count > 8_192)
            let note = try await store.insertNote(title: nil, body: body, createdAt: Date())
            let version = try await store.writeNoteVersion(noteID: note, body: body, createdAt: Date())
            #expect(try await store.noteVersionBody(id: version) == body)
            #expect(try await sectionCount(store, versionID: version) > 1)
            try await expectJournalInvariants(store)
        }
    }

    /// A body that starts with a byte order mark reads back with it (add-notes-editor D3, every byte kept).
    @Test func leadingByteOrderMarkRoundTrips() async throws {
        try await withStore { store in
            let body = "\u{FEFF}# Title\r\nText"
            let note = try await store.insertNote(title: nil, body: body, createdAt: Date())
            let version = try await store.writeNoteVersion(noteID: note, body: body, createdAt: Date())
            #expect(try await store.noteVersionBody(id: version).utf8.elementsEqual(body.utf8))
        }
    }

    @Test func repeatedByteUnderTheHardCutStaysOneSection() async throws {
        try await withStore { store in
            var bytes = Data("# a\n".utf8)
            bytes.append(Data(repeating: 0x01, count: 4_097))
            let body = String(decoding: bytes, as: UTF8.self)
            #expect(body.utf8.count == 4_101)
            let note = try await store.insertNote(title: nil, body: body, createdAt: Date())
            let version = try await store.writeNoteVersion(noteID: note, body: body, createdAt: Date())
            #expect(try await store.noteVersionBody(id: version) == body)
            #expect(try await sectionCount(store, versionID: version) == 1)
            try await expectJournalInvariants(store)
        }
    }

    @Test func twoNotesShareOneCopyOfTheBody() async throws {
        try await withStore { store in
            let body = "shared-body"
            let created = Date()
            let first = try await store.insertNote(title: nil, body: body, createdAt: created)
            let firstVersion = try await currentVersion(store, noteID: first)
            let oneCopy = try await storedBytes(store)
            let second = try await store.insertNote(title: nil, body: body, createdAt: created)
            let secondVersion = try await currentVersion(store, noteID: second)
            #expect(try await store.noteVersionBody(id: firstVersion) == body)
            #expect(try await store.noteVersionBody(id: secondVersion) == body)
            #expect(try await storedBytes(store) == oneCopy)
            #expect(oneCopy > 0)
            #expect(try await refCount(store) == 2)
            try await expectJournalInvariants(store)
        }
    }

    @Test func rawNoteDeleteLeavesNoBlob() async throws {
        try await withStore { store in
            let body = "raw-delete-body"
            let note = try await store.insertNote(title: nil, body: body, createdAt: Date())
            let version = try await store.writeNoteVersion(noteID: note, body: body, createdAt: Date())
            let hash = try await sectionHash(store, versionID: version)
            #expect(try await blobCount(store, hash: hash) == 1)
            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM note WHERE id = ?", arguments: [note])
            }
            #expect(try await blobCount(store, hash: hash) == 0)
            #expect(try await seenCount(store, noteID: note, hash: hash) == 0)
            try await expectJournalInvariants(store)
        }
    }

    @Test func sharedBlobSurvivesOnePurgeAndTheLastReferenceDeletesIt() async throws {
        try await withStore { store in
            let body = "purge-shared-body"
            let created = Date()
            let kept = try await store.insertNote(title: nil, body: body, createdAt: created)
            let dropped = try await store.insertNote(title: nil, body: body, createdAt: created)
            let keptVersion = try await currentVersion(store, noteID: kept)
            let hash = try await sectionHash(store, versionID: keptVersion)
            try await store.purgeNoteVersions(noteID: dropped)
            #expect(try await store.noteVersionBody(id: keptVersion) == body)
            #expect(try await blobCount(store, hash: hash) == 1)
            #expect(try await refCount(store, hash: hash) == 1)
            try await expectJournalInvariants(store)
            try await store.purgeNoteVersions(noteID: kept)
            #expect(try await blobCount(store, hash: hash) == 0)
            try await expectJournalInvariants(store)
        }
    }

    @Test func twoOrdinalsShareAHashAndLeaveNoZeroCount() async throws {
        try await withStore { store in
            let body = "# a\n# a\n"
            let note = try await store.insertNote(title: nil, body: body, createdAt: Date())
            let version = try await currentVersion(store, noteID: note)
            #expect(try await store.noteVersionBody(id: version) == body)
            #expect(try await sectionCount(store, versionID: version) == 2)
            let hashes = try await store.withDatabase { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(DISTINCT section_hash) FROM note_version_section WHERE version_id = ?",
                    arguments: [version]
                ) ?? 0
            }
            #expect(hashes == 1)
            #expect(try await refCount(store) == 2)
            try await store.purgeNoteVersions(noteID: note)
            #expect(try await blobRows(store) == 0)
            try await expectJournalInvariants(store)
        }
    }

    @Test func sectionSeenTimeStaysAndTheSecondNoteHasItsOwn() async throws {
        try await withStore { store in
            let early = try #require(StoreTime.date(from: "2026-04-01T00:00:00Z"))
            let gone = try #require(StoreTime.date(from: "2026-04-02T00:00:00Z"))
            let again = try #require(StoreTime.date(from: "2026-04-03T00:00:00Z"))
            let later = try #require(StoreTime.date(from: "2026-04-04T00:00:00Z"))
            let token = "seen-token"
            let note = try await store.insertNote(title: nil, body: token, createdAt: early)
            let first = try await store.writeNoteVersion(noteID: note, body: token, createdAt: early)
            _ = try await store.writeNoteVersion(noteID: note, body: "other-token", createdAt: gone)
            _ = try await store.writeNoteVersion(noteID: note, body: token, createdAt: again)
            let hash = try await sectionHash(store, versionID: first)
            #expect(try await seenTime(store, noteID: note, hash: hash) == "2026-04-01T00:00:00Z")
            #expect(try await seenCount(store, noteID: note, hash: hash) == 1)
            let other = try await store.insertNote(title: nil, body: token, createdAt: later)
            _ = try await store.writeNoteVersion(noteID: other, body: token, createdAt: later)
            #expect(try await seenTime(store, noteID: other, hash: hash) == "2026-04-04T00:00:00Z")
            #expect(try await seenTime(store, noteID: note, hash: hash) == "2026-04-01T00:00:00Z")
            try await expectJournalInvariants(store)
        }
    }

    @Test func backfillWritesOneBaselineAndSkipsTheSecondRun() async throws {
        try await withStore { store in
            let kept = try await store.insertNote(title: "kept", body: "already-versioned", createdAt: Date())
            let keptIDs = try await versionRows(store, noteID: kept).map(\.id)
            #expect(!keptIDs.isEmpty)
            let created = "2026-05-01T08:30:00Z"
            let body = "baseline café \(UUID().uuidString)"
            let id = UUID().uuidString.lowercased()
            try await store.withWrite { db in
                try db.execute(
                    sql: "INSERT INTO note (id, created_at, title, body) VALUES (?, ?, NULL, ?)",
                    arguments: [id, created, body]
                )
            }
            let before = try await noteBodyBytes(store, id: id)
            try await store.backfillBaselineVersions()
            #expect(try await noteBodyBytes(store, id: id) == before)
            let versions = try await versionRows(store, noteID: id)
            #expect(versions.count == 1)
            #expect(versions[0].created == created)
            #expect(try await store.noteVersionBody(id: versions[0].id) == body)
            let current = try await store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [id])
            }
            #expect(current == versions[0].id)
            #expect(try await versionRows(store, noteID: kept).map(\.id) == keptIDs)
            try await store.backfillBaselineVersions()
            let again = try await versionRows(store, noteID: id)
            #expect(again.count == 1)
            #expect(again[0].id == versions[0].id)
            #expect(try await noteBodyBytes(store, id: id) == before)
            try await expectJournalInvariants(store)
        }
    }
}

private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    try await body(store)
}

private func currentVersion(_ store: LocalStore, noteID: String) async throws -> String {
    let id = try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT current_version_id FROM note WHERE id = ?", arguments: [noteID])
    }
    return try #require(id)
}

private func sectionCount(_ store: LocalStore, versionID: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM note_version_section WHERE version_id = ?",
            arguments: [versionID]
        ) ?? 0
    }
}

private func sectionHash(_ store: LocalStore, versionID: String) async throws -> String {
    try await store.withDatabase { db in
        try String.fetchOne(
            db,
            sql: "SELECT section_hash FROM note_version_section WHERE version_id = ? ORDER BY ordinal",
            arguments: [versionID]
        ) ?? ""
    }
}

private func storedBytes(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(stored_bytes), 0) FROM section_blob") ?? 0
    }
}

private func refCount(_ store: LocalStore, hash: String? = nil) async throws -> Int {
    try await store.withDatabase { db in
        if let hash {
            return try Int.fetchOne(db, sql: "SELECT ref_count FROM section_blob WHERE hash = ?", arguments: [hash])
                ?? 0
        }
        return try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(ref_count), 0) FROM section_blob") ?? 0
    }
}

private func blobCount(_ store: LocalStore, hash: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM section_blob WHERE hash = ?", arguments: [hash]) ?? 0
    }
}

private func blobRows(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM section_blob") ?? 0
    }
}

private func seenCount(_ store: LocalStore, noteID: String, hash: String) async throws -> Int {
    try await store.withDatabase { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM section_seen WHERE note_id = ? AND section_hash = ?",
            arguments: [noteID, hash]
        ) ?? 0
    }
}

private func seenTime(_ store: LocalStore, noteID: String, hash: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(
            db,
            sql: "SELECT first_written_at FROM section_seen WHERE note_id = ? AND section_hash = ?",
            arguments: [noteID, hash]
        )
    }
}

private func noteBodyBytes(_ store: LocalStore, id: String) async throws -> Data {
    try await store.withDatabase { db in
        let text = try String.fetchOne(db, sql: "SELECT body FROM note WHERE id = ?", arguments: [id]) ?? ""
        return Data(text.utf8)
    }
}

private func versionRows(_ store: LocalStore, noteID: String) async throws -> [(id: String, created: String)] {
    try await store.withDatabase { db in
        try Row.fetchAll(
            db,
            sql: "SELECT id, created_at FROM note_version WHERE note_id = ? ORDER BY id",
            arguments: [noteID]
        ).map { row in
            let id: String = row["id"]
            let created: String = row["created_at"]
            return (id, created)
        }
    }
}

private func expectJournalInvariants(_ store: LocalStore) async throws {
    let zeros = try await store.withDatabase { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM section_blob WHERE ref_count <= 0") ?? 0
    }
    #expect(zeros == 0)
    let mismatch = try await store.withDatabase { db in
        try Int.fetchOne(
            db,
            sql: """
                SELECT COUNT(*) FROM section_blob
                WHERE ref_count != (
                  SELECT COUNT(*) FROM note_version_section
                  WHERE section_hash = section_blob.hash
                )
                OR stored_bytes != length(compressed)
                """
        ) ?? 0
    }
    #expect(mismatch == 0)
    let orphans = try await store.withDatabase { db in
        try Int.fetchOne(
            db,
            sql: """
                SELECT COUNT(*) FROM note_version_section
                WHERE section_hash NOT IN (SELECT hash FROM section_blob)
                """
        ) ?? 0
    }
    #expect(orphans == 0)
}
