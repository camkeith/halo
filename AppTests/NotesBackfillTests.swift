import Foundation
import HaloData
import HaloNotes
import Testing

@testable import Halo

/// The launch backfill (add-notes-editor D6, D13): notes from before this change are indexed, and tag index rows
/// their text lacks move into front matter.
@Suite @MainActor struct NotesBackfillTests {
    /// Notes last written with no indexer, as before this change: index rows a note's text lacks (a tag the
    /// library's provisional index held, here left from an earlier text) and text the index never read (a link).
    private func olderLibrary(_ rig: NotesRig) async throws -> (tagged: String, plain: String) {
        let tagged = try await rig.store.insertNote(
            title: "Q1 plan", body: "Goals #review", createdAt: NotesRig.day(1, 9, 0))
        let plain = try await rig.store.insertNote(title: "Links", body: "See #idea", createdAt: NotesRig.day(2, 9, 0))
        await rig.store.setNoteIndexer(nil)
        try await rig.store.commitNote(
            id: tagged, title: "Q1 plan", body: "Goals", author: .owner, at: NotesRig.day(3, 9, 0))
        try await rig.store.commitNote(
            id: plain, title: "Links", body: "See [[Q1 plan]] #idea", author: .owner, at: NotesRig.day(3, 9, 1))
        await rig.store.setNoteIndexer(NoteIndexAdapter())
        return (tagged, plain)
    }

    @Test func existingIndexRowsMoveIntoText() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let (tagged, plain) = try await olderLibrary(rig)
        let pathsBefore = try await rig.store.tags().map(\.path)
        let plainVersions = try await rig.versionCount(plain)
        #expect(try await rig.store.notesNeedingIndex(limit: 10).count == 2)

        await NotesBackfill(store: rig.store, gate: rig.gate, now: { NotesRig.day(7, 9, 0) }).run()

        let body = try await rig.body(tagged)
        let frontMatterTags = HaloMarkdown.parse(body).tags.filter { $0.source == .frontMatter }.map(\.path)
        #expect(frontMatterTags == ["review"])
        #expect(body.hasSuffix("Goals"))
        // A note whose text already holds its tag is only reindexed: no new version.
        #expect(try await rig.body(plain) == "See [[Q1 plan]] #idea")
        #expect(try await rig.versionCount(plain) == plainVersions)
        #expect(try await rig.store.noteTagPaths(id: tagged) == ["review"])
        #expect(try await rig.store.tags().map(\.path) == pathsBefore)
        #expect(try await rig.store.notesNeedingIndex(limit: 10).isEmpty)
        // The plain note's link is an edge now.
        #expect(try await rig.store.backlinks(noteID: tagged).map(\.sourceNoteID) == [plain])
    }

    @Test func aSecondRunChangesNothing() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let (tagged, plain) = try await olderLibrary(rig)
        let backfill = NotesBackfill(store: rig.store, gate: rig.gate, now: { NotesRig.day(7, 9, 0) })
        await backfill.run()
        let versions = [try await rig.versionCount(tagged), try await rig.versionCount(plain)]
        let bodies = [try await rig.body(tagged), try await rig.body(plain)]

        await backfill.run()

        #expect([try await rig.versionCount(tagged), try await rig.versionCount(plain)] == versions)
        #expect([try await rig.body(tagged), try await rig.body(plain)] == bodies)
    }

    @Test func aHeldGuardPausesBetweenNotes() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        _ = try await olderLibrary(rig)
        let session = UUID()
        rig.gate.keyDown(session)

        let run = NotesBackfill(store: rig.store, gate: rig.gate).start()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await rig.store.notesNeedingIndex(limit: 10).count == 2)

        rig.gate.settled(session)
        try await waitUntil { rig.clock.sleepers == 1 }
        rig.clock.advance(by: .seconds(1))
        await run.value
        #expect(try await rig.store.notesNeedingIndex(limit: 10).isEmpty)
    }
}
