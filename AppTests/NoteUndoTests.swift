import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// What a note keeps after Undo and Redo is what it shows. `UndoneTextReporter`, started in `main.swift`, makes it so.
@Suite @MainActor struct NoteUndoTests {
    enum End: CaseIterable { case idle, close, otherNote, windowClose, quit, blur, reading }

    private func undo(_ view: HaloTextView) { view.tryToPerform(Selector(("undo:")), with: nil) }
    private func redo(_ view: HaloTextView) { view.tryToPerform(Selector(("redo:")), with: nil) }
    /// Lets the app's run loop close the undo manager's event group.
    private func endEvent() async throws { try await Task.sleep(for: .milliseconds(20)) }

    /// Each way a note is saved, straight after Undo with no further key.
    private func finish(_ end: End, _ session: NoteSession, _ rig: NotesRig) async throws {
        switch end {
        case .idle:
            // A save without the idle wait would hide a lost Undo, so this only moves the clock.
            for _ in 0..<40 where rig.clock.sleepers == 0 { try await Task.sleep(for: .milliseconds(5)) }
            rig.clock.advance(by: .seconds(11))
            for _ in 0..<40 where session.hasPendingEdits { try await Task.sleep(for: .milliseconds(5)) }
        case .close: await rig.coordinator.close(session)
        case .otherNote:
            let other = try await rig.store.createNote(title: "Other", at: rig.instant)
            await rig.coordinator.close(session)
            _ = try await rig.open(other)
        case .windowClose: await rig.coordinator.flushAll()
        case .quit: #expect(await rig.coordinator.flushForQuit())
        case .blur: await session.didBlur()
        case .reading: await session.willSwitchMode()
        }
    }

    @Test(arguments: End.allCases) func anUndoneEditIsNotKept(_ end: End) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Kept", at: rig.instant)
        let session = try await rig.open(id)
        let view = session.view
        view.setSelectedRange(NSRange(location: 4, length: 0))
        type(" secret", in: view)
        try await endEvent()
        await session.flush()
        #expect(try await rig.body(id) == "Kept secret")
        rig.tick()

        undo(view)
        #expect(view.string == "Kept")
        #expect(session.hasPendingEdits)
        try await finish(end, session, rig)
        #expect(try await rig.body(id) == "Kept")

        // The note as it opens again, also after the app quit.
        let again = try await rig.open(id)
        #expect(again.view.string == "Kept")
    }

    @Test(arguments: [End.idle, .close, .quit]) func aRedoneEditIsKept(_ end: End) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Kept", at: rig.instant)
        let session = try await rig.open(id)
        let view = session.view
        rig.undo.groupsByEvent = false
        view.setSelectedRange(NSRange(location: 4, length: 0))
        // Two steps: with no event between them, the test app would make them one.
        for part in [" one", " two"] {
            rig.undo.beginUndoGrouping()
            type(part, in: view)
            view.breakUndoCoalescing()
            rig.undo.endUndoGrouping()
        }
        undo(view)
        #expect(view.string == "Kept one")
        try await endEvent()
        undo(view)
        #expect(view.string == "Kept")
        try await endEvent()
        await session.flush()
        #expect(try await rig.body(id) == "Kept")
        rig.tick()

        redo(view)
        #expect(view.string == "Kept one")
        try await finish(end, session, rig)
        #expect(try await rig.body(id) == "Kept one")
    }

    /// Deleted text from outside Halo comes back as text from outside, and an undone paste leaves no mark behind.
    @Test func marksOfOutsideTextFollowUndo() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let outside = [TaintRun(start: 6, end: 12, label: .thirdParty)]
        let id = try await rig.store.createNote(title: "Draft", body: "Intro pasted", runs: outside, at: rig.instant)
        let session = try await rig.open(id)
        let view = session.view
        view.setSelectedRange(NSRange(location: 5, length: 7))
        view.delete(nil)
        try await endEvent()
        await session.flush()
        #expect(try await rig.body(id) == "Intro")
        rig.tick()
        undo(view)
        try await endEvent()
        await session.flush()
        #expect(try await rig.body(id) == "Intro pasted")
        #expect(try await rig.store.noteTaintRuns(id: id) == outside)
        rig.tick()

        view.setSelectedRange(NSRange(location: 0, length: 0))
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.string] = "Web "
        #expect(view.readPaste(from: pasteboard, matchStyle: false))
        try await endEvent()
        await session.flush()
        #expect(try await rig.store.noteTaintRuns(id: id).count == 2)
        rig.tick()
        undo(view)
        await session.flush()
        #expect(try await rig.body(id) == "Intro pasted")
        #expect(try await rig.store.noteTaintRuns(id: id) == outside)
    }

    /// A second view of the note shows the text after Undo once it is saved.
    @Test func anEarlierViewFollowsUndo() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Kept", at: rig.instant)
        let first = try await rig.open(id).view
        let session = try await rig.open(id)
        let view = session.view
        #expect(view !== first)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        type(" secret", in: view)
        try await endEvent()
        await session.flush()
        #expect(first.string == "Kept secret")
        rig.tick()
        undo(view)
        await session.flush()
        #expect(first.string == "Kept")
    }
}
