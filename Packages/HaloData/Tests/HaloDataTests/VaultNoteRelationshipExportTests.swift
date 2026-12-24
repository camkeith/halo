import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct VaultNoteRelationshipExportTests {
    @Test func emptyRangeKeepsOnlyTheReferencedPictureWhileVisible() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        let note = try await store.createNote(title: "Pictures", at: time)
        for name in ["map.png", "unused.png"] {
            _ = try await store.addAttachment(
                noteID: note, name: name, contentType: "image/png", data: Data([1]), taint: .firstParty, at: time)
        }
        _ = try await store.commitNote(
            id: note, title: "Pictures", body: "![[map.png]]", author: .owner, at: time.addingTimeInterval(1))
        let version = try #require(try await store.noteVersionID(id: note))
        try await store.write { db in
            try db.execute(
                sql: "UPDATE edge_evidence SET span_end = span_start WHERE episode_id = ?", arguments: [version])
        }
        #expect(try await store.vaultNoteLinkExportPage().isEmpty)
        #expect(try await store.vaultNativeAttachmentExportPage(currentOnly: true).map(\.name) == ["map.png"])
        _ = try await store.trashNote(id: note, at: time.addingTimeInterval(2))
        #expect(try await store.vaultNativeAttachmentExportPage().isEmpty)
    }

    @Test func exportReadsAnExistingAttachmentAboveTheImportLimit() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        let note = try await store.createNote(title: "Existing attachment", at: time)
        let bytes = Data(repeating: 0xa3, count: LocalStore.vaultImportAssetByteLimit + 1)
        let name = try await store.addAttachment(
            noteID: note, name: "existing.pdf", contentType: "application/pdf", data: bytes, taint: .firstParty,
            at: time)
        _ = try await store.commitNote(
            id: note, title: "Existing attachment", body: "![[\(name)]]", author: .owner, at: time.addingTimeInterval(1)
        )
        let row = try #require(try await store.vaultNativeAttachmentExportPage().first)
        #expect(try await store.vaultNativeAttachmentBytes(id: row.id) == bytes)
        await store.close()
    }

    @Test func projectsOnlyResolvedVersionEvidenceAndRetainedPayloads() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        let target = try await store.createNote(title: "Target", at: time)
        let trash = try await store.createNote(title: "Trash", at: time)
        let source = try await store.createNote(title: "Source", at: time)
        let payload = Data([0, 0xF0, 0xFF, 0x0D, 0x0A])
        let image = try await store.addAttachment(
            noteID: trash, name: "image.png", contentType: "image/png", data: payload, taint: .thirdParty, at: time)
        _ = try await store.addAttachment(
            noteID: source, name: "transient.png", contentType: "image/png", data: payload, taint: .thirdParty,
            at: time)
        let firstBody = "🧭 [[Target#Heading]] ![[\(image)]] [[Missing]] [[Trash]]"
        _ = try await store.commitNote(
            id: source, title: "Source", body: firstBody, author: .owner, at: time.addingTimeInterval(1))
        let first = try #require(try await store.noteVersionID(id: source))
        _ = try await store.commitNote(
            id: source, title: "Source", body: "[[Target]]", author: .owner, at: time.addingTimeInterval(2))
        let current = try #require(try await store.noteVersionID(id: source))
        _ = try await store.trashNote(id: trash, at: time.addingTimeInterval(3))

        let page = try await store.vaultNoteLinkExportPage(limit: 1)
        let cursor = try #require(page.first?.cursor)
        let links = page + (try await store.vaultNoteLinkExportPage(after: cursor))
        #expect(links.count == 3)
        #expect(links.allSatisfy { $0.noteID == source })
        #expect(links.filter { $0.targetNoteID == target }.count == 2)
        let anchored = try #require(links.first { $0.anchor == "Heading" })
        #expect(anchored.versionID == first)
        #expect(anchored.start == "🧭 ".utf16.count)
        #expect(anchored.end == "🧭 [[Target#Heading]]".utf16.count)
        #expect(anchored.taint == "first-party")
        let active = try await store.vaultNoteLinkExportPage(noteID: source, currentOnly: true)
        #expect(active.map(\.versionID) == [current])
        #expect(try await store.vaultNoteLinkExportPage(noteID: target).isEmpty)

        let attachments = try await store.vaultNativeAttachmentExportPage()
        let asset = try #require(attachments.first)
        #expect(attachments.count == 1)
        #expect(asset.noteID == source)
        #expect(asset.name == image)
        #expect(asset.taint == "third-party")
        #expect(asset.byteCount == payload.count)
        #expect(links.first { $0.type == "EMBEDS" }?.targetAttachmentID == asset.id)
        #expect(try await store.vaultNativeAttachmentExportPage(currentOnly: true).isEmpty)
        #expect(try await store.vaultNativeAttachmentExportPage(after: asset.id).isEmpty)
        #expect(try await store.vaultNativeAttachmentBytes(id: asset.id) == payload)
        let encoded = try JSONEncoder().encode(links)
        let output = String(decoding: encoded, as: UTF8.self)
        for excluded in ["cursor", "edgeID", "observedAt", "Missing", "Trash"] {
            #expect(!output.contains(excluded))
        }
    }

    /// 0.0.2 recorded some links with an empty range or at another link. Only the full set of rows shows that.
    @Test func everyRecordedLinkOfAVersionIsRead() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let time = Date()
        let target = try await store.createNote(title: "Target", at: time)
        let trash = try await store.createNote(title: "Trash", at: time)
        let deleted = try await store.createNote(title: "Deleted", at: time)
        await store.setNoteIndexer(
            FixedLinks(places: [
                ("target", 7, 7), ("target", 7, 26), ("missing", 27, 40), ("trash", 41, 50), ("deleted", 51, 60),
            ]))
        let source = try await store.createNote(title: "Source", body: "first", at: time)
        let version = try #require(try await store.noteVersionID(id: source))
        _ = try await store.trashNote(id: trash, at: time)
        try await store.deleteNoteNow(id: deleted)
        _ = try await store.commitNote(id: source, title: "Source", body: "second", author: .owner, at: time)

        let recorded = try await store.vaultRecordedLinks(versionID: version)
        #expect(
            recorded.links.map(\.range) == [
                NSRange(location: 7, length: 0), NSRange(location: 7, length: 19), NSRange(location: 27, length: 13),
                NSRange(location: 41, length: 9), NSRange(location: 51, length: 9),
            ])
        #expect(recorded.links.map(\.targetNoteID) == [target, target, nil, nil, nil])
        #expect(recorded.reviewed.isEmpty)
        #expect(try await store.vaultRecordedLinks(versionID: "none") == VaultRecordedLinks(links: [], reviewed: []))
        // Export Everything still lists only the links that have a place and a target.
        let listed = try await store.vaultNoteLinkExportPage().filter { $0.versionID == version }
        #expect(listed.map(\.start) == [7] && listed.map(\.end) == [26])
    }

    private struct FixedLinks: NoteIndexing {
        let places: [(key: String, start: Int, end: Int)]

        func index(title: String, body: String) -> NoteIndexInput {
            var input = NoteIndexInput()
            input.links = places.map {
                IndexedLink(kind: .link, targetText: $0.key, targetKey: $0.key, start: $0.start, end: $0.end)
            }
            return input
        }
    }

    @Test func includesOnlyReviewedSidecarsOfLiveNotesWhenOwnershipTableExists() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let time = Date()
        let source = try await store.createNote(title: "Live reviewed note", at: time)
        let trash = try await store.createNote(title: "Trashed reviewed note", at: time)
        let payload = Data([1, 2, 3])
        for (name, owner) in [("approved.pdf", trash), ("trashed.pdf", trash), ("non-sidecar.pdf", source)] {
            _ = try await store.addAttachment(
                noteID: owner, name: name, contentType: "application/pdf", data: payload, taint: .thirdParty, at: time)
        }
        _ = try await store.trashNote(id: trash, at: time)
        #expect(try await store.vaultNativeAttachmentExportPage().isEmpty)
        try await store.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE IF NOT EXISTS source_attachment (
                      note_id TEXT NOT NULL, attachment_id TEXT NOT NULL, sidecar INTEGER
                    );
                    INSERT INTO source (id, kind, display_label, created_at, status)
                      VALUES ('review', 'markdown', 'Markdown', 'ts', 'complete');
                    INSERT INTO source_item (source_id, note_id, entry_id, clipping)
                      VALUES ('review', ?, 'live', 0), ('review', ?, 'trashed', 0);
                    INSERT INTO source_attachment SELECT ?, id, 1 FROM attachment WHERE name = 'approved.pdf';
                    INSERT INTO source_attachment SELECT ?, id, 1 FROM attachment WHERE name = 'trashed.pdf';
                    INSERT INTO source_attachment SELECT ?, id, 0 FROM attachment WHERE name = 'non-sidecar.pdf';
                    """, arguments: [source, trash, source, trash, source])
        }
        let assets = try await store.vaultNativeAttachmentExportPage(currentOnly: true)
        #expect(assets.map(\.name) == ["approved.pdf"])
        #expect(assets.map(\.noteID) == [source])
    }
}
