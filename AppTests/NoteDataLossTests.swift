import AppKit
import Foundation
import HaloData
import HaloPlatform
import HaloUI
import Synchronization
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

    @Test func inputDuringDirtyPreflushSurvivesTodayAppend() async throws {
        let rig = try await HeadlessNotesRig()
        defer { rig.remove() }
        let today = try await rig.coordinator.openToday()
        let session = try await rig.open(today)
        let runs = [EditorTaintRun(start: 0, end: 5, label: .thirdParty)]
        session.view.insert("draft", runs: runs)
        try #require(session.hasPendingEdits)

        let indexer = PausedNoteIndexer()
        await rig.store.setNoteIndexer(indexer)
        defer { indexer.resume() }
        let write = Task { try await rig.coordinator.appendToToday(text: "call back", at: rig.now) }
        try await waitForCondition { indexer.isWaiting }
        // Direct delivery to the editor, with no posted system event or window.
        session.view.setSelectedRange(NSRange(location: 0, length: 0))
        session.view.insert("keep ")
        indexer.resume()
        _ = try await write.value
        await session.flush()

        let clock = rig.coordinator.days.title(rig.now, format: "HH:mm")
        let expected = "keep draft\n\n- \(clock) call back\n"
        #expect(session.view.string == expected)
        #expect(try await rig.body(today) == expected)
        #expect(try await rig.store.noteTaintRuns(id: today) == [TaintRun(start: 5, end: 10, label: .thirdParty)])
    }

    @Test(arguments: [false, true]) func pendingAttachmentFollowsAnchorAndDrainsOnClose(close: Bool) async throws {
        let rig = try await HeadlessNotesRig()
        defer { rig.remove() }
        let id = try await rig.store.createNote(title: "Image", body: "A B", at: rig.now)
        let session = try await rig.open(id)
        let attachments = NoteAttachments(
            store: rig.store, noteID: { rig.coordinator.session(for: $0)?.noteID }, now: { rig.now })
        let support = NotePasteSupport(settings: rig.coordinator.settings, attachments: attachments)
        session.view.pasteboardProvider = support
        let png = try #require(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jE7kAAAAASUVORK5CYII="))
        let name = NoteAttachments.pastedName(at: rig.now, fileExtension: "png")
        let embed = "![[\(name)]]"
        session.view.setSelectedRange(NSRange(location: 2, length: 0))
        try #require(session.view.readPaste(from: ImagePasteboard(png: png), matchStyle: false))
        session.view.setSelectedRange(NSRange(location: 0, length: 0))
        session.view.insert("Start ", runs: [])
        if close {
            #expect(await rig.coordinator.close(session))
            await attachments.pending?.value
        } else {
            session.beginBusy()
            defer { session.cancelBusy() }
            let deadline = ContinuousClock.now + .seconds(5)
            while try await rig.store.attachmentData(name: name) == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(try await rig.store.attachmentData(name: name)?.data == png)
            // Let the insertion continuation see the busy editor before we release it.
            await Task.yield()
            session.cancelBusy()
            await attachments.pending?.value
            await session.flush()
        }
        #expect(try await rig.body(id) == "Start A \(embed)B")
        #expect(try await rig.store.attachmentData(name: name)?.data == png)
        #expect(
            try await rig.store.noteTaintRuns(id: id) == [
                TaintRun(start: 8, end: 8 + embed.utf16.count, label: .thirdParty)
            ])
    }

    @Test func refusedAttachmentLeavesNoRowOrFile() async throws {
        let rig = try await HeadlessNotesRig()
        defer { rig.remove() }
        let id = try await rig.store.createNote(title: "Image", at: rig.now)
        let session = try await rig.open(id)
        let attachments = NoteAttachments(
            store: rig.store, noteID: { rig.coordinator.session(for: $0)?.noteID }, now: { rig.now })
        let support = NotePasteSupport(settings: rig.coordinator.settings, attachments: attachments)
        session.view.pasteboardProvider = support
        try #require(session.view.readPaste(from: ImagePasteboard(png: Data([1])), matchStyle: false))
        session.view.isEditable = false
        await attachments.pending?.value

        let name = NoteAttachments.pastedName(at: rig.now, fileExtension: "png")
        #expect(try await rig.store.attachmentData(name: name) == nil)
        let directory = rig.root.appending(path: "Attachments")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        #expect(attachments.caption == NoteAttachments.insertRefusal)
        #expect(session.view.string.isEmpty)
    }

    @Test func renameIncludesFirstUnsavedReferrer() async throws {
        let rig = try await HeadlessNotesRig()
        defer { rig.remove() }
        let target = try await rig.store.createNote(title: "Old", at: rig.now)
        let id = try await rig.store.createNote(title: "Draft", at: rig.now)
        let session = try await rig.open(id)
        session.view.insert("keep [[Old#Budget|budget]]", runs: [])
        #expect(try await rig.store.backlinks(noteID: target).isEmpty)
        try await rig.coordinator.rename(noteID: target, to: "New")
        #expect(try await rig.store.noteRecord(id: target)?.title == "New")
        #expect(try await rig.body(id) == "keep [[New#Budget|budget]]")
        #expect(session.view.string == "keep [[New#Budget|budget]]")
        #expect(try await rig.store.backlinks(noteID: target).map(\.sourceNoteID) == [id])
        // The save and rename share the rig's fixed timestamp; select the current version by ID.
        let currentID = try #require(try await rig.store.noteVersionID(id: id))
        let versions = try await rig.store.noteVersions(id: id)
        let set = try #require(versions.first { $0.versionID == currentID }?.changeSetID)
        let undo = try await rig.store.undoChangeSet(id: set, at: rig.now)
        #expect(try await rig.store.noteRecord(id: target)?.title == "Old")
        #expect(try await rig.body(id) == "keep [[Old#Budget|budget]]")
        let redo = try #require(undo.recordedChangeSetID)
        try await rig.store.undoChangeSet(id: redo, at: rig.now)
        #expect(try await rig.body(id) == "keep [[New#Budget|budget]]")
    }

    @Test(arguments: [false, true]) func staleMentionsDoNotLinkUnrelatedText(linkAll: Bool) async throws {
        let rig = try await HeadlessNotesRig()
        defer { rig.remove() }
        let target = try await rig.store.createNote(title: "Robert", body: "---\naliases: [Bob]\n---\n", at: rig.now)
        let id = try await rig.store.createNote(title: "Draft", body: "Bob said yes; `Bob`", at: rig.now)
        let session = try await rig.open(id)
        let found = try #require(try await rig.coordinator.unlinkedMentions(of: target).first)
        let range = try #require(found.ranges.first)
        session.view.insert("No: ", runs: [])
        try #require(session.hasPendingEdits)

        if linkAll {
            try await rig.coordinator.linkAllMentions(to: target)
            #expect(try await rig.body(id) == "No: [[Robert|Bob]] said yes; `Bob`")
        } else {
            try await rig.coordinator.linkMention(in: found.candidate, occurrence: range, to: target)
            #expect(try await rig.body(id) == "No: Bob said yes; `Bob`")
            #expect(try await rig.store.noteVersions(id: id).count == 2)
        }
    }
}

private struct ImagePasteboard: NotePasteboardReading {
    let png: Data
    var types: [NSPasteboard.PasteboardType]? { [.png] }
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data? { dataType == .png ? png : nil }
    func string(forType dataType: NSPasteboard.PasteboardType) -> String? { nil }
}

private final class PausedNoteIndexer: NoteIndexing, Sendable {
    private let waiting = Mutex(false)
    private let barrier = DispatchSemaphore(value: 0)
    var isWaiting: Bool { waiting.withLock { $0 } }

    func index(title: String, body: String) -> NoteIndexInput {
        let first = waiting.withLock { waiting in
            defer { waiting = true }
            return !waiting
        }
        if first { barrier.wait() }
        return NoteIndexAdapter().index(title: title, body: body)
    }

    func resume() { barrier.signal() }
}

@MainActor private func waitForCondition(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !ready(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    try #require(ready())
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
            store: store,
            settings: NotesSettings(defaults: defaults, history: DictationHistorySettings(defaults: defaults)),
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
