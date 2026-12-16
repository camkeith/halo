import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// A Halo write to an open note (add-notes-editor D15, K7): the editor saves first, is read-only during the write,
/// reloads by the smallest edit keeping the selection, and loses no keystroke or dictation. Debug only: nothing here
/// is timed against the release budget (`BusyWindowPerformanceTests` is).
@Suite @MainActor struct BusyReloadTests {
    @Test func renameWhileAReferrerIsOpen() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let target = try await rig.store.createNote(title: "Q1 planning", body: "Goals", at: rig.instant)
        let referrer = try await rig.store.createNote(title: "C", body: "See [[Q1 planning]]", at: rig.instant)
        let session = try await rig.open(referrer)
        session.view.setSelectedRange(NSRange(location: 0, length: 0))
        type("Typed. ", in: session.view)
        rig.tick()

        try await rig.coordinator.rename(noteID: target, to: "Q1 plan")

        #expect(session.view.string == "Typed. See [[Q1 plan]]")
        #expect(try await rig.body(referrer) == "Typed. See [[Q1 plan]]")
        #expect(!session.view.isBusy)

        try await waitUntil { rig.undo.canUndo }
        #expect(rig.undo.undoActionName == "Rename")
        rig.tick()
        rig.undo.undo()
        try await waitUntil { session.view.string == "Typed. See [[Q1 planning]]" }
        #expect(try await rig.body(referrer) == "Typed. See [[Q1 planning]]")
    }

    @Test func selectionIsKeptAfterATodayAppend() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = try await rig.coordinator.openToday()
        try await rig.coordinator.appendToToday(text: "first", at: rig.instant)
        let session = try await rig.open(today)
        let end = session.view.string.utf16.count
        session.view.setSelectedRange(NSRange(location: end, length: 0))

        try await rig.coordinator.appendToToday(text: "second", at: rig.instant)

        let inserted = session.view.string.utf16.count - end
        #expect(inserted > 0)
        #expect(session.view.string.hasSuffix("- 2:02 PM first\n- 2:02 PM second\n"))
        #expect(session.view.selectedRange() == NSRange(location: end + inserted, length: 0))
    }

    @Test func keystrokesAndDictationDuringAWriteAreAppliedAfterIt() async throws {
        let indexer = BlockingIndexer()
        let rig = try await NotesRig(indexer: indexer, now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = try await rig.coordinator.openToday()
        let session = try await rig.open(today)
        type("Top", in: session.view)
        await session.flush()

        indexer.block()
        let write = Task { try await rig.coordinator.appendToToday(text: "call the bank", at: rig.instant) }
        try await waitUntil { indexer.waiting == 1 }
        #expect(session.view.isBusy)
        #expect(!session.view.isEditable)
        // The store is busy with the write, so nothing reads it until the indexer is released.

        for character in ["!", "?"] {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: rig.window.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0))
            session.view.keyDown(with: event)
        }
        session.view.insert(" dictated")
        #expect(session.view.string == "Top")
        #expect(session.view.pendingKeyCount == 2)
        #expect(session.view.pendingDictationCount == 1)

        indexer.unblock()
        _ = try await write.value

        #expect(!session.view.isBusy)
        #expect(session.view.isEditable)
        #expect(session.view.string.hasPrefix("Top"))
        #expect(session.view.string.contains("- 2:02 PM call the bank"))
        #expect(session.view.string.contains("!?"))
        #expect(session.view.string.contains(" dictated"))
        #expect(session.view.pendingKeyCount == 0)
        #expect(session.view.pendingDictationCount == 0)
        await session.flush()
        #expect(try await rig.body(today) == session.view.string)
    }
}
