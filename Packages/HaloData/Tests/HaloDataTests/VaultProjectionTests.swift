import Foundation
import Testing

@testable import HaloData

/// Task 4.1's remaining clauses over the shared derived-data generation boundary: an explicit Redact around the
/// final fence, and the WAL lifetime of a bounded projection read. Memory pressure is not asserted here: this
/// boundary has no path that sheds work, and whether it gets one is the lead's to decide (tasks.md 4.1).
@Suite struct VaultProjectionTests {
    /// Meetings are outside both vault outputs (D6, D8), so the assertion is the boundary itself: an erasure that
    /// Halo promises is final must revoke a projection prepared before it, and its staged plaintext must never
    /// reach the visible output.
    @Test func redactionRevokesAPendingProjectionAndItsStagedBytes() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        _ = try await store.createNote(title: "Eligible", body: "still exportable", at: now)
        let meeting = try await finishedMeeting(store, at: now, seconds: 2)
        let secret = "repealableorchid"
        try await store.replaceSegments(
            meetingID: meeting, track: .me,
            with: [
                .init(startMs: 900, endMs: 995, text: "Keep"),
                .init(startMs: 995, endMs: 1_005, text: secret),
            ], engine: "test", ms: 1)
        let selected = try #require(try await store.meetingSegments(id: meeting).first { $0.text == secret })

        // A whole page of the projection is read before the fence, as an export does.
        let projected = try await store.vaultNoteExportPage()
        #expect(projected.map(\.title) == ["Eligible"])
        let token = try await store.vaultExportGeneration()
        let staged = fixture.support.appending(path: "staged-projection")
        let visible = fixture.support.appending(path: "visible-projection")
        try Data(secret.utf8).write(to: staged)

        try await store.redactMeetingSegment(meetingID: meeting, segmentID: selected.id)
        await #expect(throws: VaultExportError.invalidated) {
            try await store.publishVaultExport(generation: token) {
                try FileManager.default.moveItem(at: staged, to: visible)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: visible.path))
        #expect(try await store.meetingSegments(id: meeting).map(\.text) == ["Keep"])
        // Only a projection read after the erasure may publish, and it still carries the surviving note.
        let fresh = try await store.vaultExportGeneration()
        #expect(fresh != token)
        let restaged = fixture.support.appending(path: "restaged-projection")
        let bodies = try await store.vaultNoteExportPage().map(\.body)
        try Data(bodies.joined().utf8).write(to: restaged)
        try await store.publishVaultExport(generation: fresh) {
            try FileManager.default.moveItem(at: restaged, to: visible)
        }
        #expect(try String(contentsOf: visible, encoding: .utf8) == "still exportable")
        await store.close()
    }

    /// A projection reads in bounded pages without holding a write transaction or a lasting version pin, so a full
    /// `wal_checkpoint(TRUNCATE)` succeeds between the generation and its publication and leaves no frames behind.
    @Test func boundedProjectionReadsWriteNothingAndPinNoWalFrames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let wal = URL(filePath: fixture.databaseURL.path + "-wal")
        func walBytes() -> Int { fileSize(wal) }

        var ids: [String] = []
        for index in 0..<4 {
            let id = try await store.createNote(title: "Note \(index)", body: "body \(index)", at: now)
            _ = try await store.commitNote(
                id: id, title: "Note \(index)", body: "edited \(index)", author: .owner,
                at: now.addingTimeInterval(Double(index + 1)))
            ids.append(id)
        }
        try await store.addAttachment(
            noteID: try #require(ids.first), name: "map.pdf", contentType: "application/pdf",
            data: Data("%PDF-1.7".utf8), taint: .thirdParty, at: now)
        // The instrument is live: those commits left frames in the write-ahead log.
        #expect(walBytes() > 0)

        let token = try await store.vaultExportGeneration()
        let beforeReads = walBytes()
        var cursor: String?
        var seen: [String] = []
        repeat {
            let page = try await store.vaultNoteExportPage(after: cursor, limit: 2)
            seen += page.map(\.id)
            cursor = page.count == 2 ? page.last?.id : nil
        } while cursor != nil
        #expect(seen == ids.sorted())
        _ = try await store.vaultNoteVersionExportPage(limit: 2)
        _ = try await store.vaultNativeAttachmentExportPage(limit: 2)
        _ = try await store.vaultFolderExportPage(limit: 2)
        // Reading a projection is not a write.
        #expect(walBytes() == beforeReads)
        #expect(try await store.vaultExportGeneration() == token)

        // No page left a snapshot pinned, so the log truncates completely.
        let counts = try await store.walTruncateCounts()
        #expect(counts == (walFrameCount: 0, checkpointedFrameCount: 0))
        #expect(walBytes() == 0)

        // Checkpointing is maintenance, not a mutation: the projection is still eligible.
        let staged = fixture.support.appending(path: "staged-wal")
        let visible = fixture.support.appending(path: "visible-wal")
        try Data("projection".utf8).write(to: staged)
        try await store.publishVaultExport(generation: token) {
            try FileManager.default.moveItem(at: staged, to: visible)
        }
        #expect(try Data(contentsOf: visible) == Data("projection".utf8))

        // And a commit after the checkpoint still revokes it.
        _ = try await store.commitNote(
            id: try #require(ids.first), title: "Note 0", body: "after checkpoint", author: .owner,
            at: now.addingTimeInterval(100))
        try FileManager.default.removeItem(at: visible)
        await #expect(throws: VaultExportError.invalidated) {
            try await store.publishVaultExport(generation: token) {
                Issue.record("Published a projection revoked after the checkpoint")
            }
        }
        await store.close()
    }
}
