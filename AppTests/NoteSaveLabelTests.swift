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
