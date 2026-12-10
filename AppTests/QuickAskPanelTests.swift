import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct QuickAskPanelTests {
    @Test func appCompositionKeepsOwnerAndAskPreviewLibrariesSeparate() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let identifier = "io.github.camkeith.halo.test"
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: identifier)
        let ownerKeys = MemoryKeyStore()
        let previewKeys = MemoryKeyStore()
        var namespaces: [String] = []
        let keys: (String) -> any KeyStore = { name in
            namespaces.append(name)
            return name == identifier ? ownerKeys : previewKeys
        }
        let ordinary = AppDelegate.admitsAskPreview(arguments: ["Halo"])
        let preview = AppDelegate.admitsAskPreview(arguments: ["Halo", "-HaloQuickAskPreview"])
        #expect(!ordinary)
        try #require(preview)
        #expect(!LibraryOwnerViews.liveRegistry.shipped.contains(.ask))
        let owner = AppDelegate.makeLibraryStore(preview: ordinary, root: root, identifier: identifier, keys: keys)
        try await owner.open()
        let now = Date()
        let marker = try await owner.insertDictation(
            rawText: "Owner library only", cleanedText: nil, bundleID: nil, createdAt: now)
        let store = AppDelegate.makeLibraryStore(preview: preview, root: root, identifier: identifier, keys: keys)
        try await store.open()
        #expect(try await store.migrationIdentifiers().last == "v6-ask")
        #expect(try await store.dictationRawText(id: marker) == nil)
        let runner = AskRunner(store: store, service: SearchOnlyService(), tier: .essentials)
        _ = try await runner.start()
        let session = AskSession(store: store, runner: runner)
        session.draft = "Preview question"
        var savedChat: String?
        await session.sendFirst { savedChat = $0 }
        let chatID = try #require(savedChat)
        await runner.waitForReply(in: chatID)
        await store.close()

        let reopened = AppDelegate.makeLibraryStore(preview: preview, root: root, identifier: identifier, keys: keys)
        try await reopened.open()
        let thread = try #require(try await reopened.conversation(id: chatID))
        #expect(thread.selectedPath().first?.text == "Preview question")
        #expect(thread.selectedPath().first?.reply?.state == .searchOnly)
        #expect(try await owner.migrationIdentifiers() == ["v1", "v2", "v3", "v4-library-views", "v5-personalization"])
        #expect(try await owner.dictationRawText(id: marker) == "Owner library only")
        #expect(try await owner.libraryRows(.chat).isEmpty)
        #expect(namespaces == [identifier, identifier + ".ask-preview", identifier + ".ask-preview"])
        await reopened.close()
        await owner.close()
    }

    @Test func hiddenDraftReopensAndMovesToHaloWithoutMovingTheBottomEdge() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let file = fixture.support.appending(path: "plan.txt")
        try Data("Synthetic plan".utf8).write(to: file)
        let runner = AskRunner(store: fixture.store, service: SearchOnlyService(), tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, chooseFiles: { _ in [file] })
        let mainSession = AskSession(store: fixture.store, runner: runner)
        var presented = 0
        var handedOff: String?
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in presented += 1 },
            openInHalo: { chatID, draft in
                guard mainSession.adoptDraft(draft) else { return false }
                handedOff = chatID
                return true
            })
        let panel = controller.panel
        defer { controller.hide() }
        controller.summon()
        #expect(presented == 1)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey && !panel.canBecomeMain && !panel.hidesOnDeactivate)
        let first = try await field(in: panel)
        let bottom = CGFloat(303)
        #expect(panel.frame.minY == bottom)
        #expect(panel.frame.width == 640)
        let emptyHeight = panel.frame.height
        first.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        await session.attachFiles(in: panel)
        try await wait(in: panel) { panel.frame.height > emptyHeight }
        let firstCard = try #require(session.draftFiles.first?.id)
        #expect(panel.frame.minY == bottom)
        first.keyDown(with: key("\u{1B}", code: 53, in: panel))
        #expect(!controller.isPresented)
        controller.summon()
        #expect(presented == 2)
        #expect(try await field(in: panel) === first)
        #expect(first.string == "What did we plan?")
        #expect(session.draftFiles.map(\.id) == [firstCard])
        #expect(panel.frame.minY == bottom)
        first.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chat = try #require(session.transcript?.thread)
        #expect(chat.selectedPath().first?.text == "What did we plan?")
        #expect(chat.selectedPath().first?.attachments.map(\.name) == ["plan.txt"])
        #expect(panel.frame.minY == bottom)
        #expect(panel.frame.height > emptyHeight)
        #expect(panel.frame.maxY <= 968)
        #expect(try await field(in: panel) === first)
        first.insertText("Keep this draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        await session.attachFiles(in: panel)
        session.updateScope("chats")
        let draftCard = try #require(session.draftFiles.first?.id)
        #expect(draftCard != firstCard)
        mainSession.draft = "Independent draft"
        #expect(panel.performKeyEquivalent(with: key("j", code: 38, flags: .command, in: panel)))
        #expect(controller.isPresented)
        #expect(handedOff == nil)
        #expect(mainSession.draft == "Independent draft")
        #expect(session.draftFiles.map(\.id) == [draftCard])
        mainSession.draft = ""
        #expect(panel.performKeyEquivalent(with: key("j", code: 38, flags: .command, in: panel)))
        #expect(handedOff == chat.id)
        #expect(!controller.isPresented)
        #expect(mainSession.draft == "Keep this draft")
        #expect(mainSession.draftFiles.map(\.id) == [draftCard])
        #expect(mainSession.scope.kinds == [.dictations])
        controller.summon()
        try await wait(in: panel) { first.string.isEmpty && session.transcript == nil }
        #expect(session.draftFiles.isEmpty)
        #expect(panel.frame.minY == bottom)
    }

    @Test func returnInIdlePanelSavesFollowUpInSameChat() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let runner = AskRunner(store: store, service: SearchOnlyService(), tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let panel = controller.panel
        let composer = try await field(in: panel)
        let bottom = panel.frame.minY
        composer.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let chatID = try #require(controller.chatID)
        await runner.waitForReply(in: chatID)
        try await wait(in: panel) { session.preview == nil && composer.string.isEmpty }
        let parent = try #require(session.transcript?.thread.selectedPath().first)

        composer.insertText("When did we plan it?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) {
            guard let path = session.transcript?.thread.selectedPath() else { return false }
            return path.count == 2 && path.last?.reply?.state == .searchOnly
        }
        await runner.waitForReply(in: chatID)
        #expect(controller.chatID == chatID)
        #expect(panel.frame.minY == bottom)
        #expect(try await field(in: panel) === composer)
        try await wait(in: panel) { composer.string.isEmpty }

        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: chatID))
        #expect(saved.turns.count == 2)
        #expect(saved.turns.last?.parentVersionID == parent.id)
        #expect(saved.selectedPath().map(\.text) == ["What did we plan?", "When did we plan it?"])
        #expect(saved.selectedPath().allSatisfy { $0.reply?.state == .searchOnly })
        #expect(try await reopened.recentConversations(limit: 5).map(\.id) == [chatID])
        await reopened.close()
    }

    @Test func returnQueuesInThePanelAndCommandReturnSendsWithoutMovingTheComposer() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = HeldFirstReply()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let panel = controller.panel
        let composer = try await field(in: panel)
        try #require(panel.makeFirstResponder(composer))
        func type(_ text: String) {
            composer.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        func composerBottom() -> CGFloat { panel.convertToScreen(composer.convert(composer.bounds, to: nil)).minY }
        func buttons(_ title: String) -> [NSButton] {
            func find(_ view: NSView) -> [NSButton] {
                let local = (view as? NSButton).flatMap { $0.title == title ? $0 : nil }
                return (local.map { [$0] } ?? []) + view.subviews.flatMap(find)
            }
            return panel.contentView.map(find) ?? []
        }

        type("What is the plan?")
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) { session.preview?.text == "First partial" && composer.string.isEmpty }
        let chatID = try #require(controller.chatID)
        let parent = try #require(session.preview?.versionID)
        let bottom = composerBottom()
        let panelBottom = panel.frame.minY
        type("When is it due?")
        composer.keyDown(with: key("\r", code: 36, in: panel))
        try await wait(in: panel) {
            session.queuedMessage?.version.text == "When is it due?" && composer.string.isEmpty
        }
        let queued = try #require(session.queuedMessage?.version)
        try await wait(in: panel) { buttons("Send Now").count == 1 }
        #expect(try await fixture.store.conversation(id: chatID)?.selectedPath().map(\.id) == [parent])
        #expect(await service.requests.count == 1)
        #expect(abs(composerBottom() - bottom) <= 1)

        type("Keep this draft")
        try #require(buttons("Remove").first).performClick(nil)
        try await wait(in: panel) { buttons("Send Now").isEmpty && buttons("Undo").count == 1 }
        try #require(buttons("Undo").first).performClick(nil)
        try await wait(in: panel) { session.queuedMessage?.version == queued && buttons("Send Now").count == 1 }
        try #require(panel.makeFirstResponder(composer))
        composer.keyDown(with: key("\r", code: 36, flags: .command, in: panel))
        try await wait(in: panel) {
            session.transcript?.thread.selectedPath().last?.id == queued.id
                && session.transcript?.thread.selectedPath().last?.reply?.state == .done
        }
        await runner.waitForReply(in: chatID)
        #expect(panel.firstResponder === composer)
        #expect(composer.string == "Keep this draft")
        #expect(panel.frame.minY == panelBottom)
        #expect(abs(composerBottom() - bottom) <= 1)
        #expect(await service.requests.count == 2)
        #expect(await service.cancellations == Array(service.requests.prefix(1)))
        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: chatID))
        #expect(saved.selectedPath().map(\.id) == [parent, queued.id])
        #expect(saved.turns.last?.parentVersionID == parent)
        #expect(saved.selectedPath().first?.reply?.state == .stopped)
        #expect(saved.selectedPath().first?.reply?.text == "First partial")
        #expect(saved.selectedPath().last?.text == "When is it due?")
        await reopened.close()
    }

    @Test(arguments: [true, false])
    func panelSendUsesTheCurrentAskModelOrSearchesWithoutOne(hasQualifiedModels: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let defaults = LibraryTestStore.defaults()
        let main = ModelRegistry.qwen35_4B
        let preferred = ModelRegistry.qwen35_9B
        defaults.set(main.id, forKey: LanguageModelCoordinator.mainModelKey)
        let specs = [main, preferred]
        let checks = Dictionary(
            uniqueKeysWithValues: specs.map {
                (LanguageModelCoordinator.checkKey($0), QuickCheckResult(passed: hasQualifiedModels, stages: [:]))
            })
        defaults.set(try JSONEncoder().encode(checks), forKey: LanguageModelCoordinator.quickChecksKey)
        let models = LanguageModelCoordinator(
            client: UnusedService(), installs: ModelInstalls(specs),
            probes: LanguageModelCoordinatorTests().probes(), defaults: defaults)
        let service = RecordingService()
        let runner = AskRunner(store: fixture.store, service: service, tier: .gigabytes16)
        let mainSession = AskSession(store: fixture.store, runner: runner, languageModels: models)
        let panelSession = AskSession(store: fixture.store, runner: runner, languageModels: models)
        let controller = QuickAskController(
            session: panelSession, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let panel = controller.panel
        let composer = try await field(in: panel)
        #expect(panelSession.modelID == (hasQualifiedModels ? main.id : nil))
        mainSession.chooseModel(preferred.id)
        #expect(mainSession.modelID == (hasQualifiedModels ? preferred.id : nil))
        #expect(panelSession.modelID == (hasQualifiedModels ? preferred.id : nil))
        #expect(models.mainModelID == (hasQualifiedModels ? main.id : nil))

        composer.insertText("What did we plan?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.keyDown(with: key("\r", code: 36, in: panel))
        let expectedState: AskReplyState = hasQualifiedModels ? .done : .searchOnly
        try await wait(in: panel) {
            panelSession.transcript?.thread.selectedPath().first?.reply?.state == expectedState
        }
        let chatID = try #require(controller.chatID)
        await runner.waitForReply(in: chatID)
        let saved = try #require(try await fixture.store.conversation(id: chatID)?.selectedPath().first)
        #expect(saved.reply?.state == expectedState)
        #expect(saved.reply?.modelID == (hasQualifiedModels ? preferred.id : nil))
        #expect(await service.boundModels == (hasQualifiedModels ? [preferred.id] : []))
    }

    private final class ModelInstalls: LanguageModelInstalls {
        let readiness: [ModelSpec.ID: ModelReadiness]
        let isGuardHeld = false

        init(_ specs: [ModelSpec]) {
            readiness = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, .ready(URL(filePath: "/fixture"))) })
        }

        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { $0.finish() } }
    }

    private actor RecordingService: AskStreamingService {
        private(set) var boundModels: [ModelSpec.ID] = []

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            let id = try #require(request.expectedModelID)
            boundModels.append(id)
            #expect(request.role == .agent)
            return .init(text: "Synthetic answer", finish: .stop, stats: .init(modelID: id))
        }

        func cancel(requestID: UUID) async {}
    }

    private func key(
        _ text: String, code: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    private func field(in window: NSWindow) async throws -> AskComposerTextView {
        func find(_ view: NSView) -> AskComposerTextView? {
            (view as? AskComposerTextView) ?? view.subviews.lazy.compactMap { find($0) }.first
        }
        let root = try #require(window.contentView)
        try await wait(in: window) { find(root) != nil }
        return try #require(find(root))
    }

    private func wait(
        in window: NSWindow, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private actor HeldFirstReply: AskStreamingService {
        private(set) var requests: [UUID] = []
        private(set) var cancellations: [UUID] = []

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests.append(request.id)
            if requests.count == 1 {
                onEvent(.init(requestID: request.id, sequence: 0, kind: .text("First partial")))
                try await Task.sleep(for: .seconds(10))
                Issue.record("First reply should be stopped by Command-Return")
            }
            return .init(text: "Second reply", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async { cancellations.append(requestID) }
    }

    private actor SearchOnlyService: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Search-only Quick Ask called the language model")
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}
