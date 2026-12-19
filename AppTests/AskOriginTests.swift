import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Where the parts of a message came from, from the composer to the library and back (add-agent-memory D4). The field's
/// own cases are in HaloUI's `AskOriginFieldTests`.
@Suite(.serialized) @MainActor struct AskOriginTests {
    private let text = "I like tea"
    private let marks = [AskInputSpan(0..<7, .typed), AskInputSpan(7..<10, .outside)]

    @Test func recallEditAndRetryKeepTheMarks() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = AskSession(store: fixture.store, runner: runner(fixture.store))
        session.draft = text
        session.draftOrigins = marks
        var opened: String?
        await session.sendFirst { opened = $0 }
        let chat = try #require(opened)
        #expect(session.draft.isEmpty && session.draftOrigins.isEmpty)
        let watch = Task { await session.watchChat(chat) }
        let history = Task { await session.watchHistory(in: chat) }
        defer {
            watch.cancel()
            history.cancel()
        }
        func shown() -> AskVersion? { session.transcript?.thread.selectedPath().last }
        try await waitUntil { shown()?.reply?.state.isFinal == true }
        let first = try #require(shown())
        #expect(first.origins == marks)

        // Up brings them back, Esc the draft with its own.
        session.draft = "draft"
        session.draftOrigins = [AskInputSpan(0..<5, .typed)]
        var recalled: AskInput?
        try await waitUntil {
            // The wait asks once more at its end, and Up must move only once.
            recalled = recalled ?? session.recallHistory(older: true, in: chat)
            return recalled != nil
        }
        #expect(recalled == AskInput(text, origins: marks))
        #expect(session.draftOrigins == marks)
        #expect(session.restoreHistoryDraft() == AskInput("draft", origins: [AskInputSpan(0..<5, .typed)]))
        #expect(session.draftOrigins == [AskInputSpan(0..<5, .typed)])
        session.draft = ""

        // The editor of a sent message reports only whole texts: what it adds is unknown.
        session.beginEdit(first)
        let edit = try #require(session.edit)
        session.changeEdit(edit.id) { $0.text = "I like green tea" }
        await session.sendEdit(edit.id)
        let edited = [AskInputSpan(0..<7, .typed), AskInputSpan(13..<16, .outside)]
        try await waitUntil { shown()?.ordinal == 2 && shown()?.reply?.state.isFinal == true }
        #expect(shown()?.origins == edited)
        await session.retry(try #require(shown()).id)
        try await waitUntil { shown()?.ordinal == 3 }
        #expect(shown()?.origins == edited)

        let saved = try #require(try await fixture.store.conversation(id: chat)?.turns.first)
        #expect(saved.versions.map(\.origins) == [marks, edited, edited])
    }

    @Test func aDraftThatMovesToTheWindowKeepsItsMarks() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let quick = AskSession(store: fixture.store, runner: runner(fixture.store))
        let main = AskSession(store: fixture.store, runner: runner(fixture.store))
        quick.draft = text
        quick.draftOrigins = marks
        #expect(main.adoptDraft(quick.draftForHandoff))
        #expect(main.draft == text && main.draftOrigins == marks)
        // Every other way to fill the draft leaves it unknown: a starter, the palette, code.
        main.updateDraft("What did I say today?")
        #expect(main.draftOrigins.isEmpty)
    }

    /// Keys, a dictation and a pasteboard in the window's own composer, then Return.
    @Test func theComposerSendsWhatItKnows() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        let session = AskSession(store: fixture.store, runner: runner(fixture.store))
        let main = MainWindowController(model: library, ask: session)
        let window = main.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        var found: AskComposerTextView?
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            found = window.contentView.flatMap(composer)
            return found != nil
        }
        let field = try #require(found)
        field.isAutomaticQuoteSubstitutionEnabled = false
        try #require(window.makeFirstResponder(field))
        for letter in "Hi " { field.keyDown(with: try key(String(letter), in: window)) }
        let handle = try #require(main.askComposerField)
        let spoken = [AskInputSpan(0..<3, .dictated, dictationID: "d")]
        #expect(handle.insertDictation("yes", origins: spoken, into: try #require(handle.dictationFieldID)))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("!", forType: .string)
        #expect(field.readSelection(from: board))
        let expected = [
            AskInputSpan(0..<3, .typed), AskInputSpan(3..<6, .dictated, dictationID: "d"),
            AskInputSpan(6..<7, .outside),
        ]
        try await waitUntil { session.draft == "Hi yes!" }
        #expect(session.draftOrigins == expected)
        field.keyDown(with: try key("\r", code: 36, in: window))
        try await waitUntil { session.transcript?.thread.selectedPath().first != nil }
        let chat = try #require(session.transcript?.thread.id)
        #expect(try await fixture.store.conversation(id: chat)?.selectedPath().first?.origins == expected)
    }

    private func runner(_ store: LocalStore) -> AskRunner {
        AskRunner(store: store, service: NoGeneration(), tier: .essentials)
    }

    private func composer(in view: NSView) -> AskComposerTextView? {
        (view as? AskComposerTextView) ?? view.subviews.lazy.compactMap { composer(in: $0) }.first
    }

    private func key(_ characters: String, code: UInt16 = 0, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: code))
    }

    private func waitUntil(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("No model may start here")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
