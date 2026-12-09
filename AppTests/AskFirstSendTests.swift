import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskFirstSendTests {
    @Test func firstSendKeepsTheComposerAndShowsLocalEvidence() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let quote = "We promised Dev the deck."
        let item = try await fixture.store.insertDictation(
            rawText: quote, cleanedText: nil, bundleID: nil, createdAt: .now)
        let service = RecordingService()
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        #expect(!LibraryOwnerViews.liveRegistry.shipped.contains(.ask))
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner)
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        // Keep the real hosted hierarchy detached from WindowServer focus. Exercise AppKit's responder and
        // the composer's Return handler directly; live key-window delivery is a separate acceptance check.
        let content = try #require(window.contentView)
        func field() -> AskComposerTextView? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? AskComposerTextView }.first
        }
        try await waitForAsk { field() != nil }
        let composer = try #require(field())
        try #require(window.makeFirstResponder(composer))
        let question = "What did we promise Dev?"
        composer.insertText(question, replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: Key.returnKey.event(in: window))

        try await waitForAsk { library.state.path.last != nil }
        guard case .item(.chat, let chatID)? = library.state.path.last else {
            Issue.record("Send did not push a chat over Ask")
            return
        }
        try await waitForAsk {
            guard let content = window.contentView else { return false }
            return allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        #expect(window.firstResponder === composer)
        #expect(composer.string.isEmpty)
        let thread = try await fixture.store.conversation(id: chatID)
        let path = try #require(thread?.selectedPath())
        #expect(path.count == 1)
        let version = try #require(path.first)
        #expect(version.text == question)
        #expect(version.reply?.state == .searchOnly)
        #expect(version.reply?.modelID == nil)
        let details = try await fixture.store.replyDetails(conversationID: chatID)[version.id]
        #expect(details?.sources.map(\.itemID) == [item])
        #expect(await service.requests == 0)

        controller.perform(.back)
        #expect(library.state.destination == .section(.ask))
        #expect(library.state.path.isEmpty)
        try await waitForAsk {
            guard let content = window.contentView else { return false }
            return !allViews(in: content).contains { $0.toolTip?.contains(quote) == true }
        }
        #expect(window.firstResponder === composer)
    }

    private func waitForAsk(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private actor RecordingService: AskStreamingService {
        private(set) var requests = 0

        func streamAsk(_ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests += 1
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}
