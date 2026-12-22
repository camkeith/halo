import Darwin
import Foundation
import HaloData
import Testing

@testable import Halo

@Suite @MainActor struct VaultRecoveryGateTests {
    @Test func existingNotesStayReadableAndConfirmationUnlocksCreationAndEditing() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let note = try await rig.store.createNote(title: "Existing", body: "original", at: rig.instant)
        let recovery = VaultRecovery(store: rig.store)
        await recovery.refresh()
        rig.coordinator.canWriteNotes = { recovery.canWriteNotes }
        var prompts = 0
        rig.coordinator.verifyRecovery = {
            prompts += 1
            return false
        }

        let context = NoteViewContext.live(coordinator: rig.coordinator, settings: rig.settings)
        let host = context.makeHost(noteID: note)
        await host.load()
        #expect(host.isLoaded)
        #expect(host.textView.string == "original")
        #expect(!host.textView.isEditable)
        #expect(try await rig.coordinator.noteForLink("Existing") == note)
        #expect(prompts == 0)

        await #expect(throws: StoreError.recoveryRequired) {
            try await rig.coordinator.newNote(folderID: nil, isTemplate: true)
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await rig.coordinator.noteForLink("Missing")
        }
        await #expect(throws: StoreError.recoveryRequired) {
            try await rig.coordinator.openToday()
        }
        #expect(prompts == 3)
        #expect(try await rig.store.libraryRows(.note).map(\.id) == [note])

        let key = try #require(try await rig.store.pendingVaultRecoveryKey())
        try await rig.store.confirmVaultRecovery(key: key)
        await recovery.refresh()
        host.refreshEditingAccess()
        #expect(host.textView.isEditable)
        let template = try await rig.coordinator.newNote(folderID: nil, isTemplate: true)
        #expect(try await rig.store.noteRecord(id: template)?.isTemplate == true)
        #expect(prompts == 3)
    }

    @Test func appLibraryFactoryEnforcesRecoveryAtTheStore() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appending(path: "halo-recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = AppDelegate.makeLibraryStore(root: temporary, identifier: "test.halo.recovery") { _ in
            MemoryKeyStore()
        }
        try await store.open()
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.createNote(title: "Unconfirmed", at: Date())
        }
        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        let note = try await store.createNote(title: "Confirmed", at: Date())
        #expect(try await store.noteRecord(id: note)?.title == "Confirmed")
        await store.close()
    }

    /// D5 puts the gate at the store transaction, so a sheet that reports success cannot import into an
    /// unconfirmed library. Reviewing the folder asks nothing and writes nothing.
    @Test func aReviewedImportStopsAtTheStoreEvenWhenTheSheetReportsVerified() async throws {
        let base = try Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let picked = base.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: false)
        try Data("See [[Other]].\n".utf8).write(to: picked.appending(path: "Trip.md"))
        try Data("hello\n".utf8).write(to: picked.appending(path: "Other.md"))
        let location = base.appending(path: "Library", directoryHint: .isDirectory)
        let store = LocalStore(root: location, keys: MemoryKeyStore(), requiresNotesRecovery: true)
        try await store.open()
        await store.setNoteIndexer(NoteIndexAdapter())
        let coordinator = VaultImportCoordinator(store: store, gate: NotesWorkGate())

        var prompts = 0
        let review = try #require(coordinator.prepare(picked: picked, protecting: [location]))
        await review.value
        #expect(coordinator.phase == .review)
        #expect(prompts == 0)

        // The surface answers yes; the transaction still refuses and nothing is committed.
        let attempted = coordinator.start(
            trustingText: false,
            verifyRecovery: {
                prompts += 1
                return true
            })
        await (try #require(attempted)).value
        #expect(prompts == 1)
        #expect(coordinator.phase == .interrupted)
        #expect(coordinator.progress == .init(notes: 0, opaqueAssets: 0))
        #expect(try await store.vaultImportStatuses().isEmpty)
        #expect(try await store.vaultImportTitleKeys().isEmpty)
        #expect(try await store.libraryRows(.note).isEmpty)

        // The same reviewed batch retries after confirmation, with no second review.
        let key = try #require(try await store.pendingVaultRecoveryKey())
        try await store.confirmVaultRecovery(key: key)
        let retried = coordinator.retry(verifyRecovery: { true })
        await (try #require(retried)).value
        #expect(coordinator.phase == .completed)
        #expect(coordinator.progress == .init(notes: 2, opaqueAssets: 0))
        #expect(try await store.vaultImportTitleKeys() == ["trip", "other"])
        await store.close()
    }

    private static func scratchDirectory() throws -> URL {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "halo-vault-recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}
