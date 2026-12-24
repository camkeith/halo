import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskSearchOpeningTests {
    @Test func librarySearchRevealsAnOlderAnswerWithoutChangingTheSavedBranch() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let quote = "The draft covers the summer review."
        let dictation = try await store.insertDictation(rawText: quote, cleanedText: nil, bundleID: nil, createdAt: now)
        let scope = AskScope(shipped: [.dictations, .chats])
        var thread = AskThread.start(text: "First question", lookIn: scope, at: now)
        let root = try #require(thread.selectedPath().first)
        _ = try await store.createConversation(id: thread.id, firstVersion: root, attachments: [], at: now)
        let older = thread.append(text: "Original follow-up", attachments: [], lookIn: scope, at: now)
        try await store.appendTurn(conversationID: thread.id, parentVersionID: root.id, version: older, attachments: [])
        let reply = try await store.beginReply(versionID: older.id, at: now)
        let phrase = "Cobalt sundial"
        try await store.finishReply(
            id: reply, state: .done, text: "\(phrase) [1].", modelID: HardwareModelTiers.qwen4B, durationMs: 10,
            sources: [.init(number: 1, kind: "dictation", itemID: dictation, excerpt: quote)], at: now)
        // Leave later rows on the historical branch so an ordinary jump to latest misses the match.
        var parent = older.id
        for index in 0..<8 {
            let text = Array(repeating: "A later question on the original branch.", count: 12).joined(separator: " ")
            let later = thread.append(text: "\(index) \(text)", attachments: [], lookIn: scope, at: now)
            try await store.appendTurn(
                conversationID: thread.id, parentVersionID: parent, version: later, attachments: [])
            parent = later.id
        }
        let edit = thread.edit(versionID: root.id, text: "Current branch", at: now)
        let current = try #require(edit)
        try await store.addVersion(turnID: root.turnID, version: current, attachments: [], select: true)
        let query = "\"\(phrase)\""
        let stored = try await store.searchLibrary(
            SearchQuery.parse(query, visibleKinds: [.chat]), kinds: [.chat], calendar: .current)
        #expect(stored.groups.flatMap(\.hits).map(\.versionID) == [older.id])

        let model = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await model.storeOpened()
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        let board = NSPasteboard(name: .init("halo-ask-search-copy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        var chooseMarkdown: (() -> Void)?
        defer { chooseMarkdown = nil }
        var writes = 0
        let session = AskSession(
            store: store, runner: runner,
            writeToPasteboard: { text in
                writes += 1
                board.clearContents()
                return board.setString(text, forType: .string)
            }, announceCopy: { _ in },
            presentReplyMenu: { menu, _ in chooseMarkdown = retainedMarkdownAction(in: menu) })
        let unavailableReveal = UUID().uuidString
        let fallbackRead = Task { await session.watchChat(thread.id, revealing: unavailableReveal) }
        defer { fallbackRead.cancel() }
        try await waitUntil {
            session.transcript(in: thread.id, revealing: unavailableReveal)?.thread.selectedPath().first?.id
                == current.id
        }
        fallbackRead.cancel()
        await fallbackRead.value

        let controller = MainWindowController(model: model, ask: session, present: { $0.orderBack(nil) })
        let window = controller.window
        window.setFrameAutosaveName("")
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        controller.show()
        defer { window.close() }
        let content = try #require(window.contentView)
        let draft = "An unsent question"
        session.updateDraft(draft)
        func openOnlyResult(kind: ItemKind, id: String, query: String) async throws {
            model.state.lens.query = query
            try await waitUntil {
                model.state.search?.query == query
            }
            let search = try #require(model.state.search)
            let rows = search.groups.flatMap(\.rows)
            let row = try #require(rows.first, "The library dropped the \(kind) search result")
            #expect(rows.map(\.itemID) == [id])
            #expect(row.kind == kind)
            try await waitUntil {
                content.layoutSubtreeIfNeeded()
                return collectionTable(in: window)?.numberOfRows == 2
            }
            let table = try #require(collectionTable(in: window))
            try #require(window.makeFirstResponder(table))
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            window.sendEvent(Key.returnKey.event(in: window))
        }

        try await openOnlyResult(kind: .chat, id: thread.id, query: query)
        try await waitUntil { model.state.destination == .section(.ask) && !model.state.path.isEmpty }
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            guard let pane = allViews(in: content).compactMap({ $0 as? AskThreadView }).first,
                let anchor = allViews(in: pane).first(where: { $0.toolTip?.contains(quote) == true })
            else { return false }
            let clip = pane.contentView
            var visible = clip.bounds
            visible.size.height -= pane.contentInsets.bottom
            return visible.intersects(anchor.convert(anchor.bounds, to: clip))
        }
        let shown = try #require(session.transcript(in: thread.id, revealing: older.id))
        let historical = try #require(shown.thread.selectedPath().first { $0.id == older.id })
        #expect(historical.reply?.text == "\(phrase) [1].")
        #expect(try await store.conversation(id: thread.id)?.selectedPath().map(\.id) == [current.id])

        func moreButton() -> NSButton? {
            allViews(in: content).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "More" }
        }
        let more = try #require(moreButton())
        more.performClick(nil)
        let chooseHistorical = try #require(chooseMarkdown)
        chooseHistorical()
        try #require(writes == 1 && board.string(forType: .string) == historical.reply?.text)
        let afterCopy = board.changeCount

        func composer() -> AskComposerTextView? {
            allViews(in: content).compactMap { $0 as? AskComposerTextView }.first { !$0.isHiddenOrHasHiddenAncestor }
        }
        #expect(composer() == nil)
        #expect(session.composerField.window == nil)
        #expect(!(window.firstResponder is AskComposerTextView))
        try await press("Open Current Chat", in: content)
        try await waitUntil { model.state.askSearchVersionID == nil }
        #expect(!session.copyReply(historical, in: thread.id, revealing: model.state.askSearchVersionID))
        chooseHistorical()
        #expect(writes == 1 && board.changeCount == afterCopy)
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return session.transcript(in: thread.id)?.thread.selectedPath().first?.id == current.id
                && moreButton() == nil
                && composer()?.string == draft
        }
        #expect(model.state.path == [.item(.chat, thread.id)])
        try await press("Back", in: window)
        try await waitUntil { model.state.path.isEmpty }
        #expect(model.state.showsSearchResults)
        #expect(model.state.askSearchVersionID == nil)
        try await waitUntil { collectionTable(in: window)?.numberOfRows == 2 }
        model.state.select(.section(.home))
        try await openOnlyResult(kind: .dictation, id: dictation, query: "\"summer review\"")
        try await waitUntil { model.state.path.last == .item(.dictation, dictation) }
    }

    private func press(_ title: String, in root: NSObject, at location: SourceLocation = #_sourceLocation) async throws
    {
        let app = NSApplication.shared
        // Mount the same accessibility nodes that an assistive client receives for the SwiftUI buttons.
        app.setValue(true, forKey: "accessibilityEnabled")
        let enableEnhancedInterface = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
        app.perform(enableEnhancedInterface, with: NSNumber(value: true))
        defer {
            app.perform(enableEnhancedInterface, with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        var button: NSObject?
        try await waitUntil(
            {
                (root as? NSView)?.layoutSubtreeIfNeeded()
                button = AskTrashFlowTests.accessibilityButton(title, in: root)
                return button != nil
            }, at: location)
        let control = try #require(button, sourceLocation: location)
        _ = control.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private func waitUntil(_ condition: () -> Bool, at location: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Opening a search result must not start a reply")
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}
