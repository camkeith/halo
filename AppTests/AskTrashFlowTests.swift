import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskTrashFlowTests {
    @Test func openChatMovesToTrashAndWindowUndoRestoresEveryVersion() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let id = try await store.insertNote(title: "Synthetic note", body: "noteneighbor", createdAt: now)
        let bytes = Data("Synthetic attachment".utf8)
        let blob = AskDraftAttachment(data: bytes, kind: "text")
        let card = AskAttachmentRef(blobHash: blob.hash, name: "Fixture.txt")
        var thread = AskThread.start(
            text: "firstquestion", attachments: [card], lookIn: AskScope(shipped: [.dictations]), at: now)
        let first = try #require(thread.selectedPath().first)
        try await store.createConversation(id: id, firstVersion: first, attachments: [blob], at: now)
        let fork = thread.edit(versionID: first.id, text: "otherquestion", attachments: [], at: now)
        let second = try #require(fork)
        try await store.addVersion(turnID: first.turnID, version: second, attachments: [], select: true)
        for version in [first, second] {
            let reply = try await store.beginReply(versionID: version.id, at: now)
            try await store.finishReply(
                id: reply, state: .done, text: "Answer to \(version.text)", modelID: nil, durationMs: nil,
                sources: [], at: now)
        }
        let original = try #require(try await store.conversation(id: id))
        let details = try await store.replyDetails(conversationID: id)
        let library = await model(store)
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        let controller = MainWindowController(model: library, ask: session)
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }
        library.state.open(.item(.chat, id))
        try #require(library.state.path.last == .item(.chat, id))
        let undo = try #require(controller.window.undoManager)
        var announcement: String?
        library.announce = { announcement = $0 }

        controller.perform(.moveToTrash)
        try await waitUntil { library.state.path.isEmpty && library.state.trash.count == 1 && undo.canUndo }
        #expect(undo.undoActionName == "Move Chat to Trash")
        #expect(announcement == "Moved chat to Trash. Press Command-Z to undo.")
        #expect(library.state.trashRows.map(\.id) == [LibraryWindowState.rowID(.chat, id)])
        #expect(try await store.trashRows().map(\.kind) == [.chat])
        #expect(try await store.search(.chat, query: "firstquestion").isEmpty)
        #expect(try await store.search(.note, query: "noteneighbor") == [id])
        #expect(try await store.blobData(hash: blob.hash) == bytes)

        undo.undo()
        try await waitUntil { library.state.trash.isEmpty }
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.conversation(id: id) == original)
        #expect(try await store.replyDetails(conversationID: id) == details)
        #expect(try await store.blobData(hash: blob.hash) == bytes)
        #expect(try await store.search(.chat, query: "firstquestion") == [id])
        #expect(try await store.search(.note, query: "noteneighbor") == [id])
    }

    @Test func trashStopsWritingAndUndoKeepsThePartialWithoutSendingTheDraft() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let bytes = Data("Original attachment".utf8)
        let blob = AskDraftAttachment(data: bytes, kind: "text")
        let card = AskAttachmentRef(blobHash: blob.hash, name: "Original.txt")
        let scope = AskScope(shipped: [.dictations])
        let thread = AskThread.start(text: "First question", attachments: [card], lookIn: scope, at: .now)
        let first = try #require(thread.selectedPath().first)
        let id = try await store.createConversation(firstVersion: first, attachments: [blob], at: .now)
        let service = HeldGeneration()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        let library = await self.model(store)
        library.askRunner = runner
        let controller = MainWindowController(model: library, ask: AskSession(store: store, runner: runner))
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }
        library.state.open(.item(.chat, id))
        let undo = try #require(controller.window.undoManager)
        try await runner.enqueue(chatID: id, versionID: first.id, model: model)
        let deadline = ContinuousClock.now + .seconds(2)
        while await runner.preview(in: id)?.text != "Original partial", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await runner.preview(in: id)?.text == "Original partial")
        let draft = AskDraftAttachment(data: Data("Unsent attachment".utf8), kind: "text")
        let draftCard = AskAttachmentRef(blobHash: draft.hash, name: "Draft.txt")
        let next = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Follow-up", sentAt: .now, lookIn: scope,
            attachments: [draftCard])
        try await runner.queueMessage(in: id, version: next, attachments: [draft], model: model)

        controller.perform(.moveToTrash)
        try await waitUntil { library.state.trash.count == 1 && undo.canUndo }
        #expect(await runner.preview(in: id) == nil)
        #expect(try await store.conversation(id: id)?.selectedPath().first?.reply?.state == .stopped)
        #expect(try await store.trashRows().map(\.id) == [id])

        undo.undo()
        try await waitUntil { library.state.trash.isEmpty }
        let restored = try #require(try await store.conversation(id: id))
        #expect(restored.selectedPath().map(\.id) == [first.id])
        #expect(restored.version(id: first.id)?.reply?.text == "Original partial")
        #expect(restored.version(id: first.id)?.attachments == [card])
        #expect(try await store.blobData(hash: blob.hash) == bytes)
        #expect(try await store.blob(hash: draft.hash) == nil)
        #expect(await runner.queuedMessage(in: id)?.version == next)
        #expect(await runner.queuedMessage(in: id)?.attachments.map(\.hash) == [draft.hash])
        #expect(await service.requestCount == 1)
        await runner.stopAll()
    }

    @Test func trashActionsNeverRestoreOrEraseTheNoteWithTheSameID() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let id = try await store.insertNote(title: "Synthetic note", body: "noteneighbor", createdAt: now)
        let thread = AskThread.start(text: "Synthetic chat", lookIn: AskScope(shipped: [.dictations]), at: now)
        try await store.createConversation(
            id: id, firstVersion: try #require(thread.selectedPath().first), attachments: [], at: now)
        try await store.trashNote(id: id, at: now)
        try await store.trashConversation(id: id, at: now)
        let library = await model(store)
        let actions = library.makeActions()
        let chat = try #require(library.state.trashRows.first { $0.title == "Synthetic chat" })
        let note = try #require(library.state.trashRows.first { $0.title == "Synthetic note" })
        #expect(chat.id != note.id)

        actions.restore([chat.id])
        try await waitUntil { library.state.trashRows.map(\.title) == ["Synthetic note"] }
        #expect(try await store.trashRows().map(\.kind) == [.note])
        #expect(try await store.recentConversations(limit: 5).map(\.id) == [id])

        try await store.trashConversation(id: id, at: now)
        await library.reload()
        actions.deleteNow(chat.id)
        try await waitUntil { library.state.trashRows.map(\.title) == ["Synthetic note"] }
        #expect(try await store.conversation(id: id) == nil)
        #expect(try await store.trashRows().map(\.kind) == [.note])
    }

    private func model(_ store: LocalStore) async -> LibraryWindowModel {
        let registry = LibrarySectionRegistry(shipped: [.home, .ask, .notes, .dictations])
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        return library
    }

    private func waitUntil(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), sourceLocation: location)
    }

    private actor HeldGeneration: AskStreamingService {
        private(set) var requestCount = 0

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requestCount += 1
            onEvent(.init(requestID: request.id, sequence: 1, kind: .text("Original partial")))
            try await Task.sleep(for: .seconds(10))
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("The Trash fixture must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
