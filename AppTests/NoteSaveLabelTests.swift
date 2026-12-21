import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// The editor's labels through a save (chore/editor-save-empty-runs, add-change-journal D5): a save never fails for
/// a label, and the editor takes the labels the store kept, so a label the store raised stays raised in the next save.
@Suite @MainActor struct NoteSaveLabelTests {
    private let pasted = [TaintRun(start: 4, end: 15, label: .thirdParty)]

    /// The owner types the same letters over a pasted line and nothing else: the store keeps the line's label and
    /// writes nothing. The save succeeds, nothing stays pending, and the editor shows the label again.
    @Test func retypingTheSameLettersSavesAndKeepsTheLabel() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Paste", body: "Own\nPasted text", runs: pasted, at: rig.instant)
        let session = try await rig.open(id)
        let version = try await rig.store.noteVersionID(id: id)
        session.view.setSelectedRange(NSRange(location: 14, length: 1))
        type("t", in: session.view)
        #expect(session.view.taintRuns == [EditorTaintRun(start: 4, end: 14, label: .thirdParty)])
        #expect(await session.flush())
        #expect(!session.hasPendingEdits)
        #expect(try await rig.store.noteVersionID(id: id) == version)
        #expect(session.view.taintRuns == [EditorTaintRun(start: 4, end: 15, label: .thirdParty)])
        #expect(await session.flush())
    }

    /// The two-save chain of the security audit: the editor loses the pasted line's label while the owner edits
    /// another line. The store keeps the label on the line the save left whole, the editor takes it, and the owner's
    /// next edit inside that line keeps it.
    @Test func aLabelTheStoreKeptStaysThroughTheNextEdit() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Paste", body: "Own\nPasted text", runs: pasted, at: rig.instant)
        let session = try await rig.open(id)
        session.view.setSelectedRange(NSRange(location: 3, length: 0))
        type("!", in: session.view)
        let storage = try #require(session.view.textStorage)
        storage.addAttribute(
            .haloTaint, value: EditorTaint.firstParty.rawValue, range: NSRange(location: 0, length: storage.length))
        #expect(session.view.taintRuns == [])
        #expect(await session.flush())
        #expect(try await rig.store.noteTaintRuns(id: id) == [TaintRun(start: 5, end: 16, label: .thirdParty)])
        #expect(session.view.taintRuns == [EditorTaintRun(start: 5, end: 16, label: .thirdParty)])
        session.view.setSelectedRange(NSRange(location: 16, length: 0))
        type(".", in: session.view)
        #expect(await session.flush())
        #expect(try await rig.store.noteBody(id: id) == "Own!\nPasted text.")
        #expect(try await rig.store.noteTaintRuns(id: id) == [TaintRun(start: 5, end: 16, label: .thirdParty)])
    }

    /// The owner types "Zq" at the start of the pasted line while a save that dropped its label waits in the store.
    /// The editor raises the label the store kept on "Pasted" where it is now, leaves "Zq" the owner's, keeps the caret
    /// and adds no Undo step: one Undo takes "Zq" out. The next save, after a rename moved the note, starts from the
    /// labels the store kept.
    @Test func typingDuringASaveThatRaisedALabel() async throws {
        let indexer = BlockingIndexer()
        let rig = try await NotesRig(indexer: indexer)
        defer { rig.close() }
        let id = try await rig.store.createNote(
            title: "Paste", body: "Own\nPasted", runs: [TaintRun(start: 4, end: 10, label: .thirdParty)],
            at: rig.instant)
        let session = try await rig.open(id)
        let view = session.view
        // One Undo step per typing: with no event between them, the test app would make them one.
        rig.undo.groupsByEvent = false
        func typeStep(_ text: String) {
            rig.undo.beginUndoGrouping()
            type(text, in: view)
            view.breakUndoCoalescing()
            rig.undo.endUndoGrouping()
        }
        view.setSelectedRange(NSRange(location: 3, length: 0))
        typeStep("!")
        let storage = try #require(view.textStorage)
        storage.addAttribute(
            .haloTaint, value: EditorTaint.firstParty.rawValue, range: NSRange(location: 0, length: storage.length))
        #expect(view.taintRuns == [])

        indexer.block()
        let first = Task { await session.flush() }
        try await waitUntil { indexer.waiting == 1 }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        typeStep("Zq")
        indexer.unblock()
        // The save succeeds; "Zq", typed while it ran, is still pending, so the flush reports work left.
        #expect(await first.value == false)
        #expect(try await rig.store.noteBody(id: id) == "Own!\nPasted")

        #expect(try await rig.store.noteTaintRuns(id: id) == [TaintRun(start: 5, end: 11, label: .thirdParty)])
        #expect(view.string == "Own!\nZqPasted")
        #expect(view.taintRuns == [EditorTaintRun(start: 7, end: 13, label: .thirdParty)])
        #expect(view.selectedRange() == NSRange(location: 7, length: 0))
        #expect(session.hasPendingEdits)
        let undo = try #require(view.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        #expect(view.string == "Own!\nPasted")
        #expect(view.taintRuns == [EditorTaintRun(start: 5, end: 11, label: .thirdParty)])

        rig.tick()
        try await rig.store.commitNote(
            id: id, title: "Renamed", body: "Own!\nPasted", author: .owner, at: rig.instant)
        rig.tick()
        view.setSelectedRange(NSRange(location: 11, length: 0))
        typeStep(".")
        #expect(await session.flush())
        #expect(try await rig.store.noteBody(id: id) == "Own!\nPasted.")
        #expect(try await rig.store.noteTaintRuns(id: id) == [TaintRun(start: 5, end: 11, label: .thirdParty)])
    }

    /// An assistive app sets the whole value to fix one letter of the owner's line: the pasted line keeps its label
    /// in the editor and in the store, through that save and the next.
    @Test func anAccessibilityValueSetKeepsThePastedLabel() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Paste", body: "Own\nPasted text", runs: pasted, at: rig.instant)
        let session = try await rig.open(id)
        session.view.setAccessibilityValue("Owm\nPasted text")
        #expect(
            session.view.taintRuns == [
                EditorTaintRun(start: 2, end: 3, label: .thirdParty),
                EditorTaintRun(start: 4, end: 15, label: .thirdParty),
            ])
        #expect(await session.flush())
        session.view.setSelectedRange(NSRange(location: 15, length: 0))
        type(".", in: session.view)
        #expect(await session.flush())
        #expect(
            try await rig.store.noteTaintRuns(id: id) == [
                TaintRun(start: 2, end: 3, label: .thirdParty), TaintRun(start: 4, end: 15, label: .thirdParty),
            ])
    }
}
