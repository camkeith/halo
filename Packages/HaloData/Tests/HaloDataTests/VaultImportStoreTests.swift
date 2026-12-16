import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultImportStoreTests {
    private func entry(
        _ id: String, source: String = "batch", title: String? = nil, body: String = "",
        folders: [String] = [], clipping: Bool = false, occurrences: [VaultImportNote.Occurrence] = []
    ) -> VaultImportNote {
        VaultImportNote(
            sourceID: source, entryID: "entry-\(id)", noteID: id, title: title ?? id, body: body,
            folders: folders, clipping: clipping, occurrences: occurrences)
    }

    @Test func removedSourceCannotBeRecreatedByNextEntryOrRetry() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let first = entry("first")
            try await store.importVaultNote(first, at: Date())
            try await store.withWrite { db in
                try db.execute(sql: "DELETE FROM source WHERE id = 'batch'")
            }
            for note in [entry("next"), first] {
                await #expect(throws: StoreError.conflict) {
                    try await store.importVaultNote(note, at: Date())
                }
            }
            await #expect(throws: StoreError.conflict) { try await store.finishVaultImport(sourceID: "batch") }
            #expect(try await store.vaultImportStatuses().isEmpty)
            #expect(try await store.noteVersionID(id: "next") == nil)
        }
    }

    @Test func finishedSourceReportsOnlyCommittedMembersAndRefusesWrites() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let note = entry("first")
            try await store.importVaultNote(note, at: Date())
            try await store.importVaultNote(note, at: Date())
            try await store.withWrite { db in
                try db.execute(
                    sql: "INSERT INTO source_asset VALUES ('a','batch','asset','board.base','base',1,'sha',X'02')")
            }
            try await store.finishVaultImport(sourceID: "batch")
            for next in [note, entry("next")] {
                await #expect(throws: StoreError.conflict) {
                    try await store.importVaultNote(next, at: Date())
                }
            }
            #expect(
                try await store.vaultImportStatuses() == [
                    VaultImportStatus(sourceID: "batch", complete: true, noteCount: 1, assetCount: 1)
                ])
        }
    }

    @Test func retryPreservesVersionFolderAndForeignOrigin() async throws {
        try await withIndexedStore { store, indexer in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            _ = try await store.createFolder(name: "Inbox", parentID: nil, at: Date())
            let note = entry("a", body: "🌲 Redwoods", folders: ["inbox", "Trees"], clipping: true)
            try await store.importVaultNote(note, at: Date())
            let version = try #require(try await store.noteVersionID(id: "a"))
            try await store.importVaultNote(note, at: Date())
            try await store.importVaultNote(entry("b", folders: ["Inbox", "trees"]), at: Date())
            #expect(try await store.noteVersionID(id: "a") == version)
            let folders = try await store.folders()
            #expect(folders.count == 2)
            let parent = try #require(folders.first { $0.name == "Inbox" })
            #expect(folders.first { $0.parentID == parent.id }?.noteCount == 2)
            #expect(try await store.search(.note, query: "Redwoods") == ["a"])
            #expect(try await store.noteTaintRuns(id: "a") == [TaintRun(start: 0, end: 11, label: .thirdParty)])
            let provenance = try await store.withDatabase { db in
                try Data.fetchOne(
                    db,
                    sql: """
                        SELECT v.provenance FROM source_version v JOIN source_item i ON i.note_id = v.note_id
                        WHERE i.clipping = 1 AND v.version_id = ?
                        """, arguments: [version])
            }
            #expect(provenance == Data(TaintLabel.thirdParty.rawValue.utf8))
            #expect(!indexer.calls.contains { $0.insideWrite })
        }
    }

    @Test func cancelledEntryLeavesNoMembershipAndCanRetry() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let note = entry("cancelled", body: "retry")
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await store.importVaultNote(note, at: Date())
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try await store.noteVersionID(id: note.noteID) == nil)
            try await store.importVaultNote(note, at: Date())
            #expect(try await store.noteBody(id: note.noteID) == "retry")
        }
    }

    @Test func aDifferentSourceCannotSatisfyThePendingID() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let origin = entry(
                "origin", body: "[[Target]]",
                occurrences: [
                    .init(targetRange: NSRange(location: 2, length: 6), targetNoteID: "target")
                ])
            try await store.importVaultNote(origin, at: Date())
            try await store.beginVaultImport(sourceID: "other", at: Date())
            try await store.importVaultNote(entry("target", source: "other"), at: Date())
            try await store.reindexNote(id: origin.noteID)
            #expect(try await store.outgoingLinks(noteID: origin.noteID).isEmpty)
            let sameSource = entry("later", source: "other", body: "[[Target]]", occurrences: origin.occurrences)
            try await store.importVaultNote(sameSource, at: Date())
            #expect(try await store.backlinks(noteID: "target").map(\.sourceNoteID) == ["later"])
        }
    }

    @Test func titleCollisionRollsBackMembershipAndFolders() async throws {
        try await withIndexedStore { store, _ in
            try await store.beginVaultImport(sourceID: "batch", at: Date())
            let original = try await store.createNote(title: "Existing", body: "untouched", at: Date())
            await #expect(throws: StoreError.titleTaken) {
                try await store.importVaultNote(entry("new", title: "existing", folders: ["New"]), at: Date())
            }
            #expect(try await store.folders().isEmpty)
            #expect(try await store.noteBody(id: original) == "untouched")
            let count = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM source_item")
            }
            #expect(count == 0)
        }
    }

    @Test func onlyPlannedOccurrencePromotesAcrossReopenRenameAndReindex() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        try await first.beginVaultImport(sourceID: "batch", at: Date())
        await first.setNoteIndexer(FakeNoteIndexer())
        let ambient = try await first.createNote(title: "Name", at: Date())
        let note = entry(
            "origin", body: "[[Name]] [[Name]] [[Missing]]",
            occurrences: [
                .init(targetRange: NSRange(location: 2, length: 4), targetNoteID: "planned"),
                .init(targetRange: NSRange(location: 11, length: 4), targetNoteID: nil),
                .init(targetRange: NSRange(location: 20, length: 7), targetNoteID: nil),
            ])
        try await first.importVaultNote(note, at: Date())
        try await first.reindexNote(id: note.noteID)
        #expect(try await first.outgoingLinks(noteID: note.noteID).isEmpty)
        await first.close()

        let store = fixture.store()
        try await store.open()
        #expect(
            try await store.vaultImportStatuses() == [
                VaultImportStatus(sourceID: "batch", complete: false, noteCount: 1, assetCount: 0)
            ])
        let indexer = FakeNoteIndexer()
        indexer.watch(store)
        await store.setNoteIndexer(indexer)
        try await store.importVaultNote(note, at: Date())
        let alias = try await store.createNote(title: "Other", body: "---\naliases: Missing\n---\n", at: Date())
        #expect(try await store.outgoingLinks(noteID: note.noteID).isEmpty)
        try await store.importVaultNote(entry("planned"), at: Date())
        #expect(try await store.backlinks(noteID: "planned").map(\.sourceNoteID) == [note.noteID])
        _ = try await store.commitNote(id: "planned", title: "Renamed", body: "", author: .owner, at: Date())
        try await store.reindexNote(id: note.noteID)
        #expect(try await store.outgoingLinks(noteID: note.noteID).map(\.targetNoteID) == ["planned"])
        #expect(try await store.backlinks(noteID: ambient).isEmpty)
        #expect(try await store.backlinks(noteID: alias).isEmpty)
        let native = try await store.createNote(title: "Native", body: "[[Name]]", at: Date())
        #expect(try await store.backlinks(noteID: ambient).map(\.sourceNoteID) == [native])
        #expect(!indexer.calls.contains { $0.insideWrite })
        await store.close()
    }
}
