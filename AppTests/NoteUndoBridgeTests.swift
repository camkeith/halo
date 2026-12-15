import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// The undo bridge (add-notes-editor D15): typing undoes in the text view; a Halo write undoes through the journal
/// from the window's Edit menu (`NSWindow.undoManager`), keeping later typing, and redoes.
@Suite @MainActor struct NoteUndoBridgeTests {
    @Test func undoRedoUndoOfARenameWithTwoOpenReferrers() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let target = try await rig.store.createNote(title: "Q1 planning", body: "Goals", at: rig.instant)
        let first = try await rig.store.createNote(title: "A", body: "Ask [[Q1 planning]]", at: rig.instant)
        let second = try await rig.store.createNote(title: "B", body: "![[Q1 planning]] here", at: rig.instant)
        let one = try await rig.open(first)
        let two = try await rig.coordinator.open(noteID: second, in: HaloTextView(frame: .zero))
        let undo = rig.undo
        rig.tick()

        try await rig.coordinator.rename(noteID: target, to: "Q1 plan")
        #expect(one.view.string == "Ask [[Q1 plan]]")
        #expect(two.view.string == "![[Q1 plan]] here")
        try await waitUntil { undo.canUndo }

        rig.tick()
        undo.undo()
        try await waitUntil { one.view.string == "Ask [[Q1 planning]]" && two.view.string == "![[Q1 planning]] here" }
        #expect(try await rig.store.noteRecord(id: target)?.title == "Q1 planning")
        try await waitUntil { undo.canRedo }
        #expect(undo.redoActionName == "Rename")

        rig.tick()
        undo.redo()
        try await waitUntil { one.view.string == "Ask [[Q1 plan]]" && two.view.string == "![[Q1 plan]] here" }
        #expect(try await rig.store.noteRecord(id: target)?.title == "Q1 plan")
        try await waitUntil { undo.canUndo }

        rig.tick()
        undo.undo()
        try await waitUntil { one.view.string == "Ask [[Q1 planning]]" && two.view.string == "![[Q1 planning]] here" }
        #expect(try await rig.store.noteRecord(id: target)?.title == "Q1 planning")
        #expect(try await rig.body(first) == "Ask [[Q1 planning]]")
        #expect(try await rig.body(second) == "![[Q1 planning]] here")
    }

    @Test func undoATodayAppendAfterTyping() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = try await rig.coordinator.openToday()
        let session = try await rig.open(today)
        type("Morning", in: session.view)
        await session.flush()
        let undo = rig.undo
        undo.removeAllActions()

        try await rig.coordinator.appendToToday(text: "call the bank", at: rig.instant)
        try await waitUntil { undo.canUndo }
        #expect(session.view.string == "Morning\n\n- 2:02 PM call the bank\n")
        try await Task.sleep(for: .milliseconds(50))
        session.view.setSelectedRange(NSRange(location: 0, length: 0))
        type("ok ", in: session.view)
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.view.string == "ok Morning\n\n- 2:02 PM call the bank\n")

        undo.undo()
        #expect(session.view.string == "Morning\n\n- 2:02 PM call the bank\n")
        rig.tick()
        undo.undo()
        try await waitUntil { session.view.string == "Morning" }
        #expect(try await rig.body(today) == "Morning")
    }

    @Test func redoOfARename() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let target = try await rig.store.createNote(title: "Hiring", body: "Loop", at: rig.instant)
        let referrer = try await rig.store.createNote(title: "C", body: "[[Hiring#Loop|the loop]]", at: rig.instant)
        rig.tick()
        try await rig.coordinator.rename(noteID: target, to: "Hiring loop")
        try await waitUntil { rig.undo.canUndo }
        rig.tick()
        rig.undo.undo()
        try await waitUntil { try await rig.store.noteRecord(id: target)?.title == "Hiring" }
        try await waitUntil { rig.undo.canRedo }

        rig.tick()
        rig.undo.redo()

        try await waitUntil { try await rig.store.noteRecord(id: target)?.title == "Hiring loop" }
        #expect(try await rig.body(referrer) == "[[Hiring loop#Loop|the loop]]")
    }

    @Test func restoreAndUndo() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", at: rig.instant)
        let session = try await rig.open(id)
        rig.tick()
        type("alpha", in: session.view)
        await session.flush()
        rig.tick()
        type("\nbeta", in: session.view)
        await session.flush()
        var alpha: NoteVersionRow?
        for version in try await rig.store.noteVersions(id: id) {
            if try await rig.store.noteVersionText(versionID: version.versionID) == "alpha" { alpha = version }
        }
        let restored = try #require(alpha)

        rig.tick()
        try await rig.coordinator.restore(noteID: id, versionID: restored.versionID)
        #expect(session.view.string == "alpha")
        #expect(try await rig.body(id) == "alpha")
        try await waitUntil { rig.undo.canUndo }
        #expect(rig.undo.undoActionName == "Restore Version")

        rig.tick()
        rig.undo.undo()
        try await waitUntil { session.view.string == "alpha\nbeta" }
        #expect(try await rig.body(id) == "alpha\nbeta")
    }
}
