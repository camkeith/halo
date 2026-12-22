import Darwin
import Foundation
import HaloData
import HaloNotes
import Testing

@testable import Halo

@MainActor @Suite struct VaultImportCoordinatorTests {
    @Test(arguments: [false, true])
    func reviewAndRecoveryPrecedeAtomicNoteAndAssetImports(nested: Bool) async throws {
        let base = try makeFixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        let folder = nested ? picked.appending(path: "2026/Trips", directoryHint: .isDirectory) : picked
        let adjacent = folder.appending(path: "Trip", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: adjacent, withIntermediateDirectories: true)
        let body = "See ![Map](Trip/Map.png) and [[Other]]."
        try Data(body.utf8).write(to: folder.appending(path: "Trip.md"))
        try Data("hello".utf8).write(to: folder.appending(path: "Other.md"))
        let png = try #require(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0l8AAAAASUVORK5CYII="))
        let picture = adjacent.appending(path: "Map.png")
        try png.write(to: picture)
        let opaque = Data([0x00, 0xFF, 0x0D, 0x0A])
        try opaque.write(to: picked.appending(path: "Trip.canvas"))

        let location = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: location, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        let review = try #require(coordinator.prepare(picked: picked, protecting: [location]))
        await review.value
        #expect(coordinator.phase == .review)
        #expect(
            coordinator.preview
                == .init(
                    notes: 2, attachments: 1, opaqueAssets: 1, renamedNotes: 0, skipped: 0, mayDuplicate: false))
        let refused = coordinator.start(trustingText: false, verifyRecovery: { false })
        await (try #require(refused)).value
        #expect(coordinator.phase == .review)
        #expect(try await store.vaultImportStatuses().isEmpty)
        #expect(try await store.vaultImportTitleKeys().isEmpty)

        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        let applied = coordinator.start(trustingText: true, verifyRecovery: { true })
        await (try #require(applied)).value
        #expect(coordinator.phase == .completed)
        #expect(coordinator.progress == .init(notes: 2, opaqueAssets: 1))
        let source = try #require(coordinator.sources.first)
        #expect(source.complete)
        #expect(source.displayLabel == "Notes")
        let noteID = try #require(try await store.noteID(forTitleKey: "trip"))
        let imported = try #require(try await store.noteBody(id: noteID))
        let link = try #require(HaloMarkdown.parse(imported).links.first)
        #expect(link.target.hasPrefix("Map-"))
        #expect(try await store.attachmentData(name: link.target)?.data == png)
        #expect(try Data(contentsOf: picture) == png)
        let assets = try await store.vaultSourceAssetExportPage()
        let asset = try #require(assets.first)
        let uuid = try #require(UUID(uuidString: asset.id))
        #expect(asset.originalRelativeName == "Trip.canvas")
        #expect(try await store.vaultSourceAssetBytes(id: uuid) == opaque)
        await store.close()
    }

    /// The real parse, review and store together. A link around an image and text holds a link of its own, and both keep
    /// their targets. A web link beside them is not a note link and does not stop the import.
    @Test func aLinkAroundAnImageAndAWebLinkImport() async throws {
        let base = try makeFixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
        let body = "[![a](Small.md) small](Full.md) and [site](https://example.com/page)"
        for (name, text) in [("Page.md", body), ("Small.md", "small"), ("Full.md", "full")] {
            try Data(text.utf8).write(to: picked.appending(path: name))
        }
        let path = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: path, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        let review = try #require(coordinator.prepare(picked: picked, protecting: [path]))
        await review.value
        #expect(coordinator.preview?.unresolvedLinks == 0)
        let applied = coordinator.start(trustingText: false, verifyRecovery: { true })
        await (try #require(applied)).value
        #expect(coordinator.phase == .completed)
        #expect(coordinator.progress == .init(notes: 3, opaqueAssets: 0))
        let page = try #require(try await store.noteID(forTitleKey: "page"))
        let small = try #require(try await store.noteID(forTitleKey: "small"))
        let full = try #require(try await store.noteID(forTitleKey: "full"))
        let reviewed = try #require(try await store.vaultReviewedLinks(noteID: page, matching: body))
        let link = (body as NSString).range(of: "[![a](Small.md) small](Full.md)")
        let picture = (body as NSString).range(of: "![a](Small.md)")
        #expect(reviewed.occurrences.count == 2)
        #expect(reviewed.occurrences[link] == .note(full))
        #expect(reviewed.occurrences[picture] == .note(small))
        await store.close()
    }

    @Test func changedSourceNeedsNewReviewBeforeItCreatesMembership() async throws {
        let base = try makeFixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
        let file = picked.appending(path: "Note.md")
        try Data("old".utf8).write(to: file)
        let path = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: path, keys: MemoryKeyStore())
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())
        let review = try #require(coordinator.prepare(picked: picked, protecting: [path]))
        await review.value
        try Data("new".utf8).write(to: file)
        let attempted = coordinator.start(trustingText: true, verifyRecovery: { true })
        await (try #require(attempted)).value
        #expect(coordinator.phase == .changed)
        #expect(try await store.vaultImportStatuses().isEmpty)
        #expect(try await store.vaultImportTitleKeys().isEmpty)
        await store.close()
    }

    private func makeFixture() throws -> URL {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}
