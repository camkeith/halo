import AppKit
import Foundation
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Halo's own dictation into a focused note (add-notes-editor D8): in process, first-party, one Undo, no pasteboard
/// write, queued while the note is busy, and not subject to the control scope.
@Suite @MainActor struct OwnTargetDictationTests {
    /// An inserter on a chosen-apps scope that trusts nothing, whose in-process target is the rig window's focused
    /// note editor. `scopeChecks` counts how often the scope was asked.
    private func inserter(_ rig: NotesRig, scopeChecks: CallCount = CallCount()) -> TextInserter {
        let inserter = TextInserter(
            accessibility: LiveAccessibilityClient(),
            pasteboard: PasteboardWriter(sourceBundleID: "io.github.camkeith.halo.dev"),
            snapshotter: ClipboardSnapshotter(), poster: KeyPoster(), clock: SystemInsertionClock(),
            scope: {
                scopeChecks.value += 1
                return .chosenAppsOnly
            },
            trusted: { _ in false }, pasteKey: { nil }, inputMode: { false })
        inserter.ownTarget = { [window = rig.window] in OwnTextTargetProvider.target(window.firstResponder) }
        return inserter
    }

    @Test func aFocusedNoteTakesTheWordsFirstParty() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Start ", at: rig.instant)
        let session = try await rig.open(id)
        session.view.setSelectedRange(NSRange(location: 6, length: 0))
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.string] = "pasted"
        // Each user action is its own undo group, as one event is in the app.
        rig.undo.groupsByEvent = false
        rig.undo.beginUndoGrouping()
        #expect(session.view.readPaste(from: pasteboard, matchStyle: false))
        rig.undo.endUndoGrouping()
        let checks = CallCount()
        let inserter = inserter(rig, scopeChecks: checks)
        let changeCount = NSPasteboard.general.changeCount

        let result = try #require(inserter.insertInProcess(" dictated"))

        #expect(result.route == .inProcess)
        #expect(result.outcome == .inserted(.verified))
        #expect(session.view.string == "Start pasted dictated")
        #expect(NSPasteboard.general.changeCount == changeCount)
        #expect(checks.value == 0)
        await session.flush()
        #expect(try await rig.store.noteTaintRuns(id: id) == [TaintRun(start: 6, end: 12, label: .thirdParty)])

        #expect(rig.undo.undoActionName == HaloTextView.dictationActionName)
        rig.undo.undo()
        #expect(session.view.string == "Start pasted")
    }

    @Test func aBusyNoteGetsTheWordsAfterTheReload() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Body", at: rig.instant)
        let session = try await rig.open(id)
        session.view.setSelectedRange(NSRange(location: 4, length: 0))
        let inserter = inserter(rig)

        session.beginBusy()
        // Queued words settle as inserted but unverified (add-notes-live-editing D4).
        #expect(inserter.insertInProcess(" later")?.outcome == .inserted(.unverified))
        #expect(session.view.string == "Body")
        await session.endBusy()

        #expect(session.view.string == "Body later")
        await session.flush()
        #expect(try await rig.body(id) == "Body later")
    }

    /// Dictation while an input method composes waits for the commit and lands after it (round 2 product B1).
    @Test func aComposingNoteGetsTheWordsAfterTheCommit() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Plans", at: rig.instant)
        let session = try await rig.open(id)
        session.view.setSelectedRange(NSRange(location: 5, length: 0))
        session.view.setMarkedText(
            "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: session.view.selectedRange())
        let inserter = inserter(rig)

        #expect(inserter.insertInProcess(" hello world")?.outcome == .inserted(.unverified))
        #expect(session.view.string == "Plansか")
        session.view.insertText("仮", replacementRange: NSRange(location: NSNotFound, length: 0))
        for _ in 0..<50 where session.view.pendingDictationCount > 0 { await Task.yield() }

        #expect(session.view.string == "Plans仮 hello world")
        await session.flush()
        #expect(try await rig.body(id) == "Plans仮 hello world")
        // Typed afterwards, the words go straight in and are verified.
        #expect(inserter.insertInProcess("!")?.outcome == .inserted(.verified))
    }

    /// Words waiting in a view that another view of the note takes over land in the draft that moves (round 3 audits).
    @Test func aSecondViewOfTheNoteKeepsTheWordsThatWaited() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Plans", at: rig.instant)
        let session = try await rig.open(id)
        let first = session.view
        first.setSelectedRange(NSRange(location: 5, length: 0))
        first.setMarkedText(
            "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: first.selectedRange())
        #expect(inserter(rig).insertInProcess(" hello")?.outcome == .inserted(.unverified))

        let second = rig.editor()
        let moved = try await rig.coordinator.open(noteID: id, in: second)

        #expect(moved === session)
        #expect(moved.view === second)
        #expect(first.pendingDictationCount == 0)
        #expect(second.string == "Plansか hello")
        await moved.flush()
        #expect(try await rig.body(id) == "Plansか hello")
    }

    /// Words waiting for a composition when the note closes are saved with it (round 3 audits).
    @Test func closingTheNoteKeepsTheWordsThatWaited() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Plans", at: rig.instant)
        let session = try await rig.open(id)
        session.view.setSelectedRange(NSRange(location: 5, length: 0))
        session.view.setMarkedText(
            "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: session.view.selectedRange())
        #expect(inserter(rig).insertInProcess(" hello")?.outcome == .inserted(.unverified))

        #expect(await rig.coordinator.close(session))

        #expect(session.view.pendingDictationCount == 0)
        #expect(try await rig.body(id) == "Plansか hello")
    }

    @Test func noFocusedNoteKeepsTheNoFieldPath() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Body", at: rig.instant)
        let session = try await rig.open(id)
        let inserter = inserter(rig)

        rig.window.makeFirstResponder(nil)
        #expect(inserter.insertInProcess("words") == nil)

        // A Reading view never takes dictation.
        let reading = HaloTextView(frame: .zero)
        reading.readingRenderer = ReadingRenderer(readingStyle: ReadingStyle(defaults: rig.defaults), actions: .inert)
        #expect(OwnTextTargetProvider.target(reading) == nil)
        #expect(OwnTextTargetProvider.target(session.view) != nil)
        #expect(session.view.string == "Body")
    }
}
