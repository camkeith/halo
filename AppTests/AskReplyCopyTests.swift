import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskReplyCopyTests {
    @Test func selectedReplyCopiesOnceAndConfirmsOnlyOnSuccess() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let scope = AskScope(shipped: [.dictations, .chats])
        let thread = AskThread.start(text: "First question", attachments: [], lookIn: scope, at: now)
        let first = try #require(thread.selectedPath().first)
        let firstAnswer = "First **reply** [1].\nSecond line."
        let secondAnswer = "Later reply, not selected."
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [], at: now)
        let second = AskVersion(
            id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "Second question",
            sentAt: now.addingTimeInterval(1), lookIn: scope, attachments: [])
        try await store.appendTurn(
            conversationID: thread.id, parentVersionID: first.id, version: second, attachments: [])
        for (version, text) in [(first, firstAnswer), (second, secondAnswer)] {
            let reply = try await store.beginReply(versionID: version.id, at: version.sentAt)
            try await store.finishReply(
                id: reply, state: .done, text: text, modelID: HardwareModelTiers.qwen4B, durationMs: 1,
                sources: [], at: version.sentAt)
        }

        let board = NSPasteboard(name: .init("halo-ask-copy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Existing clipboard", forType: .string))
        let initialChangeCount = board.changeCount
        var attempts: [String] = []
        var acceptsWrite = false
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard acceptsWrite else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            })
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, thread.id))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)

        func replyCopyButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "Copy"
                    && ($0.superview?.menu?.items.contains { $0.title == "Retry" } ?? false)
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
        func glyph(_ button: NSButton) throws -> Data {
            try #require(button.subviews.compactMap { $0 as? NSImageView }.first?.image?.tiffRepresentation)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while replyCopyButtons().count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let buttons = replyCopyButtons()
        try #require(buttons.count == 2)
        let selectedCopy = buttons[0]
        let originalGlyph = try glyph(selectedCopy)
        #expect(attempts.isEmpty)
        #expect(board.changeCount == initialChangeCount)

        #expect(window.makeFirstResponder(selectedCopy))
        selectedCopy.performClick(nil)
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [firstAnswer])
        #expect(board.changeCount == initialChangeCount)
        #expect(board.string(forType: .string) == "Existing clipboard")
        #expect(try glyph(selectedCopy) == originalGlyph)

        acceptsWrite = true
        selectedCopy.performClick(nil)
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [firstAnswer, firstAnswer])
        #expect(board.string(forType: .string) == firstAnswer)
        #expect(try glyph(selectedCopy) != originalGlyph)
        #expect(try glyph(buttons[1]) == originalGlyph)
    }

    @Test func selectedOwnerMessageCopiesExactlyAndConfirmsOnlyOnSuccess() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let scope = AskScope(shipped: [.dictations, .chats])
        let question = "First **question**\nSecond line."
        let thread = AskThread.start(text: question, attachments: [], lookIn: scope, at: now)
        let first = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [], at: now)
        let second = AskVersion(
            id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "Later question, not selected.",
            sentAt: now.addingTimeInterval(1), lookIn: scope, attachments: [])
        try await store.appendTurn(
            conversationID: thread.id, parentVersionID: first.id, version: second, attachments: [])

        let board = NSPasteboard(name: .init("halo-ask-owner-copy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Existing clipboard", forType: .string))
        let initialChangeCount = board.changeCount
        var attempts: [String] = []
        var acceptsWrite = false
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard acceptsWrite else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            })
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, thread.id))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)

        func ownerCopyButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "Copy"
                    && ($0.superview?.menu?.items.contains { $0.title == "Edit" } ?? false)
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
        func glyph(_ button: NSButton) throws -> Data {
            try #require(button.subviews.compactMap { $0 as? NSImageView }.first?.image?.tiffRepresentation)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while ownerCopyButtons().count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let buttons = ownerCopyButtons()
        try #require(buttons.count == 2)
        let selectedCopy = buttons[0]
        let originalGlyph = try glyph(selectedCopy)
        let siblingGlyph = try glyph(buttons[1])
        let customCopy = try #require(selectedCopy.superview?.accessibilityCustomActions()?.first { $0.name == "Copy" })
        let invokeCopy = try #require(customCopy.handler)
        #expect(attempts.isEmpty)
        #expect(board.changeCount == initialChangeCount)

        _ = invokeCopy()
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [question])
        #expect(board.changeCount == initialChangeCount)
        #expect(board.string(forType: .string) == "Existing clipboard")
        #expect(try glyph(selectedCopy) == originalGlyph)

        acceptsWrite = true
        #expect(window.makeFirstResponder(selectedCopy))
        selectedCopy.performClick(nil)
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [question, question])
        #expect(board.changeCount > initialChangeCount)
        #expect(board.string(forType: .string) == question)
        #expect(try glyph(selectedCopy) != originalGlyph)
        #expect(try glyph(buttons[1]) == siblingGlyph)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Copy must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
