import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct StorageCapTests {
    @Test func nilCapIsTwoGiB() async throws {
        try await withStore { store in
            let report = try await store.storageReport()
            #expect(report.capBytes == 2_147_483_648)
            #expect(report.overCap == false)
            let thinned = try await store.thinHistory(at: at("2026-08-01T12:00:00Z"), capBytes: nil)
            #expect(thinned.capBytes == 2_147_483_648)
            #expect(thinned.referencedBlobBytes == report.referencedBlobBytes)
            #expect(thinned.pinnedBlobBytes + thinned.unpinnedBlobBytes == thinned.referencedBlobBytes)
        }
    }

    @Test func unpinnedVersionYieldsAndFreesItsBytes() async throws {
        try await withStore { store in
            let seeded = try await seed(store)
            let before = try await account(store, at: "2026-08-01T12:00:00Z")
            #expect(before.pinnedBytes > 0)
            #expect(before.exclusiveUnpinnedBytes > 0)
            let cap = before.pinnedBytes
            #expect(cap >= before.pinnedBytes)
            #expect(cap < before.total)
            let report = try await store.thinHistory(at: seeded.instant, capBytes: cap)
            let after = try await account(store, at: "2026-08-01T12:00:00Z")
            #expect(after.unpinnedNonCurrent.isEmpty)
            #expect(after.versionIDs.contains(seeded.pinnedID))
            #expect(after.versionIDs.contains(seeded.currentID))
            #expect(!after.versionIDs.contains(seeded.unpinnedID))
            #expect(before.total - after.total == before.exclusiveUnpinnedBytes)
            #expect(after.zeroRef == 0)
            #expect(after.unreferencedBlob == 0)
            #expect(report.capBytes == cap)
            #expect(report.referencedBlobBytes == after.total)
            #expect(report.pinnedBlobBytes == after.pinnedBytes)
            #expect(report.overCap == (after.total > cap))
            #expect(try await store.noteBody(id: seeded.noteID) == "current-body\n")
        }
    }

    @Test func pinnedOverageStaysVisible() async throws {
        try await withStore { store in
            let seeded = try await seed(store)
            let before = try await account(store, at: "2026-08-01T12:00:00Z")
            #expect(before.pinnedBytes > 0)
            let cap = before.pinnedBytes - 1
            let report = try await store.thinHistory(at: seeded.instant, capBytes: cap)
            let after = try await account(store, at: "2026-08-01T12:00:00Z")
            #expect(after.versionIDs.contains(seeded.pinnedID))
            #expect(after.versionIDs.contains(seeded.currentID))
            #expect(after.pinnedBytes > cap)
            #expect(report.overCap)
            #expect(report.capBytes == cap)
            #expect(report.pinnedBlobBytes == after.pinnedBytes)
            #expect(after.zeroRef == 0)
        }
    }
}

private struct CapSeed {
    var noteID: String
    var unpinnedID: String
    var pinnedID: String
    var currentID: String
    var instant: Date
}

private func seed(_ store: LocalStore) async throws -> CapSeed {
    let instant = at("2026-08-01T12:00:00Z")
    let note = try await store.insertNote(
        title: nil, body: "unpinned-only\n", createdAt: at("2026-08-01T09:00:00Z"))
    _ = try await store.commitNote(
        id: note, title: nil, body: "bridge-body\n", author: .owner, at: at("2026-08-01T09:30:00Z"))
    _ = try await store.commitNote(
        id: note, title: nil, body: "agent-body\n", author: .agent, at: at("2026-08-01T10:00:00Z"))
    _ = try await store.commitNote(
        id: note, title: nil, body: "current-body\n", author: .owner, at: at("2026-08-01T11:00:00Z"))
    let rows = try await versionBodies(store, noteID: note)
    return CapSeed(
        noteID: note,
        unpinnedID: try #require(rows.first { $0.body == "unpinned-only\n" }?.id),
        pinnedID: try #require(rows.first { $0.body == "agent-body\n" }?.id),
        currentID: try #require(rows.first { $0.body == "current-body\n" }?.id),
        instant: instant
    )
}

private struct Ledger {
    var total: Int
    var pinnedBytes: Int
    var exclusiveUnpinnedBytes: Int
    var unpinnedNonCurrent: [String]
    var versionIDs: Set<String>
    var zeroRef: Int
    var unreferencedBlob: Int
}

private func account(_ store: LocalStore, at instant: String) async throws -> Ledger {
    try await store.withDatabase { db in
        let versionRows = try Row.fetchAll(db, sql: "SELECT id FROM note_version")
        let versionIDs = Set(versionRows.map { (row: Row) -> String in row["id"] })
        let currentIDs = Set(
            try String.fetchAll(db, sql: "SELECT current_version_id FROM note WHERE current_version_id IS NOT NULL"))
        let fieldRows = try Row.fetchAll(
            db,
            sql: """
                SELECT change_field.before_version_id, change_field.after_version_id,
                  change_set.undo_state, change_set.pin_until
                FROM change_field
                JOIN change_set ON change_set.id = change_field.change_set_id
                """
        )
        var pinned = Set<String>()
        for row in fieldRows {
            let state: String = row["undo_state"]
            let pin: String? = row["pin_until"]
            guard state != "tombstone", let pin, pin > instant else { continue }
            let before: String? = row["before_version_id"]
            let after: String? = row["after_version_id"]
            if let before { pinned.insert(before) }
            if let after { pinned.insert(after) }
        }
        let sectionRows = try Row.fetchAll(
            db, sql: "SELECT version_id, section_hash FROM note_version_section")
        var users: [String: Set<String>] = [:]
        for row in sectionRows {
            let version: String = row["version_id"]
            let hash: String = row["section_hash"]
            users[hash, default: []].insert(version)
        }
        let blobs = try Row.fetchAll(db, sql: "SELECT hash, stored_bytes, ref_count FROM section_blob")
        var total = 0
        var pinnedBytes = 0
        var exclusive = 0
        var zeroRef = 0
        var unreferenced = 0
        for row in blobs {
            let hash: String = row["hash"]
            let bytes: Int = row["stored_bytes"]
            let refs: Int = row["ref_count"]
            if refs <= 0 { zeroRef += 1 }
            let owners = users[hash] ?? []
            if owners.isEmpty {
                unreferenced += 1
                continue
            }
            total += bytes
            if owners.contains(where: { pinned.contains($0) }) {
                pinnedBytes += bytes
            }
            let onlyDropped = owners.allSatisfy { !pinned.contains($0) && !currentIDs.contains($0) }
            if onlyDropped { exclusive += bytes }
        }
        let unpinnedNonCurrent = versionIDs.filter { !pinned.contains($0) && !currentIDs.contains($0) }
        return Ledger(
            total: total,
            pinnedBytes: pinnedBytes,
            exclusiveUnpinnedBytes: exclusive,
            unpinnedNonCurrent: Array(unpinnedNonCurrent),
            versionIDs: versionIDs,
            zeroRef: zeroRef,
            unreferencedBlob: unreferenced
        )
    }
}

private struct VersionBody {
    var id: String
    var body: String
}

private func versionBodies(_ store: LocalStore, noteID: String) async throws -> [VersionBody] {
    let ids = try await store.withDatabase { db in
        try String.fetchAll(db, sql: "SELECT id FROM note_version WHERE note_id = ?", arguments: [noteID])
    }
    var rows: [VersionBody] = []
    for id in ids {
        rows.append(VersionBody(id: id, body: try await store.noteVersionBody(id: id)))
    }
    return rows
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
