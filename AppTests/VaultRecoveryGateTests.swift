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
}
