import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct FolderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func folderID(_ store: LocalStore, named name: String) async throws -> String {
        let match = try await store.folders().first { $0.name == name }
        return try #require(match).id
    }

    private func folderOfNote(_ store: LocalStore, _ id: String) async throws -> String? {
        try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT folder_id FROM note WHERE id = ?", arguments: [id])
        }
    }

    private func isTrashed(_ store: LocalStore, _ id: String) async throws -> Bool {
        try await store.withDatabase { db in
            try Bool.fetchOne(
                db, sql: "SELECT trashed_at IS NOT NULL FROM note WHERE id = ?", arguments: [id]) ?? false
        }
    }

    @Test func duplicateSiblingInAnotherCaseThrowsAndWritesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        await #expect(throws: StoreError.invalidFolder) {
            try await store.createFolder(name: "work", parentID: nil, at: now)
        }
        await #expect(throws: StoreError.invalidFolder) {
            try await store.createFolder(name: "  WORK ", parentID: nil, at: now)
        }
        #expect(try await store.folders().map(\.name) == ["Work"])

        let work = try await folderID(store, named: "Work")
        try await store.createFolder(name: "work", parentID: work, at: now)
        try await store.renameFolder(id: work, name: "WORK", at: now)
        #expect(try await store.folders().count == 2)
    }

    @Test func nameRules() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let long = String(repeating: "a", count: 121)
        for name in [long, "a/b", "", "   "] {
            await #expect(throws: StoreError.invalidFolder) {
                try await store.createFolder(name: name, parentID: nil, at: now)
            }
        }
        try await store.createFolder(name: "  " + String(repeating: "b", count: 120) + "  ", parentID: nil, at: now)
        #expect(try await store.folders().map(\.name) == [String(repeating: "b", count: 120)])
        let id = try #require(try await store.folders().first).id
        await #expect(throws: StoreError.invalidFolder) {
            try await store.renameFolder(id: id, name: long, at: now)
        }
        await #expect(throws: StoreError.invalidFolder) {
            try await store.createFolder(name: "Orphan", parentID: "missing", at: now)
        }
    }

    @Test func moveIntoItselfOrADescendantThrows() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        try await store.createFolder(name: "Clients", parentID: work, at: now)
        let clients = try await folderID(store, named: "Clients")
        try await store.createFolder(name: "Acme", parentID: clients, at: now)
        let acme = try await folderID(store, named: "Acme")

        for target in [work, clients, acme] {
            await #expect(throws: StoreError.invalidFolder) {
                try await store.moveFolder(id: work, parentID: target, at: now)
            }
        }
        #expect(try await store.folders().first { $0.id == work }?.parentID == nil)

        try await store.moveFolder(id: acme, parentID: nil, at: now)
        #expect(try await store.folders().first { $0.id == acme }?.parentID == nil)
    }

    @Test func deleteKeepsNotesInTheParent() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        try await store.createFolder(name: "Clients", parentID: work, at: now)
        let clients = try await folderID(store, named: "Clients")
        try await store.createFolder(name: "Acme", parentID: clients, at: now)
        let acme = try await folderID(store, named: "Acme")
        let first = try await store.insertNote(title: "One", body: "one", createdAt: now)
        let second = try await store.insertNote(title: "Two", body: "two", createdAt: now)
        try await store.fileNotes(ids: [first, second], folderID: clients, at: now)

        try await store.deleteFolder(id: clients, at: now)

        #expect(try await folderOfNote(store, first) == work)
        #expect(try await folderOfNote(store, second) == work)
        #expect(try await !isTrashed(store, first))
        #expect(try await !isTrashed(store, second))
        let folders = try await store.folders()
        #expect(!folders.contains { $0.id == clients })
        #expect(folders.first { $0.id == acme }?.parentID == work)
        #expect(try await store.libraryRows(.note).count == 2)
    }

    @Test func deleteMovesATrashedNoteAndKeepsItInTrash() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        try await store.createFolder(name: "Clients", parentID: work, at: now)
        let clients = try await folderID(store, named: "Clients")
        let note = try await store.insertNote(title: "Old", body: "old", createdAt: now)
        try await store.fileNotes(ids: [note], folderID: clients, at: now)
        try await store.trashNote(id: note, at: now)

        try await store.deleteFolder(id: clients, at: now)

        #expect(try await folderOfNote(store, note) == work)
        #expect(try await isTrashed(store, note))

        try await store.deleteFolder(id: work, at: now)
        #expect(try await folderOfNote(store, note) == nil)
        #expect(try await isTrashed(store, note))
        #expect(try await store.folders().isEmpty)
    }

    @Test func deleteRefusesAChildNameTakenInTheParent() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        try await store.createFolder(name: "Archive", parentID: nil, at: now)
        try await store.createFolder(name: "archive", parentID: work, at: now)
        let note = try await store.insertNote(title: "Kept", body: "kept", createdAt: now)
        try await store.fileNotes(ids: [note], folderID: work, at: now)

        await #expect(throws: StoreError.invalidFolder) {
            try await store.deleteFolder(id: work, at: now)
        }
        #expect(try await store.folders().count == 3)
        #expect(try await folderOfNote(store, note) == work)
    }

    @Test func countsExcludeTrashedNotes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        let notes = [
            try await store.insertNote(title: "A", body: "a", createdAt: now),
            try await store.insertNote(title: "B", body: "b", createdAt: now),
            try await store.insertNote(title: "C", body: "c", createdAt: now),
        ]
        try await store.fileNotes(ids: notes, folderID: work, at: now)
        #expect(try await store.folders().first?.noteCount == 3)
        try await store.trashNote(id: notes[0], at: now)
        #expect(try await store.folders().first?.noteCount == 2)
        try await store.fileNotes(ids: [notes[1]], folderID: nil, at: now)
        #expect(try await store.folders().first?.noteCount == 1)
    }

    @Test func fileNotesRefusesUnknownTargets() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let note = try await store.insertNote(title: "A", body: "a", createdAt: now)
        await #expect(throws: StoreError.invalidFolder) {
            try await store.fileNotes(ids: [note], folderID: "missing", at: now)
        }
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        await #expect(throws: StoreError.invalidJournal) {
            try await store.fileNotes(ids: [note, "missing"], folderID: work, at: now)
        }
        #expect(try await folderOfNote(store, note) == nil)
    }

    @Test func libraryRowsCarryTheFolderID() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await store.createFolder(name: "Work", parentID: nil, at: now)
        let work = try await folderID(store, named: "Work")
        let filed = try await store.insertNote(title: "Filed", body: "f", createdAt: now)
        let loose = try await store.insertNote(title: "Loose", body: "l", createdAt: now)
        try await store.fileNotes(ids: [filed], folderID: work, at: now)

        let rows = try await store.libraryRows(.note)
        #expect(rows.first { $0.id == filed }?.folderID == work)
        #expect(rows.first { $0.id == loose }?.folderID == nil)
        #expect(rows.allSatisfy { $0.tagIDs.isEmpty })

        let tagIDs = ["b-tag", "a-tag"]
        try await store.withWrite { db in
            for tag in tagIDs {
                try db.execute(
                    sql: "INSERT INTO tag (id, path, path_key, created_at) VALUES (?, ?, ?, '2026-01-01T00:00:00Z')",
                    arguments: [tag, tag, tag])
                try db.execute(sql: "INSERT INTO note_tag (note_id, tag_id) VALUES (?, ?)", arguments: [filed, tag])
            }
        }
        #expect(try await store.libraryRows(.note).first { $0.id == filed }?.tagIDs == ["a-tag", "b-tag"])
    }
}
