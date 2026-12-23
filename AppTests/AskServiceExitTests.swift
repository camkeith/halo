import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskServiceExitTests {
    /// A refused connection (peer signing) or an unreadable reply names the model service, never the library.
    @Test func aRefusedServiceConnectionIsNotALibraryFailure() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let runner = AskRunner(store: fixture.store, service: RefusingService(), tier: .essentials)
        let thread = AskThread.start(text: "Question", lookIn: AskScope(shipped: [.dictations]), at: .now)
        let version = try #require(thread.selectedPath().first)
        try await fixture.store.createConversation(
            id: thread.id, firstVersion: version, attachments: [], at: .now)
        try await runner.enqueue(
            chatID: thread.id, versionID: version.id, model: .init(id: HardwareModelTiers.qwen4B, contextTokens: 8_192))
        await runner.waitForReply(in: thread.id)
        #expect(try await fixture.store.replyDetails(conversationID: thread.id)[version.id]?.failure == "serviceQuit")
    }

    private actor RefusingService: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            throw ServiceClientError.connectionFailed(description: "xpc_transport")
        }
        func cancel(requestID: UUID) async {}
    }

    @Test func serviceExitKeepsPartialAndRetrySavesADistinctVersion() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let service = ExitingService()
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let session = AskSession(store: store, runner: runner, resolveModel: { model })
        var chatID: String?
        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }

        let question = "What did we decide about the orchard?"
        session.draft = question
        await session.sendFirst { chatID = $0 }
        let savedChatID = try #require(chatID)
        let watch = Task { await session.watchChat(savedChatID) }
        defer { watch.cancel() }
        try await waitFor { await service.received.count == 1 }
        let partial = "We agreed to plant"
        await service.emit(partial)
        try await waitFor { session.preview?.text == partial }
        await service.exit()
        await runner.waitForReply(in: savedChatID)
        let failed = try #require(try await store.conversation(id: savedChatID)?.selectedPath().first)
        #expect(failed.text == question)
        #expect(failed.reply?.state == .failed)
        #expect(failed.reply?.text == partial)
        #expect(try await store.replyDetails(conversationID: savedChatID)[failed.id]?.failure == "serviceQuit")

        try await waitFor { session.transcript?.thread.version(id: failed.id)?.reply?.state == .failed }
        let transcript = try #require(session.transcript)
        let result = AskViewInputs.replyResult(failed.reply, details: transcript.replies[failed.id], canRetry: true)
        let explanation = "The model service quit while answering. Your question is kept."
        #expect(result == .failed(explanation, recovery: .retry))
        #expect(
            AskViewInputs.replyResult(failed.reply, details: transcript.replies[failed.id], canRetry: false)
                == .failed(explanation))

        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: true, moveToTrash: nil),
            appearance: .init())
        func recoveryMenu() -> NSMenu? {
            content.layoutSubtreeIfNeeded()
            return descendants(of: content).compactMap(\.menu).first { $0.item(withTitle: "Retry") != nil }
        }
        try await waitFor { recoveryMenu() != nil }
        let menu = try #require(recoveryMenu())
        let retry = try #require(menu.item(withTitle: "Retry"))
        let action = try #require(retry.action)
        #expect(menu.items.filter { $0.title == "Retry" }.count == 1)
        #expect(await service.received.count == 1)
        #expect(NSApp.sendAction(action, to: retry.target, from: retry))

        let answer = "We agreed to plant three apple trees."
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.text == answer }
        await runner.waitForReply(in: savedChatID)
        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: savedChatID))
        let retried = try #require(saved.selectedPath().first)
        #expect(saved.turns.count == 1)
        #expect(saved.turns.first?.versions.map(\.id) == [failed.id, retried.id])
        #expect(retried.id != failed.id)
        #expect(retried.text == question)
        #expect(retried.reply?.state == .done)
        #expect(retried.reply?.text == answer)
        #expect(saved.version(id: failed.id)?.reply?.text == partial)
        #expect(saved.version(id: failed.id)?.reply?.state == .failed)
        let requests = await service.received
        try #require(requests.count == 2)
        #expect(requests[0].id != requests[1].id)
        await reopened.close()
    }

    @Test func quickAskServiceExitRetryKeepsTheChatAndOriginalPartial() async throws {
        _ = NSApplication.shared
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let service = ExitingService()
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let session = AskSession(store: store, runner: runner, resolveModel: { model })
        let controller = QuickAskController(
            session: session, visibleFrame: { CGRect(x: 100, y: 40, width: 1512, height: 940) },
            dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
        defer { controller.hide() }
        controller.summon()
        let content = try #require(controller.panel.contentView)
        let question = "What did we decide about the orchard?"
        session.draft = question
        controller.send()
        try await waitFor { controller.chatID != nil }
        let chatID = try #require(controller.chatID)
        try await waitFor { await service.received.count == 1 }
        let partial = "We agreed to plant"
        await service.emit(partial)
        try await waitFor { session.preview?.text == partial }
        await service.exit()
        await runner.waitForReply(in: chatID)
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .failed }
        let failed = try #require(session.transcript?.thread.selectedPath().first)
        #expect(failed.reply?.text == partial)
        #expect(try await store.replyDetails(conversationID: chatID)[failed.id]?.failure == "serviceQuit")
        let draft = "Keep this unsent follow-up"
        session.draft = draft

        func retryItem() -> NSMenuItem? {
            content.layoutSubtreeIfNeeded()
            return descendants(of: content).compactMap(\.menu).compactMap { $0.item(withTitle: "Retry") }.first
        }
        try await waitFor { retryItem() != nil }
        let retry = try #require(retryItem())
        #expect(await service.received.count == 1)
        #expect(NSApp.sendAction(try #require(retry.action), to: retry.target, from: retry))
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .done }
        await runner.waitForReply(in: chatID)

        let saved = try #require(try await store.conversation(id: chatID))
        let retried = try #require(saved.selectedPath().first)
        #expect(controller.chatID == chatID)
        #expect(try await store.recentConversations(limit: 2).map(\.id) == [chatID])
        #expect(saved.turns.count == 1)
        #expect(saved.turns.first?.versions.map(\.id) == [failed.id, retried.id])
        #expect(retried.id != failed.id)
        #expect(retried.text == question)
        #expect(retried.reply?.text == "We agreed to plant three apple trees.")
        #expect(saved.version(id: failed.id)?.reply?.state == .failed)
        #expect(saved.version(id: failed.id)?.reply?.text == partial)
        let requests = await service.received
        try #require(requests.count == 2)
        #expect(requests[0].id != requests[1].id)
        #expect(session.draft == draft)
    }

    @Test func interruptedRepliesExplainTheQuitAndOfferExplicitRetry() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = ExitingService()
        let date = Date.now
        let partial = "We agreed to plant"
        var saved: [(chat: String, version: AskVersion)] = []
        for question in ["What did we decide about the orchard?", "When did we order the trees?"] {
            let thread = AskThread.start(text: question, lookIn: AskScope(shipped: [.dictations, .chats]), at: date)
            let version = try #require(thread.selectedPath().first)
            let chat = try await fixture.store.createConversation(firstVersion: version, attachments: [], at: date)
            let reply = try await fixture.store.beginReply(versionID: version.id, at: date)
            try await fixture.store.updateReplyText(id: reply, text: partial)
            saved.append((chat, version))
        }
        await fixture.store.close()
        let store = try await fixture.reopened()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        #expect(try await runner.start() == 2)

        let session = AskSession(store: store, runner: runner)
        let first = try #require(saved.first)
        let watch = Task { await session.watchChat(first.chat) }
        defer { watch.cancel() }
        try await waitFor { session.transcript?.thread.id == first.chat }
        let transcript = try #require(session.transcript)
        for (chat, version) in saved {
            let reply = try #require(try await store.conversation(id: chat)?.version(id: version.id)?.reply)
            let details = try await store.replyDetails(conversationID: chat)[version.id]
            #expect(reply.state == .stopped)
            #expect(reply.text == partial)
            #expect(details?.failure == "interrupted")
            let result = AskViewInputs.replyResult(reply, details: details, canRetry: true)
            #expect(result.notice?.message == "Halo quit while this was writing.")
            #expect(result.notice?.recovery == .retry)
            #expect(AskViewInputs.replyResult(reply, details: details, canRetry: false).notice?.recovery == nil)
            #expect(AskViewInputs.replyResult(reply, details: nil, canRetry: true) == .stopped)
        }

        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: true, moveToTrash: nil),
            appearance: .init())
        func retryMenu() -> NSMenu? {
            content.layoutSubtreeIfNeeded()
            return descendants(of: content).compactMap(\.menu).first { $0.item(withTitle: "Retry") != nil }
        }
        try await waitFor { retryMenu() != nil }
        let menu = try #require(retryMenu())
        let retry = try #require(menu.item(withTitle: "Retry"))
        let action = try #require(retry.action)
        #expect(menu.items.filter { $0.title == "Retry" }.count == 1)
        #expect(await service.received.isEmpty)
        #expect(NSApp.sendAction(action, to: retry.target, from: retry))
        try await waitFor {
            session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly
        }
        let after = try #require(try await store.conversation(id: first.chat))
        let retried = try #require(after.selectedPath().first)
        #expect(after.turns.first?.versions.map(\.id) == [first.version.id, retried.id])
        #expect(retried.id != first.version.id)
        #expect(retried.text == first.version.text)
        #expect(after.version(id: first.version.id)?.reply?.text == partial)
        watch.cancel()
        await watch.value
        await store.close()
    }

    @Test func modelCheckFailedOffersOpenModels() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let service = FileCheckFailure()
        let model = AskRunner.Model(id: HardwareModelTiers.qwen9B, contextTokens: 8_192)
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        var opened: [ModelSpec.ID] = []
        let session = AskSession(
            store: store, runner: runner, openModels: { opened.append($0) }, resolveModel: { model })
        let question = "What did we decide about the orchard?"
        session.draft = question
        var chatID: String?
        await session.sendFirst { chatID = $0 }
        let id = try #require(chatID)
        await runner.waitForReply(in: id)
        let reopened = try await fixture.reopened()
        let thread = try #require(try await reopened.conversation(id: id))
        let version = try #require(thread.selectedPath().first)
        let replies = try await reopened.replyDetails(conversationID: id)
        let transcript = AskSession.Transcript(thread: thread, replies: replies, blobs: [:])
        #expect(version.text == question)
        #expect(version.reply?.state == .failed)
        #expect(replies[version.id]?.failure == AskLogLine.FailureReason.modelCheckFailed.rawValue)
        #expect(try await reopened.recentConversations(limit: 1).first?.lastModelID == nil)
        #expect(
            AskViewInputs.replyResult(version.reply, details: replies[version.id], canRetry: true, canOpenModels: true)
                == .failed("Qwen3.5-9B-4bit didn't load because its file check failed.", recovery: .openModels))
        #expect(thread.turns.count == 1)
        #expect(await service.requests == [model.id])
        session.draft = "An unsent follow-up"

        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: true, moveToTrash: nil),
            appearance: .init())
        func recoveryMenu() -> NSMenu? {
            content.layoutSubtreeIfNeeded()
            return descendants(of: content).compactMap(\.menu).first { $0.item(withTitle: "Open Models") != nil }
        }
        try await waitFor { recoveryMenu() != nil }
        let menu = try #require(recoveryMenu())
        let button = try #require(menu.item(withTitle: "Open Models"))
        #expect(menu.item(withTitle: "Retry") == nil)
        #expect(NSApp.sendAction(try #require(button.action), to: button.target, from: button))
        #expect(opened == [model.id])
        #expect(session.draft == "An unsent follow-up")
        #expect(await service.requests == [model.id])
        await reopened.close()
    }

    @Test(arguments: [false, true])
    func memoryRefusalOffersTryAgainWithoutChangingTheDraft(quickAsk: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = MemoryRefusal()
        let model = AskRunner.Model(id: HardwareModelTiers.qwen9B, contextTokens: 8_192)
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, resolveModel: { model })
        let question = "What did we decide about the orchard?"
        let draft = "An unsent follow-up"
        var chatID: String?
        session.draft = question
        await session.sendFirst { chatID = $0 }
        let id = try #require(chatID)
        session.draft = draft
        let watch = Task { await session.watchChat(id) }
        defer { watch.cancel() }
        await runner.waitForReply(in: id)
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .failed }

        let reopened = try await fixture.reopened()
        let thread = try #require(try await reopened.conversation(id: id))
        let version = try #require(thread.selectedPath().first)
        let replies = try await reopened.replyDetails(conversationID: id)
        let transcript = AskSession.Transcript(thread: thread, replies: replies, blobs: [:])
        await reopened.close()
        #expect(version.text == question)
        #expect(version.reply?.state == .failed)
        #expect(replies[version.id]?.failure == AskLogLine.FailureReason.notEnoughMemory.rawValue)
        let explanation = "Not enough free memory for Qwen3.5-9B-4bit right now (12.0 GB needed, 4.0 GB free)."
        let result = AskViewInputs.replyResult(
            version.reply, details: replies[version.id], canRetry: !quickAsk, canRetryFailedReply: quickAsk)
        #expect(result == .failed(explanation, recovery: .tryAgain))
        let readOnly = AskViewInputs.replyResult(version.reply, details: replies[version.id], canRetry: false)
        #expect(readOnly == .failed(explanation))
        #expect(session.draft == draft)

        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: !quickAsk, moveToTrash: nil,
                allowsFailedReplyRetry: quickAsk),
            appearance: .init())
        func recoveryMenu() -> NSMenu? {
            content.layoutSubtreeIfNeeded()
            return descendants(of: content).compactMap(\.menu).first { $0.item(withTitle: "Try Again") != nil }
        }
        try await waitFor { recoveryMenu() != nil }
        let menu = try #require(recoveryMenu())
        let retry = try #require(menu.item(withTitle: "Try Again"))
        #expect(menu.item(withTitle: "Retry") == nil)
        #expect(await service.requests == [model.id])
        #expect(NSApp.sendAction(try #require(retry.action), to: retry.target, from: retry))
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .done }
        let saved = try #require(try await fixture.store.conversation(id: id))
        let retried = try #require(saved.selectedPath().first)
        #expect(saved.turns.first?.versions.map(\.id) == [version.id, retried.id])
        #expect(saved.version(id: version.id)?.reply?.state == .failed)
        #expect(retried.text == question)
        #expect(await service.requests == [model.id, model.id])
        #expect(session.draft == draft)
    }

    /// A question that gave up on a model's check names the memory, without numbers, only when that was the cause.
    @Test(arguments: [false, true]) func aQuestionThatGaveUpOnACheckSaysWhy(memory: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = MemoryRefusal()
        let model = AskRunner.Model(id: HardwareModelTiers.qwen9B, contextTokens: 8_192) {
            if memory { throw LLMServiceError.notEnoughMemory(neededBytes: 0, freeBytes: 0) }
            throw AskRunner.Model.StillChecking()
        }
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(store: fixture.store, runner: runner, resolveModel: { model })
        var chatID: String?
        session.draft = "What did we decide about the orchard?"
        await session.sendFirst { chatID = $0 }
        let id = try #require(chatID)
        await runner.waitForReply(in: id)
        let thread = try #require(try await fixture.store.conversation(id: id))
        let version = try #require(thread.selectedPath().first)
        let details = try await fixture.store.replyDetails(conversationID: id)[version.id]
        let result = AskViewInputs.replyResult(version.reply, details: details, canRetry: true)
        #expect(result.notice?.recovery == .tryAgain)
        #expect(
            result.notice?.message
                == (memory
                    ? "Not enough free memory for Qwen3.5-9B-4bit right now."
                    : "Halo is still checking Qwen3.5-9B-4bit. Try again in a moment."))
        #expect(await service.requests.isEmpty)
    }

    /// With a smaller qualified model installed, the memory refusal offers it for this reply only (D9): the retry
    /// runs on the smaller model, and the next question still uses the chosen model.
    @Test func notEnoughMemoryOffersSmallerModelForThisReplyOnly() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = MemoryRefusal()
        let large = AskRunner.Model(id: HardwareModelTiers.qwen9B, contextTokens: 8_192)
        let specs = ModelRegistry.languageModels.filter {
            [HardwareModelTiers.qwen4B, HardwareModelTiers.qwen9B].contains($0.id)
        }
        let smaller = try #require(specs.first { $0.id == HardwareModelTiers.qwen4B })
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let session = AskSession(
            store: fixture.store, runner: runner, resolveModel: { large }, qualifiedModels: { specs })
        #expect(session.smallerModel(than: HardwareModelTiers.qwen9B)?.id == smaller.id)
        #expect(session.smallerModel(than: HardwareModelTiers.qwen4B) == nil)
        var chatID: String?
        session.draft = "What did we decide about the orchard?"
        await session.sendFirst { chatID = $0 }
        let id = try #require(chatID)
        let watch = Task { await session.watchChat(id) }
        defer { watch.cancel() }
        await runner.waitForReply(in: id)
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .failed }
        let transcript = try #require(session.transcript)
        let version = try #require(transcript.thread.selectedPath().first)
        let result = AskViewInputs.replyResult(
            version.reply, details: transcript.replies[version.id], canRetry: true,
            smallerModel: session.smallerModel(than: version.reply?.modelID)?.name)
        #expect(result.notice?.recovery == .useSmaller(model: smaller.name))
        let withoutSmaller = AskViewInputs.replyResult(
            version.reply, details: transcript.replies[version.id], canRetry: true)
        #expect(withoutSmaller.notice?.recovery == .tryAgain)

        _ = NSApplication.shared
        let content = AskThreadView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.close() }
        content.update(
            rows: AskViewInputs.rows(
                transcript, session: session, appearance: .init(), canChangeVersion: true, moveToTrash: nil),
            appearance: .init())
        let title = "Use \(smaller.name) for This Reply"
        func recoveryMenu() -> NSMenu? {
            content.layoutSubtreeIfNeeded()
            return descendants(of: content).compactMap(\.menu).first { $0.item(withTitle: title) != nil }
        }
        try await waitFor { recoveryMenu() != nil }
        let item = try #require(recoveryMenu()?.item(withTitle: title))
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        try await waitFor { session.transcript?.thread.selectedPath().first?.reply?.state == .done }
        #expect(await service.requests == [large.id, smaller.id])
        #expect(session.modelID == large.id)

        session.draft = "And the pears?"
        await session.sendFollowUp(in: id)
        try await waitFor { await service.requests.count == 3 }
        #expect(await service.requests.last == large.id)
    }

    private actor MemoryRefusal: AskStreamingService {
        private(set) var requests: [ModelSpec.ID?] = []

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests.append(request.expectedModelID)
            if requests.count == 1 {
                throw LLMServiceError.notEnoughMemory(neededBytes: 12_000_000_000, freeBytes: 4_000_000_000)
            }
            return .init(text: "Three apple trees.", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen9B))
        }

        func cancel(requestID: UUID) async {}
    }

    actor FileCheckFailure {
        private(set) var requests: [ModelSpec.ID] = []

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            if let id = request.expectedModelID { requests.append(id) }
            throw LLMServiceError.integrity("model.safetensors")
        }

        func cancel(requestID: UUID) async {}
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func waitFor(
        _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await condition(), sourceLocation: sourceLocation)
    }

    private actor ExitingService: AskStreamingService {
        private(set) var received: [LLMRequest] = []
        private var handler: (@Sendable (LLMStreamEvent) -> Void)?
        private var exited = false

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            received.append(request)
            if received.count > 1 {
                return .init(
                    text: "We agreed to plant three apple trees.", finish: .stop,
                    stats: .init(modelID: HardwareModelTiers.qwen4B))
            }
            handler = onEvent
            let deadline = ContinuousClock.now + waitLimit(.seconds(10))
            while !exited, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            return .cancelled()
        }

        func emit(_ text: String) {
            guard let id = received.first?.id else { return }
            handler?(.init(requestID: id, sequence: 1, kind: .text(text)))
        }

        func exit() { exited = true }
        func cancel(requestID: UUID) async {}
    }
}

/// Apart from the actor, for the reason `AskRememberTests.Model` gives.
extension AskServiceExitTests.FileCheckFailure: AskStreamingService {}
