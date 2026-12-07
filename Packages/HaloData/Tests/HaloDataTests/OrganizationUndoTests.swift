import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct OrganizationUndoTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func undoOfAThreeNoteMoveRestoresEachPreviousFolder() async throws {
        try await withStore { store in
            let inbox = try await folder(store, "Inbox", parent: nil, at: now)
            let ideas = try await folder(store, "Ideas", parent: nil, at: now)
            let clients = try await folder(store, "Clients", parent: nil, at: now)
            let first = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let second = try await store.insertNote(title: "b", body: "b", createdAt: now)
            let third = try await store.insertNote(title: "c", body: "c", createdAt: now)
            try await store.fileNotes(ids: [first], folderID: inbox, at: now)
            try await store.fileNotes(ids: [second], folderID: ideas, at: now)
            let sets = try await changeSetCount(store)
            let move = try #require(try await store.fileNotes(ids: [first, second, third], folderID: clients, at: now))
            #expect(try await changeSetCount(store) == sets + 1)
            #expect(try await folderOf(store, first) == clients)

            let result = try await store.undoChangeSet(id: move, at: now)
            #expect(result.state == .undone)
            #expect(result.keptFields.isEmpty)
            #expect(try await folderOf(store, first) == inbox)
            #expect(try await folderOf(store, second) == ideas)
            #expect(try await folderOf(store, third) == nil)
        }
    }

    /// Filing notes into the folder they are in, or tagging notes that have the tag, changes nothing and records
    /// nothing, so there is nothing to undo.
    @Test func aFilingOrTaggingThatChangesNothingRecordsNothing() async throws {
        try await withStore { store in
            let clients = try await folder(store, "Clients", parent: nil, at: now)
            let note = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let sets = try await changeSetCount(store)
            #expect(try await store.fileNotes(ids: [note], folderID: nil, at: now) == nil)
            try await store.fileNotes(ids: [note], folderID: clients, at: now)
            try await store.tagNotes(ids: [note], path: "review", at: now)
            let review = try #require(try await store.tags().first).id
            let after = try await changeSetCount(store)
            #expect(after == sets + 2)
            #expect(try await store.fileNotes(ids: [note], folderID: clients, at: now) == nil)
            #expect(try await store.tagNotes(ids: [note], path: "Review", at: now) == nil)
            let other = try await store.insertNote(title: "b", body: "b", createdAt: now)
            #expect(try await store.untagNotes(ids: [other], tagID: review, at: now) == nil)
            #expect(try await changeSetCount(store) == after + 1)
        }
    }

    @Test func aLaterMoveIsKeptAndReported() async throws {
        try await withStore { store in
            let clients = try await folder(store, "Clients", parent: nil, at: now)
            let archive = try await folder(store, "Archive", parent: nil, at: now)
            let note = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let first = try #require(try await store.fileNotes(ids: [note], folderID: clients, at: now))
            try await store.fileNotes(ids: [note], folderID: archive, at: now)
            let result = try await store.undoChangeSet(id: first, at: now)
            #expect(result.state == .undone)
            #expect(result.keptFields.contains("folder"))
            #expect(try await folderOf(store, note) == archive)
        }
    }

    @Test func undoOfAFolderDeletionBringsItAndItsNotesBack() async throws {
        try await withStore { store in
            let work = try await folder(store, "Work", parent: nil, at: now)
            let clients = try await folder(store, "Clients", parent: work, at: now)
            let sub = try await folder(store, "Sub", parent: clients, at: now)
            let kept = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let trashed = try await store.insertNote(title: "b", body: "b", createdAt: now)
            try await store.fileNotes(ids: [kept, trashed], folderID: clients, at: now)
            try await store.trashNote(id: trashed, at: now)
            let deletion = try await store.deleteFolder(id: clients, at: now)
            #expect(try await folderOf(store, trashed) == work)

            let result = try await store.undoChangeSet(id: deletion, at: now)
            #expect(result.keptFields.isEmpty)
            let back = try #require(try await store.folders().first { $0.id == clients })
            #expect(back.name == "Clients")
            #expect(back.parentID == work)
            #expect(try await folderOf(store, kept) == clients)
            #expect(try await folderOf(store, trashed) == clients)
            #expect(try await isTrashed(store, trashed))
            #expect(try await store.folders().first { $0.id == sub }?.parentID == clients)
        }
    }

    @Test func aRecreatedFolderGoesToTheTopLevelWhenItsParentIsGone() async throws {
        try await withStore { store in
            let work = try await folder(store, "Work", parent: nil, at: now)
            let clients = try await folder(store, "Clients", parent: work, at: now)
            let deletion = try await store.deleteFolder(id: clients, at: now)
            try await store.deleteFolder(id: work, at: now)
            _ = try await store.undoChangeSet(id: deletion, at: now)
            let back = try #require(try await store.folders().first { $0.id == clients })
            #expect(back.parentID == nil)
            #expect(back.name == "Clients")
        }
    }

    @Test func undoOfARenamedNestedFolderCreationKeepsItWhereItIs() async throws {
        try await withStore { store in
            let work = try await folder(store, "Work", parent: nil, at: now)
            try await store.createFolder(name: "A", parentID: work, at: now)
            let creation = try await latestSet(store)
            let nested = try #require(try await store.folders().first { $0.name == "A" }).id
            try await store.renameFolder(id: nested, name: "B", at: now)

            let result = try await store.undoChangeSet(id: creation, at: now)
            #expect(result.state == .undone)
            #expect(result.keptFields == ["name"])
            let kept = try #require(try await store.folders().first { $0.id == nested })
            #expect(kept.name == "B")
            #expect(kept.parentID == work)
        }
    }

    @Test func undoOfAFortyEightNoteTagRemovesItFromAll() async throws {
        try await withStore { store in
            var notes: [String] = []
            for index in 0..<48 {
                notes.append(try await store.insertNote(title: "n\(index)", body: "b", createdAt: now))
            }
            let sets = try await changeSetCount(store)
            let tagging = try #require(try await store.tagNotes(ids: notes, path: "review", at: now))
            #expect(try await changeSetCount(store) == sets + 1)
            #expect(try await store.tags().first?.noteCount == 48)
            #expect(try await store.changeMessage(id: tagging) == "Tagged 48 notes with #review")

            let result = try await store.undoChangeSet(id: tagging, at: now)
            #expect(result.keptFields.isEmpty)
            #expect(try await membershipCount(store) == 0)
            #expect(try await store.tags().isEmpty)
        }
    }

    @Test func aPurgedMemberTombstonesTheSet() async throws {
        try await withStore { store in
            let first = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let second = try await store.insertNote(title: "b", body: "b", createdAt: now)
            let third = try await store.insertNote(title: "c", body: "c", createdAt: now)
            let tagging = try #require(try await store.tagNotes(ids: [first, second, third], path: "review", at: now))
            try await store.deleteNoteNow(id: third)

            let result = try await store.undoChangeSet(id: tagging, at: now)
            #expect(result.state == .tombstone)
            #expect(result.recordedChangeSetID == nil)
            #expect(result.unavailableReason == "This change can't be undone because a note in it was erased.")
            let tag = try #require(try await store.tags().first)
            #expect(tag.path == "review")
            #expect(tag.noteCount == 2)
        }
    }

    @Test func undoOfATagRenameRestoresBothPaths() async throws {
        try await withStore { store in
            let first = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let second = try await store.insertNote(title: "b", body: "b", createdAt: now)
            try await store.tagNotes(ids: [first], path: "project", at: now)
            try await store.tagNotes(ids: [second], path: "project/halo", at: now)
            let project = try #require(try await store.tags().first { $0.path == "project" })
            let rename = try await store.renameTag(id: project.id, path: "work", at: now)
            #expect(try await store.tags().map(\.path) == ["work", "work/halo"])
            #expect(try await store.changeMessage(id: rename) == "Renamed a tag to #work")

            let result = try await store.undoChangeSet(id: rename, at: now)
            #expect(result.keptFields.isEmpty)
            #expect(try await store.tags().map(\.path) == ["project", "project/halo"])
            #expect(try await store.tags().map(\.noteCount) == [1, 1])
        }
    }

    @Test func undoOfATagDeletionRestoresItsMemberships() async throws {
        try await withStore { store in
            let first = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let second = try await store.insertNote(title: "b", body: "b", createdAt: now)
            try await store.tagNotes(ids: [first, second], path: "review", at: now)
            let review = try #require(try await store.tags().first)
            let deletion = try await store.deleteTag(id: review.id, at: now)
            #expect(try await membershipCount(store) == 0)
            #expect(try await store.changeMessage(id: deletion) == "Deleted a tag")

            _ = try await store.undoChangeSet(id: deletion, at: now)
            #expect(try await store.tags() == [TagRow(id: review.id, path: "review", noteCount: 2)])
        }
    }

    @Test func messagesUseLiveNamesAndFallBackWhenTheFolderIsGone() async throws {
        try await withStore { store in
            let clients = try await folder(store, "Clients", parent: nil, at: now)
            var notes: [String] = []
            for index in 0..<3 {
                notes.append(try await store.insertNote(title: "n\(index)", body: "b", createdAt: now))
            }
            let move = try #require(try await store.fileNotes(ids: notes, folderID: clients, at: now))
            #expect(try await store.changeMessage(id: move) == "Moved 3 notes to Clients")
            let refs = try await messageRefs(store, id: move)
            #expect(!refs.contains("Clients"))

            let deletion = try await store.deleteFolder(id: clients, at: now)
            #expect(try await store.changeMessage(id: deletion) == "Deleted a folder")
            try await store.runRetention(at: now.addingTimeInterval(StoreTime.retentionSeconds))
            #expect(try await store.changeMessage(id: move) == "Moved 3 notes")
        }
    }

    @Test func redoReappliesAMove() async throws {
        try await withStore { store in
            let clients = try await folder(store, "Clients", parent: nil, at: now)
            let note = try await store.insertNote(title: "a", body: "a", createdAt: now)
            let move = try #require(try await store.fileNotes(ids: [note], folderID: clients, at: now))
            let undo = try await store.undoChangeSet(id: move, at: now)
            #expect(try await folderOf(store, note) == nil)
            let redo = try await store.undoChangeSet(id: try #require(undo.recordedChangeSetID), at: now)
            #expect(redo.state == .undone)
            #expect(try await folderOf(store, note) == clients)
            _ = try await store.undoChangeSet(id: try #require(redo.recordedChangeSetID), at: now)
            #expect(try await folderOf(store, note) == nil)
        }
    }

    @Test func trashAndRestoreUndo() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: "a", body: "a", createdAt: now)
            try await store.trashNote(id: note, at: now)
            let trash = try await latestSet(store)
            _ = try await store.undoChangeSet(id: trash, at: now)
            #expect(try await !isTrashed(store, note))
        }
    }

    @Test func aSingleNoteEditStillUndoesWithTheOlderRefs() async throws {
        try await withStore { store in
            let note = try await store.insertNote(title: "t", body: "alpha\n", createdAt: now)
            let edit = try await store.commitNote(
                id: note, title: "t", body: "alpha\nbeta\n", author: .owner, at: now)
            #expect(try await messageRefs(store, id: edit) == "[{\"kind\":\"note\",\"id\":\"\(note)\"}]")
            let result = try await store.undoChangeSet(id: edit, at: now)
            #expect(result.state == .undone)
            #expect(try await store.noteBody(id: note) == "alpha\n")
            #expect(try await store.changeMessage(id: edit) == "Edited a note \"t\"")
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

private func folder(_ store: LocalStore, _ name: String, parent: String?, at time: Date) async throws -> String {
    try await store.createFolder(name: name, parentID: parent, at: time)
    let match = try await store.folders().first { $0.name == name && $0.parentID == parent }
    return try #require(match).id
}

private func folderOf(_ store: LocalStore, _ id: String) async throws -> String? {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT folder_id FROM note WHERE id = ?", arguments: [id])
    }
}

private func isTrashed(_ store: LocalStore, _ id: String) async throws -> Bool {
    try await store.withDatabase { db in
        try Bool.fetchOne(db, sql: "SELECT trashed_at IS NOT NULL FROM note WHERE id = ?", arguments: [id]) ?? false
    }
}

private func changeSetCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM change_set") ?? 0 }
}

private func membershipCount(_ store: LocalStore) async throws -> Int {
    try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM note_tag") ?? 0 }
}

private func messageRefs(_ store: LocalStore, id: String) async throws -> String {
    try await store.withDatabase { db in
        try String.fetchOne(db, sql: "SELECT message_refs FROM change_set WHERE id = ?", arguments: [id]) ?? ""
    }
}

private func latestSet(_ store: LocalStore) async throws -> String {
    try await store.withDatabase { db in
        guard let id = try String.fetchOne(db, sql: "SELECT id FROM change_set ORDER BY seq DESC LIMIT 1")
        else { throw StoreError.invalidJournal }
        return id
    }
}
