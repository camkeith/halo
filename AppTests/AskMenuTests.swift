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
        let deadline = clock.now + .seconds(2)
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
