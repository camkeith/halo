import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskReplyCopyTests {
    @Test(arguments: [false, true]) func selectedReplyCopiesOnceAndConfirmsOnlyOnSuccess(quick: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let scope = AskScope(shipped: [.dictations, .chats])
        let thread = AskThread.start(text: "First question", attachments: [], lookIn: scope, at: now)
        let first = try #require(thread.selectedPath().first)
        let firstAnswer = "# First **reply** [1]\r\n\r\n```swift\nlet cafe = \"cafe\u{301}\"\n```\n"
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
        var announcements: [String] = []
        var chooseMarkdown: (() -> Void)?
        defer { chooseMarkdown = nil }
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard acceptsWrite else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            }, announceCopy: { announcements.append($0) },
            presentReplyMenu: { menu, _ in chooseMarkdown = retainedMarkdownAction(in: menu) })
        let host = try await mount(session, store: store, chatID: thread.id, quick: quick)
        let window = host.window
        defer { host.close() }
        let content = try #require(window.contentView)

        func replyCopyButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "Copy"
                    && ($0.superview?.menu?.items.contains { $0.title == "More" } ?? false)
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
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
        #expect(announcements.isEmpty)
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
        selectedCopy.performClick(nil)
        #expect(announcements == ["Copied", "Copied"])
        acceptsWrite = false
        try await verifyFeedback(selectedCopy, originalGlyph: originalGlyph, in: window)
        #expect(attempts == [firstAnswer, firstAnswer, firstAnswer, firstAnswer])
        #expect(announcements == ["Copied", "Copied"])

        func openMarkdownMenu(beside copy: NSButton) throws -> () -> Void {
            let more = try #require(
                copy.superview?.subviews.compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == "More"
                })
            chooseMarkdown = nil
            more.performClick(nil)
            return try #require(chooseMarkdown)
        }
        let choose = try openMarkdownMenu(beside: selectedCopy)
        let beforeRefusal = board.changeCount
        choose()
        #expect(board.changeCount == beforeRefusal)
        #expect(attempts.count == 5 && announcements.count == 2)
        #expect(try glyph(selectedCopy) == originalGlyph)

        acceptsWrite = true
        choose()
        content.layoutSubtreeIfNeeded()
        #expect(attempts.count == 6 && announcements == ["Copied", "Copied", "Copied"])
        let written = try #require(board.string(forType: .string))
        #expect(Array(written.utf8) == Array(firstAnswer.utf8))
        #expect(try glyph(selectedCopy) != originalGlyph)
        #expect(try glyph(buttons[1]) == originalGlyph)

        let afterCopy = board.changeCount
        let alternate = AskVersion(
            id: UUID().uuidString, turnID: first.turnID, ordinal: 2, text: "Other version",
            sentAt: now, lookIn: scope, attachments: [])
        try await store.addVersion(turnID: first.turnID, version: alternate, attachments: [], select: true)
        try await waitUntil { session.transcript?.thread.selectedPath().first?.id == alternate.id }
        choose()
        #expect(attempts.count == 6 && board.changeCount == afterCopy)

        try await store.selectVersion(id: first.id)
        try await waitUntil {
            session.transcript?.thread.selectedPath().first?.id == first.id && replyCopyButtons().count == 2
        }
        let restored = try #require(replyCopyButtons().first)
        let chooseAfterLeaving = try openMarkdownMenu(beside: restored)
        host.leaveChat()
        chooseAfterLeaving()
        #expect(attempts.count == 6 && board.changeCount == afterCopy && announcements.count == 3)
    }

    @Test(arguments: [false, true]) func selectedOwnerMessageCopiesExactlyAndConfirmsOnlyOnSuccess(quick: Bool)
        async throws
    {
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
        var announcements: [String] = []
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard acceptsWrite else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            }, announceCopy: { announcements.append($0) })
        let host = try await mount(session, store: store, chatID: thread.id, quick: quick)
        let window = host.window
        defer { host.close() }
        let content = try #require(window.contentView)

        func ownerCopyButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "Copy"
                    && $0.superview?.menu?.items.contains { $0.title == "More" } == false
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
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
        #expect(announcements.isEmpty)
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
        selectedCopy.performClick(nil)
        #expect(announcements == ["Copied", "Copied"])
        acceptsWrite = false
        try await verifyFeedback(selectedCopy, originalGlyph: originalGlyph, in: window)
        #expect(attempts == [question, question, question, question])
        #expect(announcements == ["Copied", "Copied"])
    }

    private func mount(_ session: AskSession, store: LocalStore, chatID: String, quick: Bool) async throws
        -> (window: NSWindow, leaveChat: () -> Void, close: () -> Void)
    {
        if quick {
            let controller = QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
            try #require(controller.openChat(chatID))
            return (
                controller.panel,
                {
                    controller.hide()
                    #expect(controller.chatID == chatID && !controller.isPresented)
                }, { controller.hide() }
            )
        }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, chatID))
        let controller = MainWindowController(model: library, ask: session)
        controller.window.setFrameAutosaveName("")
        return (controller.window, { library.state.select(.section(.home)) }, { controller.window.close() })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    private func glyph(_ button: NSButton) throws -> Data {
        try #require(button.subviews.compactMap { $0 as? NSImageView }.first?.image?.tiffRepresentation)
    }

    private func verifyFeedback(_ button: NSButton, originalGlyph: Data, in window: NSWindow) async throws {
        let confirmed = try glyph(button)
        let frame = button.frame
        button.performClick(nil)  // Refused retry while the checkmark is visible.
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try glyph(button) == confirmed)
        #expect(button.accessibilityLabel() == "Copy")
        let deadline = ContinuousClock.now + .seconds(4)
        while try glyph(button) != originalGlyph, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        #expect(try glyph(button) == originalGlyph)
        #expect(window.firstResponder === button)
        #expect(button.frame == frame)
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

/// Allows a captured menu action to be invoked after the route changes, like a selection in its nested event loop.
@MainActor func retainedMarkdownAction(in menu: NSMenu) -> (() -> Void)? {
    guard let index = menu.items.firstIndex(where: { $0.title == "Copy as Markdown" }),
        let target = menu.items[index].target
    else { return nil }
    return { withExtendedLifetime(target) { menu.performActionForItem(at: index) } }
}
