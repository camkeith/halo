import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// Saving an open note (add-notes-editor D7, D8): idle saves on a test clock, flushes, byte-exact round trips and
/// paste provenance.
@Suite @MainActor struct NoteSessionTests {
    @Test func idleSave() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", at: rig.instant)
        let session = try await rig.open(id)
        let before = try await rig.versionCount(id)
        rig.tick()

        type("Hello", in: session.view)
        #expect(session.hasPendingEdits)
        // The idle save and the 10 s maximum wait.
        try await waitUntil { rig.clock.sleepers == 2 }
        rig.clock.advance(by: .seconds(1))
        #expect(try await rig.body(id) == "")
        rig.clock.advance(by: .seconds(1))

        try await waitUntil { try await rig.body(id) == "Hello" }
        #expect(try await rig.versionCount(id) == before + 1)
        #expect(try await rig.store.noteText(id: id, asOf: rig.instant) == "Hello")
        try await waitUntil { !session.hasPendingEdits }
    }

    /// Typing with no 2 s pause still commits at least every 10 s (magic audit T4(e)): an edit every 200 ms for 25 s
    /// is saved at least twice before it stops.
    @Test func continuousTypingCommitsAtLeastEveryTenSeconds() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", at: rig.instant)
        let session = try await rig.open(id)
        let before = try await rig.versionCount(id)

        for _ in 0..<125 {
            type("a", in: session.view)
            try await waitUntil { rig.clock.sleepers == (session.hasScheduledMaximum ? 2 : 1) }
            rig.tick(0.2)
            rig.clock.advance(by: .milliseconds(200))
        }

        try await waitUntil { try await rig.versionCount(id) >= before + 2 }
        #expect(session.hasPendingEdits)
        #expect(try await rig.body(id).count >= 50)
        await session.flush()
        #expect(try await rig.body(id) == String(repeating: "a", count: 125))
    }

    @Test func typingDuringACommitLandsInTheNextCommit() async throws {
        let indexer = BlockingIndexer()
        let rig = try await NotesRig(indexer: indexer)
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", at: rig.instant)
        let session = try await rig.open(id)
        type("Hello", in: session.view)

        indexer.block()
        let first = Task { await session.flush() }
        try await waitUntil { indexer.waiting == 1 }
        type(" world", in: session.view)
        indexer.unblock()
        _ = await first.value

        #expect(try await rig.body(id) == "Hello")
        #expect(session.hasPendingEdits)
        await session.flush()
        #expect(try await rig.body(id) == "Hello world")
        #expect(!session.hasPendingEdits)
    }

    @Test func closeCommitsOnce() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "a", at: rig.instant)
        let session = try await rig.open(id)
        let before = try await rig.versionCount(id)
        session.view.setSelectedRange(NSRange(location: 1, length: 0))
        type("b", in: session.view)

        await rig.coordinator.close(session)
        await rig.coordinator.close(session)

        #expect(try await rig.body(id) == "ab")
        #expect(try await rig.versionCount(id) == before + 1)
        #expect(rig.coordinator.session(noteID: id) == nil)
    }

    @Test func terminateCommitsPendingText() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let first = try await rig.store.createNote(title: "One", at: rig.instant)
        let second = try await rig.store.createNote(title: "Two", at: rig.instant)
        let one = try await rig.open(first)
        type("first", in: one.view)
        let two = try await rig.coordinator.open(noteID: second, in: HaloTextView(frame: .zero))
        type("second", in: two.view)

        await rig.coordinator.flushAll()

        #expect(try await rig.body(first) == "first")
        #expect(try await rig.body(second) == "second")
    }

    @Test func blurAndModeSwitchCommitAtOnce() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", at: rig.instant)
        let session = try await rig.open(id)

        type("blur", in: session.view)
        await session.didBlur()
        #expect(try await rig.body(id) == "blur")

        type(" switch", in: session.view)
        await session.willSwitchMode()
        #expect(try await rig.body(id) == "blur switch")
        #expect(rig.clock.sleepers == 0)
    }

    /// Each fixture loaded, styled, shown in the Reading view and back, and saved with no edit keeps every byte.
    @Test func fixtureCorpus() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let fixtures = try NotesFixtureFiles.all()
        #expect(fixtures.count >= 7)
        for fixture in fixtures {
            let id = try await rig.store.createNote(title: fixture.name, body: fixture.text, at: rig.instant)
            let editor = NoteEditorScrollView(
                readingStyle: ReadingStyle(defaults: rig.defaults), actions: .inert)
            editor.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            rig.window.contentView = editor
            editor.sourceView.sourceStyler = SourceStyler(readingStyle: editor.renderer.readingStyle)
            let session = try await rig.coordinator.open(noteID: id, in: editor.sourceView)
            await editor.sourceView.sourceStyler?.waitUntilIdle()

            await session.willSwitchMode()
            editor.showReading(ReadingRenderer.plan(ReadingSource(text: editor.sourceView.string)))
            await editor.renderer.waitUntilIdle()
            await session.willSwitchMode()
            editor.showSource()
            await rig.coordinator.close(session)

            #expect(editor.sourceView.string == fixture.text, "\(fixture.name)")
            #expect(try await rig.store.noteText(id: id, asOf: rig.instant) == fixture.text, "\(fixture.name)")
            #expect(try await rig.body(id) == fixture.text, "\(fixture.name)")
        }
    }

    /// Twelve characters pasted from another app (no Halo type) are saved as twelve third-party units.
    @Test func pasteFromABrowser() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Draft", body: "Intro ", at: rig.instant)
        let session = try await rig.open(id)
        session.view.setSelectedRange(NSRange(location: 6, length: 0))
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.string] = "twelve chars"

        #expect(session.view.readPaste(from: pasteboard, matchStyle: false))
        await session.flush()

        #expect(try await rig.body(id) == "Intro twelve chars")
        #expect(try await rig.store.noteTaintRuns(id: id) == [TaintRun(start: 6, end: 18, label: .thirdParty)])
    }
}
