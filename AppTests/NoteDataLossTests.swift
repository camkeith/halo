import AppKit
import Foundation
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

@Suite @MainActor struct NoteDataLossTests {
    @Test func failedSaveKeepsDraftOnClose() async throws {
        let rig = try await HeadlessNotesRig()
        defer { rig.remove() }
        let id = try await rig.coordinator.newNote(folderID: nil)
        let session = try await rig.open(id)
        let runs = [EditorTaintRun(start: 0, end: 5, label: .thirdParty)]
        session.view.insert("draft", runs: runs)
        try #require(session.hasPendingEdits)

        // Take the session's original title, so only its commit fails while reads and deletes still work.
        try await rig.store.commitNote(id: id, title: "Untitled 2", body: "", author: .owner, at: rig.now)
        let other = try await rig.store.createNote(title: "Untitled", at: rig.now)
        #expect(!(await rig.coordinator.flushAll()))
        await #expect(throws: StoreError.invalidJournal) {
            try await rig.coordinator.rename(noteID: id, to: "Should not save")
        }
        await rig.coordinator.close(session)
        #expect(rig.coordinator.session(noteID: id) === session)
        #expect(session.hasPendingEdits)
        #expect(session.view.string == "draft")
        #expect(session.view.taintRuns == runs)
        #expect(try await rig.body(id) == "")
        #expect(try await rig.store.noteRecord(id: id)?.title == "Untitled 2")

        try await rig.store.deleteNoteNow(id: other)
        // Reopening after a failed close must carry the draft into the new editor, not reload stale text.
        let reopened = try await rig.open(id)
        #expect(reopened.view.string == "draft")
        #expect(reopened.view.taintRuns == runs)
        await rig.coordinator.close(reopened)
        #expect(try await rig.body(id) == "draft")
        #expect(try await rig.store.noteTaintRuns(id: id) == runs.map(NoteSession.storeRun))
    }
}

/// Real encrypted store and detached text views. Never creates a window or starts Halo.
@MainActor private struct HeadlessNotesRig {
    let root: URL
    let store: LocalStore
    let coordinator: NotesCoordinator
    let defaults: UserDefaults
    let suite: String
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        store = LocalStore(root: root, keys: MemoryKeyStore())
        await store.setNoteIndexer(NoteIndexAdapter())
        try await store.open()
        suite = "io.github.camkeith.halo.notes-headless.\(UUID())"
        defaults = try #require(UserDefaults(suiteName: suite))
        let instant = now
        coordinator = NotesCoordinator(
            store: store, settings: NotesSettings(defaults: defaults, history: DictationHistorySettings(defaults: defaults)),
            gate: NotesWorkGate(), now: { instant })
    }

    func open(_ id: String) async throws -> NoteSession {
        try await coordinator.open(noteID: id, in: HaloTextView(frame: .zero))
    }

    func body(_ id: String) async throws -> String {
        try #require(await store.noteBody(id: id))
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}
