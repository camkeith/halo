import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskMenuTests {
    @Test func askAboutThisFromDictationsPresetsDictations() async throws {
        try await checkAskAboutThis(from: .dictations, expectedScope: "Dictations")
    }

    @Test func askAboutThisFromHomePresetsEverything() async throws {
        try await checkAskAboutThis(from: .home, expectedScope: "Everything")
    }

    @Test func stopAllFromMenuStopsWritingAndWaitingWithoutSendingFollowUp() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let (release, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        let service = HeldReply(release: release)
        let app = AppDelegate()
        app.configureLibrary(
            service: service, tier: .essentials,
            defaults: LibraryTestStore.defaults(), makeStore: { fixture.store })
        await app.openStore()
        let runner = try #require(app.libraryModel.askRunner)
        let menu = withAppMenusKept { MainMenu.make(registry: app.libraryModel.state.registry) }
        let ask = try #require(menu.item(withTitle: "Ask")?.submenu)
        let action = try #require(ask.item(withTitle: "Stop All"))
        let selector = try #require(action.action)
        #expect(action.target == nil)
        #expect(action.keyEquivalent.isEmpty)
        #expect(!app.validateMenuItem(action))

        func question(_ text: String) -> AskVersion {
            AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: text, sentAt: .now,
                lookIn: AskScope(shipped: [.dictations]))
        }
        let first = question("First question")
        let second = question("Second question")
        let followUp = question("Keep this unsent")
        let active = try await fixture.store.createConversation(
            firstVersion: first, attachments: [], at: first.sentAt)
        let waiting = try await fixture.store.createConversation(
            firstVersion: second, attachments: [], at: second.sentAt)
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 4096)
        try await runner.enqueue(chatID: active, versionID: first.id, model: model)
        try await waitUntil { await runner.preview(in: active)?.text == "Partial answer" }
        try await runner.enqueue(chatID: waiting, versionID: second.id, model: model)
        try await waitUntil { await runner.queuePosition(in: waiting) == 1 }
        try await runner.queueMessage(in: active, version: followUp, attachments: [], model: model)
        try await waitUntil { app.validateMenuItem(action) }
        try #require(NSApp.sendAction(selector, to: app, from: action))
        try await waitUntil { await runner.hasRefusedFollowUp(in: active) }
        await runner.waitForReply(in: active)
        await runner.waitForReply(in: waiting)
        try await waitUntil { !app.validateMenuItem(action) }

        let reopened = try await fixture.reopened()
        let activePath = try await reopened.conversation(id: active)?.selectedPath()
        let waitingReply = try await reopened.conversation(id: waiting)?.version(id: second.id)?.reply
        #expect(activePath?.map(\.id) == [first.id])
        #expect(activePath?.first?.reply?.state == .stopped)
        #expect(activePath?.first?.reply?.text == "Partial answer")
        #expect(waitingReply?.state == .stopped)
        #expect(await service.requests == 1)
        #expect(app.libraryModel.state.destination == .section(.home))
        await reopened.close()
    }

    /// The palette's last row puts the words in a new chat's composer and focuses it; nothing is sent (add-ask D16).
    @Test func paletteAskHaloRowFillsTheComposerWithoutSending() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.dictations))
        let session = AskSession(
            store: fixture.store, runner: AskRunner(store: fixture.store, service: NoGeneration(), tier: .essentials))
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)
        var asked: [String] = []
        library.host.askHalo = { asked.append($0) }
        library.state.overlay = .palette
        let command = library.state.run(.ask("What did I promise Dev?"))
        #expect(command == .ask("What did I promise Dev?"))
        library.makeActions().command(try #require(command))
        #expect(asked == ["What did I promise Dev?"])

        controller.askHalo("What did I promise Dev?")
        #expect(library.state.destination == .section(.ask))
        #expect(session.draft == "What did I promise Dev?")
        try await waitForFocus(in: content) { window.firstResponder is AskComposerTextView }
        #expect((window.firstResponder as? AskComposerTextView)?.string == "What did I promise Dev?")
        #expect(try await fixture.store.recentConversations(limit: 10).isEmpty)
    }

    private func waitUntil(
        at location: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(3))
        while await !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await condition(), sourceLocation: location)
    }

    private actor HeldReply: AskStreamingService {
        let release: AsyncStream<Void>
        private(set) var requests = 0

        init(release: AsyncStream<Void>) { self.release = release }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests += 1
            onEvent(.init(requestID: request.id, sequence: 1, kind: .text("Partial answer")))
            for await _ in release {}
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }

    private func checkAskAboutThis(from section: LibrarySection, expectedScope: String) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let library = LibraryWindowModel(
            store: fixture.store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(section))
        library.state.lens.query = "Existing library search"
        let session = AskSession(
            store: fixture.store, runner: AskRunner(store: fixture.store, service: NoGeneration(), tier: .essentials))
        session.draft = "Keep this draft"
        if section == .home { session.updateScope("chats") }
        #expect(session.scope.label != expectedScope)
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)

        let menu = withAppMenusKept { MainMenu.make(registry: library.state.registry) }
        let askMenu = try #require(menu.item(withTitle: "Ask")?.submenu)
        let action = try #require(askMenu.items.first)
        #expect(action.title == "Ask About This")
        #expect(action.keyEquivalent == "j")
        #expect(action.keyEquivalentModifierMask == .command)
        #expect(action.target == nil)
        #expect(controller.validateMenuItem(action))
        let selector = try #require(action.action)
        #expect(NSApp.sendAction(selector, to: controller, from: action))
        #expect(library.state.destination == .section(.ask))
        #expect(library.state.path.isEmpty)
        #expect(session.scope.label == expectedScope)
        #expect(session.draft == "Keep this draft")
        #expect(library.state.lens.query.isEmpty)
        try await waitForFocus(in: content) { window.firstResponder is AskComposerTextView }
        let field = try #require(window.firstResponder as? AskComposerTextView)
        #expect(field.window === window)
        #expect(field.string == "Keep this draft")

        // An already open Ask focuses its existing composer without replacing the scope or draft.
        try #require(window.makeFirstResponder(window))
        #expect(NSApp.sendAction(selector, to: controller, from: action))
        try await waitForFocus(in: content) { window.firstResponder === field }
        #expect(session.scope.label == expectedScope)
        #expect(session.draft == "Keep this draft")

        // A stale/directed selector must not bypass a disabled registry, even with a session available.
        let disabled = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let disabledController = MainWindowController(model: disabled, ask: session)
        disabledController.window.setFrameAutosaveName("")
        defer { disabledController.window.close() }
        let disabledMenu = withAppMenusKept { MainMenu.make(registry: disabled.state.registry) }
        #expect(disabledMenu.item(withTitle: "Ask") == nil)
        #expect(!disabledController.validateMenuItem(action))
        #expect(NSApp.sendAction(selector, to: disabledController, from: action))
        #expect(disabled.state.destination == .section(.home))
        #expect(session.scope.label == expectedScope)
    }

    private func waitForFocus(in content: NSView, until focused: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + waitLimit(.seconds(2))
        while !focused(), clock.now < deadline {
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(focused())
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Ask About This must not submit a request")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
