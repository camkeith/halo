import AppKit
import HaloCore
import HaloUI
import Testing
import Vision

@testable import Halo
@testable import HaloData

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
        let session = AskSession(store: store, runner: runner, resolveModel: { model })
        let controller = MainWindowController(model: library, ask: session)
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, id))
        controller.show()
        let undo = try #require(controller.window.undoManager)
        try await runner.enqueue(chatID: id, versionID: first.id, model: model)
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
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
        library.state.open(.item(.chat, id))
        try await waitUntil { session.transcript?.thread.id == id && session.refusedFollowUp != nil }
        let recovery = try #require(session.refusedFollowUp)
        #expect(recovery.message.version == next)
        #expect(recovery.message.attachments.map(\.hash) == [draft.hash])
        #expect(!recovery.canRetry(after: first.id))
        #expect(session.canRestoreRefusedFollowUp)
        #expect(session.queuedMessage == nil)
        #expect(await service.requestCount == 1)

        session.draft = "New question"
        await session.sendFollowUp(in: id)
        #expect(session.draft == "New question")
        await session.handleQueueRecovery(.remove, in: id, versionID: next.id)
        try await waitUntil { session.refusedFollowUp == nil }
        await session.sendFollowUp(in: id)
        try await waitUntil {
            session.preview?.text == "Original partial"
                && session.transcript?.thread.selectedPath().last?.text == "New question"
        }
        session.draft = "New queued message"
        await session.sendFollowUp(in: id)
        try await waitUntil { session.queuedMessage != nil }
        let queued = try #require(session.queuedMessage)
        #expect(queued.version.text == "New queued message")
        #expect(queued.attachments.isEmpty)
        await session.sendQueuedMessageNow(in: id, versionID: queued.version.id)
        let sent = try #require(try await store.conversation(id: id)?.selectedPath().last)
        #expect(sent.text == "New queued message")
        #expect(sent.attachments.isEmpty)
        #expect(try await store.blob(hash: draft.hash) == nil)
        await runner.stopAll()
    }

    /// Settings › Ask › Delete All Chats › Erase Immediately while a reply writes: the run stops, nothing of it stays
    /// in memory, and Quit has nothing left to save.
    @Test func eraseAllChatsStopsTheWritingReplyAndQuitCanFinish() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let service = HeldGeneration()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        let library = await model(store)
        library.askRunner = runner
        var detached = 0
        library.host.chatRemoved = { id in if id == nil { detached += 1 } }
        let id = try await writingChat(in: store, runner: runner)
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, id))
        let undo = UndoManager()

        try await library.deleteAllChats(erase: true, undoManager: undo)
        #expect(try await store.conversation(id: id) == nil)
        #expect(await runner.preview(in: id) == nil)
        #expect(await !runner.hasPendingReply(in: id))
        #expect(await runner.drainForQuit())
        #expect(library.state.path.isEmpty)
        #expect(library.chatsErased == 1)
        #expect(detached == 1)
        #expect(!undo.canUndo)
    }

    /// Delete on a refused message, from any window: the chat lists read again and a question that names the chat closes.
    @Test func anErasedMessageLeavesTheChatLists() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let library = await model(store)
        let text = "Remember that my PIN is 4821"
        let thread = AskThread.start(text: text, attachments: [], lookIn: AskScope(shipped: []), at: .now)
        let sent = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: sent, attachments: [], at: .now)
        library.state.alert = .deleteChat(id: thread.id, title: text)
        try await Task.sleep(for: .milliseconds(300))
        #expect(library.chatsErased == 0)
        _ = try await store.eraseRefusedMessage(versionID: sent.id)
        try await waitUntil { library.chatsErased == 1 && library.state.alert == nil }
    }

    /// A chat erased behind the runner (another path, another store) leaves a reply with no row to save to.
    @Test func aReplyWhoseChatWasErasedDoesNotHoldUpQuit() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let runner = AskRunner(store: fixture.store, service: HeldGeneration(), tier: .essentials)
        let id = try await writingChat(in: fixture.store, runner: runner)
        try await fixture.store.deleteAllConversationsNow()
        #expect(await runner.drainForQuit())
        #expect(await runner.preview(in: id) == nil)
    }

    /// A save that failed for another reason, whose chat was erased before the retry.
    @Test func anUnsavedReplyIsDroppedWithItsChat() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let runner = AskRunner(
            store: fixture.store, service: HeldGeneration(), tier: .essentials,
            beforeSavingReply: { if $0 == .finish { throw StoreError.fileSystem } })
        let id = try await writingChat(in: fixture.store, runner: runner)
        await runner.stop(chatID: id)
        #expect(await runner.preview(in: id)?.saveFailed == true)
        #expect(await !runner.drainForQuit())
        try await fixture.store.deleteAllConversationsNow()
        #expect(await runner.drainForQuit())
        #expect(await !runner.hasPendingReply(in: id))
    }

    /// Delete All Chats › Move to Trash: the main window shows Trash at once, and one Undo in the Settings window, by
    /// ⌘Z or the toast, puts every chat back.
    @Test(arguments: [false, true])
    func trashAllChatsRefreshesTheWindowAndOneUndoRestoresThemAll(throughToast: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let runner = AskRunner(store: store, service: HeldGeneration(), tier: .essentials)
        let library = await model(store)
        library.askRunner = runner
        let mainUndo = UndoManager()
        library.undoManager = { mainUndo }
        var toast: (count: Int, undo: @MainActor () -> Bool)?
        var retired = 0
        library.host.allChatsTrashed = { toast = ($0, $1) }
        library.host.allChatsUndone = { retired += 1 }
        let writing = try await writingChat(in: store, runner: runner)
        let other = AskThread.start(text: "Other question", lookIn: AskScope(shipped: [.dictations]), at: .now)
        try await store.createConversation(
            id: other.id, firstVersion: try #require(other.selectedPath().first), attachments: [], at: .now)
        let ids = Set([writing, other.id])
        let settingsUndo = UndoManager()

        try await library.deleteAllChats(erase: false, undoManager: settingsUndo)
        #expect(Set(library.state.trashRows.map(\.itemID)) == ids)
        #expect(try await store.recentConversations(limit: 5).isEmpty)
        let kept = try await store.conversation(id: writing)?.selectedPath().first?.reply
        #expect(kept?.state == .stopped)
        #expect(kept?.text == "Original partial")
        #expect(settingsUndo.undoActionName == "Delete All Chats")
        #expect(!mainUndo.canUndo)
        #expect(toast?.count == 2)

        if throughToast { #expect(toast?.undo() == true) } else { settingsUndo.undo() }
        try await waitUntil { library.state.trashRows.isEmpty }
        #expect(Set(try await store.recentConversations(limit: 5).map(\.id)) == ids)
        #expect(retired == 1)
        #expect(toast?.undo() == false)
        try await waitUntil { settingsUndo.canRedo }
        settingsUndo.redo()
        try await waitUntil { library.state.trashRows.count == 2 }
    }

    /// A chat whose reply is writing "Original partial".
    private func writingChat(in store: LocalStore, runner: AskRunner) async throws -> String {
        let thread = AskThread.start(text: "Held question", lookIn: AskScope(shipped: [.dictations]), at: .now)
        let first = try #require(thread.selectedPath().first)
        let id = try await store.createConversation(id: thread.id, firstVersion: first, attachments: [], at: .now)
        try await runner.enqueue(
            chatID: id, versionID: first.id, model: .init(id: HardwareModelTiers.qwen4B, contextTokens: 8_192))
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while await runner.preview(in: id)?.text != "Original partial", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await runner.preview(in: id)?.text == "Original partial")
        return id
    }

    @Test func mountedTrashRowsExposeTheirKindAndRetention() async throws {
        try await withMountedTrash { library, _ in
            let labels = library.state.trashRows.map(\.accessibilityLabel).sorted()
            #expect(
                labels == [
                    "Harbor question, Chat, Trashed 11/20/2026, Erased in 16 days",
                    "Orchard plan, Note, Trashed 11/20/2026, Erased in 16 days",
                ])
        }
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func mountedTrashRowsNameTheirKindAndRetention() async throws {
        try await withMountedTrash { _, window in
            let retention = "Trashed 11/20/2026 Erased in 16 days"
            let chatRow = "Harbor question Chat " + retention
            let noteRow = "Orchard plan Note " + retention
            var text = ""
            let deadline = ContinuousClock.now + waitLimit(.seconds(3))
            // Both rows show the retention, and Vision sometimes drops a word: retry until every row reads (#221).
            repeat {
                try await Task.sleep(for: .milliseconds(150))
                let image = try await WindowSnapshot.capture(window)
                let request = VNRecognizeTextRequest()
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image).perform([request])
                text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            } while !(text.contains(chatRow) && text.contains(noteRow)) && ContinuousClock.now < deadline
            #expect(text.contains(chatRow), "Mounted Trash copy: \(text)")
            #expect(text.contains(noteRow), "Mounted Trash copy: \(text)")
        }
    }

    private func withMountedTrash(_ check: (LibraryWindowModel, NSWindow) async throws -> Void) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let deletedAt = try #require(ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z"))
        let noteID = try await store.insertNote(title: "Orchard plan", body: "Fixture note", createdAt: deletedAt)
        let thread = AskThread.start(text: "Harbor question", lookIn: AskScope(shipped: [.dictations]), at: deletedAt)
        try await store.createConversation(
            id: noteID, firstVersion: try #require(thread.selectedPath().first), attachments: [], at: deletedAt)
        try await store.trashNote(id: noteID, at: deletedAt)
        try await store.trashConversation(id: noteID, at: deletedAt)
        let library = await model(store)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        library.state.calendar = calendar
        library.state.fixedNow = deletedAt.addingTimeInterval(14 * 86_400)
        library.state.select(.section(.trash))
        let controller = MainWindowController(model: library)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        controller.show()
        try #require(library.state.section == .trash)
        try #require(Set(library.state.trashRows.map(\.kind)) == [.note, .chat])
        try await check(library, window)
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

    /// Empty Trash in the shipping build erases trashed chats through the store's purge path, and the window lets go
    /// of them (add-ask D58).
    @Test func emptyTrashErasesChatsInTheShippingBuild() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let bytes = Data("Trashed attachment".utf8)
        let blob = AskDraftAttachment(data: bytes, kind: "text")
        let card = AskAttachmentRef(blobHash: blob.hash, name: "Trashed.txt")
        var ids: [String] = []
        for (index, attachments) in [[card], []].enumerated() {
            let thread = AskThread.start(
                text: "Trashed chat \(index)", attachments: attachments, lookIn: AskScope(shipped: [.dictations]),
                at: now)
            let id = try await store.createConversation(
                firstVersion: try #require(thread.selectedPath().first), attachments: attachments.isEmpty ? [] : [blob],
                at: now)
            try await store.trashConversation(id: id, at: now)
            ids.append(id)
        }
        let kept = AskThread.start(text: "Kept chat", lookIn: AskScope(shipped: [.dictations]), at: now)
        let keptID = try await store.createConversation(
            firstVersion: try #require(kept.selectedPath().first), attachments: [], at: now)
        let library = LibraryWindowModel(
            store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        let notices = AskNotices(visibility: { .init() }, openChat: { _, _ in false })
        library.askNotices = notices
        notices.completed(chatID: ids[0], title: "Trashed chat 0")
        library.state.select(.section(.trash))
        try #require(library.state.trashRows.map(\.kind) == [.chat, .chat])
        #expect(library.state.allowsEmptyTrash)
        #expect(library.state.copy(for: .emptyTrash).title == "Erase 2 chats now?")
        let erased = library.chatsErased

        library.makeActions().emptyTrash()
        try await waitUntil { library.state.trashRows.isEmpty && library.chatsErased == erased + 1 }
        for id in ids { #expect(try await store.conversation(id: id) == nil) }
        #expect(try await store.trashRows().isEmpty)
        #expect((try? await store.blobData(hash: blob.hash)) == nil)
        #expect(try await store.conversation(id: keptID) != nil)
        #expect(!notices.unread.contains(ids[0]))
        #expect(!library.state.allowsEmptyTrash)
    }

    /// With notes and chats in Trash, Empty Trash erases both kinds and says so.
    @Test func emptyTrashErasesNotesAndChatsTogether() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let noteID = try await store.insertNote(title: "Trashed note", body: "notebody", createdAt: now)
        try await store.trashNote(id: noteID, at: now)
        let thread = AskThread.start(text: "Trashed chat", lookIn: AskScope(shipped: [.dictations]), at: now)
        let chatID = try await store.createConversation(
            firstVersion: try #require(thread.selectedPath().first), attachments: [], at: now)
        try await store.trashConversation(id: chatID, at: now)
        let library = await model(store)
        try #require(Set(library.state.trashRows.map(\.kind)) == [.note, .chat])
        let copy = library.state.copy(for: .emptyTrash)
        #expect(copy.title == "Erase 1 chat and 1 note now?")
        #expect(copy.message?.contains("messages, replies and unshared attachments") == true)

        library.makeActions().emptyTrash()
        try await waitUntil { library.state.trashRows.isEmpty }
        #expect(try await store.conversation(id: chatID) == nil)
        #expect(try await store.trashRows().isEmpty)
    }

    /// When the check after the purge fails with a note in Trash, the window still lets go of the erased chat: its
    /// view closes and its toast retires, and the toast says the erasure is incomplete (add-ask D58, add-small-requests D7).
    @Test func emptyTrashForgetsErasedChatsWhenTheCheckAfterThePurgeFails() async throws {
        let support = FileManager.default.temporaryDirectory.appending(
            path: "halo-empty-trash-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: support) }
        let store = LocalStore(
            root: StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev"),
            keys: MemoryKeyStore(), migrationTarget: nil, includesAsk: true,
            beforeAskDeleteCheckpoint: { throw StoreError.checkpointIncomplete })
        try await store.open()
        let now = Date.now
        let noteID = try await store.insertNote(title: "Trashed note", body: "notebody", createdAt: now)
        try await store.trashNote(id: noteID, at: now)
        let thread = AskThread.start(text: "Trashed chat", lookIn: AskScope(shipped: [.dictations]), at: now)
        let chatID = try await store.createConversation(
            firstVersion: try #require(thread.selectedPath().first), attachments: [], at: now)
        try await store.trashConversation(id: chatID, at: now)
        let library = await model(store)
        let notices = AskNotices(visibility: { .init() }, openChat: { _, _ in false })
        library.askNotices = notices
        notices.completed(chatID: chatID, title: "Trashed chat")
        try #require(notices.unread.contains(chatID))
        library.state.open(.item(.chat, chatID))
        try #require(library.state.path.last == .item(.chat, chatID))
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }
        let erased = library.chatsErased

        library.makeActions().emptyTrash()
        try await waitUntil { library.chatsErased == erased + 1 }
        #expect(try await store.conversation(id: chatID) == nil)
        #expect(!library.state.path.contains(.item(.chat, chatID)))
        #expect(!notices.unread.contains(chatID))
        try await waitUntil { library.state.trashRows.isEmpty }
        #expect(outcomes == [.erasureIncomplete(.trash)])
        await store.close()
    }

    /// A refusal before anything was erased says so. One after that never does, because a purge cannot be undone.
    @Test(arguments: [true, false])
    func emptyTrashSaysWhetherAnythingWasErased(refusedAtFirst: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let noteID = try await store.insertNote(title: "Trashed note", body: "", createdAt: now)
        try await store.trashNote(id: noteID, at: now)
        _ = try await store.addWord(term: "Cameron", at: now)
        _ = try await store.deleteAllWords(at: now)
        try await refuseDelete(store, from: refusedAtFirst ? "note" : "dictionary_entry")
        let library = await model(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }
        try #require(library.state.trashRows.count == 2)

        library.makeActions().emptyTrash()
        try await waitUntil { !outcomes.isEmpty }
        #expect(outcomes == [refusedAtFirst ? .changeNotMade(.failed) : .erasureIncomplete(.trash)])
        #expect(try await store.trashRows().count == (refusedAtFirst ? 2 : 1))
        try await waitUntil { library.state.trashRows.count == (refusedAtFirst ? 2 : 1) }
    }

    @Test(arguments: [true, false])
    func deleteNowSaysWhetherTheItemWasErased(refused: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let noteID = try await store.insertNote(title: "Trashed note", body: "", createdAt: now)
        try await store.trashNote(id: noteID, at: now)
        let library = await model(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }
        let row = try #require(library.state.trashRows.first)
        library.state.selection = [row.id]
        if refused { try await refuseDelete(store, from: "note") }
        let peer = try await fixture.reopened()
        // A read snapshot in another store keeps the WAL from being truncated after the purge commits.
        try await withReadSnapshot(of: peer) {
            library.makeActions().deleteNow(row.id)
            try await waitUntil(seconds: 10) { !outcomes.isEmpty }
        }
        #expect(outcomes == [refused ? .changeNotMade(.failed) : .erasureIncomplete(.item)])
        #expect(try await store.trashRows().isEmpty == !refused)
        #expect(library.state.selection.isEmpty == !refused)
        await peer.close()
    }

    @Test(arguments: [0, 1])
    func deleteImmediatelySaysWhetherAnythingWasErased(refusedIndex: Int) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        var ids: [String] = []
        for title in ["First", "Second"] {
            ids.append(try await store.insertNote(title: title, body: "", createdAt: .now))
        }
        try await refuseDelete(store, from: "note", id: ids[refusedIndex])
        let library = await model(store)
        var outcomes: [NoticeCatalog.LibraryOutcome] = []
        library.host.postOutcome = { outcomes.append($0) }

        library.makeActions().deleteImmediately(ids.map { LibraryWindowState.rowID(.note, $0) })
        try await waitUntil { !outcomes.isEmpty }
        #expect(outcomes == [refusedIndex == 0 ? .changeNotMade(.failed) : .erasureIncomplete(.selection)])
        #expect(try await store.libraryRows(.note).count == 2 - refusedIndex)
    }

    private func refuseDelete(_ store: LocalStore, from table: String, id: String? = nil) async throws {
        let filter = id.map { "WHEN OLD.id = '\($0)'" } ?? ""
        try await store.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER refuse_delete BEFORE DELETE ON \(table) \(filter) BEGIN
                      SELECT RAISE(ABORT, 'refused');
                    END
                    """)
        }
    }

    @Test func trashConfirmationKeepsAChatRestoredByAnotherStore() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let bytes = Data("Restored attachment".utf8)
        let blob = AskDraftAttachment(data: bytes, kind: "text")
        let card = AskAttachmentRef(blobHash: blob.hash, name: "Restored.txt")
        let now = Date.now
        let thread = AskThread.start(
            text: "Restored chat", attachments: [card], lookIn: .init(shipped: [.dictations]), at: now)
        let version = try #require(thread.selectedPath().first)
        let id = try await store.createConversation(id: thread.id, firstVersion: version, attachments: [blob], at: now)
        try await store.trashConversation(id: id, at: now)
        let library = await model(store)
        library.state.select(.section(.trash))
        let row = try #require(library.state.trashRows.first { $0.kind == .chat && $0.itemID == id })
        let notices = AskNotices(visibility: { .init() }, openChat: { _, _ in false })
        library.askNotices = notices
        notices.completed(chatID: id, title: thread.title)
        let notice = try #require(notices.notice)
        var announcements: [String] = []
        library.announce = { announcements.append($0) }

        let second = try await fixture.reopened()
        try await second.restoreConversation(id: id, at: now.addingTimeInterval(1))
        await second.close()
        try #require(try await store.recentConversations(limit: 1).first?.id == id)
        try #require(try await store.trashRows().isEmpty)
        try #require(library.state.trashRows.contains { $0.id == row.id })

        // Intercept any attempted deletion of a live chat without changing its row or its attachment.
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    CREATE TEMP TABLE attempted_live_chat_delete (id TEXT);
                    CREATE TEMP TRIGGER intercept_live_chat_delete BEFORE DELETE ON main.ask_conversation
                    WHEN OLD.trashed_at IS NULL BEGIN
                        INSERT INTO attempted_live_chat_delete VALUES (OLD.id);
                        SELECT RAISE(IGNORE);
                    END;
                    """)
        }
        library.makeActions().deleteNow(row.id)
        try await waitUntil { library.state.trashRows.isEmpty }
        let attemptedDeletes = try await store.withWrite { db in
            try db.execute(sql: "DELETE FROM attempted_live_chat_delete")
            return db.changesCount
        }
        #expect(attemptedDeletes == 0)
        #expect(try await store.conversation(id: id)?.selectedPath().first?.attachments == [card])
        #expect(try await store.blobData(hash: blob.hash) == bytes)
        #expect(!announcements.contains("Chat deleted."))
        #expect(notices.notice == notice && notices.unread.contains(id))
        await store.close()
    }

    @Test func staleTrashConfirmationLeavesARestoredReplyAndItsQueuedDraftRunning() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let scope = AskScope(shipped: [.dictations])
        let thread = AskThread.start(text: "Restored question", lookIn: scope, at: .now)
        let first = try #require(thread.selectedPath().first)
        let id = try await store.createConversation(firstVersion: first, attachments: [], at: .now)
        try await store.trashConversation(id: id, at: .now)
        let library = await model(store)
        let row = try #require(library.state.trashRows.first { $0.kind == .chat && $0.itemID == id })
        let second = try await fixture.reopened()
        try await second.restoreConversation(id: id, at: .now)
        await second.close()

        let service = HeldGeneration()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        library.askRunner = runner
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        try await runner.enqueue(chatID: id, versionID: first.id, model: model)
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while await runner.preview(in: id)?.text != "Original partial", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await runner.preview(in: id)?.text == "Original partial")
        let draft = AskVersion(turnID: UUID().uuidString, ordinal: 1, text: "Queued draft", sentAt: .now, lookIn: scope)
        try await runner.queueMessage(in: id, version: draft, attachments: [], model: model)

        library.makeActions().deleteNow(row.id)
        try await waitUntil { library.state.trashRows.isEmpty }
        #expect(await runner.isWriting())
        #expect(await runner.preview(in: id)?.text == "Original partial")
        #expect(await runner.queuedMessage(in: id)?.version == draft)
        #expect(await !runner.hasRefusedFollowUp(in: id))
        #expect(try await store.conversation(id: id)?.selectedPath().map(\.id) == [first.id])

        // The separately confirmed open-chat action still stops the run and clears the unsent draft.
        library.state.open(.item(.chat, id))
        library.deleteChatImmediately(id)
        try await waitUntil { library.state.path.isEmpty }
        #expect(try await store.conversation(id: id) == nil)
        #expect(await !runner.hasPendingReply(in: id))
        #expect(await runner.queuedMessage(in: id) == nil)
        #expect(await !runner.hasRefusedFollowUp(in: id))
        #expect(await service.requestCount == 1)
        await store.close()
    }

    @Test(arguments: [false, true])
    func trashDeleteNowClearsRetainedFollowUpAndUnreadNotice(blockUnlink: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let id = try await store.insertNote(title: "Same-ID note", body: "Keep this note", createdAt: now)
        let sharedBytes = Data("Shared attachment".utf8)
        let shared = AskDraftAttachment(data: sharedBytes, kind: "text")
        let card = AskAttachmentRef(blobHash: shared.hash, name: "Shared.txt")
        let unique = AskDraftAttachment(data: Data("Unique attachment".utf8), kind: "text")
        let uniqueCard = AskAttachmentRef(blobHash: unique.hash, name: "Unique.txt")
        let scope = AskScope(shipped: [.dictations])
        func firstVersion(_ text: String, cards: [AskAttachmentRef]) throws -> AskVersion {
            let thread = AskThread.start(text: text, attachments: cards, lookIn: scope, at: now)
            return try #require(thread.selectedPath().first)
        }
        let first = try firstVersion("Erase this chat", cards: [card, uniqueCard])
        try await store.createConversation(id: id, firstVersion: first, attachments: [shared, unique], at: now)
        let survivor = try await store.createConversation(
            firstVersion: firstVersion("Keep this chat", cards: [card]), attachments: [shared], at: now)
        try await store.trashNote(id: id, at: now)

        let service = HeldGeneration()
        let app = AppDelegate()
        app.configureLibrary(
            service: service, tier: .essentials,
            defaults: LibraryTestStore.defaults(), askVisibility: { .init() }, makeStore: { store })
        await app.openStore()
        let library = app.libraryModel
        let runner = try #require(library.askRunner)
        let controller = app.makeMainWindowController()
        controller.window.setFrameAutosaveName("")
        defer { controller.window.close() }
        let notices = try #require(controller.askNotices)

        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        try await runner.enqueue(chatID: id, versionID: first.id, model: model)
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while await runner.preview(in: id)?.text != "Original partial", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await runner.preview(in: id)?.text == "Original partial")
        let followUp = AskVersion(turnID: UUID().uuidString, ordinal: 1, text: "Unsent", sentAt: now, lookIn: scope)
        try await runner.queueMessage(in: id, version: followUp, attachments: [], model: model)
        library.moveChatToTrash(id)
        let chatRow = LibraryWindowState.rowID(.chat, id)
        // Notes ship too, so the trashed note with the same id has its own row beside the chat's.
        let noteRow = LibraryWindowState.rowID(.note, id)
        try await waitUntil { Set(library.state.trashRows.map(\.id)) == [chatRow, noteRow] }
        #expect(await runner.queuedMessage(in: id) == nil)
        var updates = await runner.updates(in: id).makeAsyncIterator()
        let refused = try #require(await updates.next()?.refused)
        #expect(refused.message.version == followUp)
        #expect(refused.parentVersionID == first.id)
        #expect(refused.reason == .replyCancelled)
        #expect(!refused.canRetry(after: first.id))
        let trashed = try #require(try await store.conversation(id: id))
        #expect(trashed.selectedPath().map(\.id) == [first.id])
        #expect(trashed.version(id: first.id)?.reply?.state == .stopped)
        notices.completed(chatID: survivor, title: "Keep this chat")
        notices.completed(chatID: id, title: "Erase this chat")
        try #require(notices.notice?.chatID == id)

        let directory = fixture.root.appending(path: "Attachments", directoryHint: .isDirectory)
        func setPermissions(_ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: directory.path)
        }
        func fileCount() throws -> Int {
            try FileManager.default.contentsOfDirectory(atPath: directory.path).count
        }
        try #require(fileCount() == 2)
        defer { try? setPermissions(0o700) }
        if blockUnlink { try setPermissions(0o500) }
        var announcement: String?
        library.announce = { announcement = $0 }
        library.makeActions().deleteNow(chatRow)
        try await waitUntil { library.state.trashRows.map(\.id) == [noteRow] }
        #expect(library.state.alert == nil)
        #expect(announcement == "Chat deleted.")
        #expect(await runner.queuedMessage(in: id) == nil)
        #expect(await !runner.hasRefusedFollowUp(in: id))
        #expect(notices.unread == [survivor])
        #expect(notices.notice == nil)
        #expect(try await store.conversation(id: id) == nil)
        #expect(try await store.trashRows().map(\.kind) == [.note])
        #expect(try await store.conversation(id: survivor)?.selectedPath().first?.attachments == [card])
        #expect(try await store.blobData(hash: shared.hash) == sharedBytes)
        #expect(try fileCount() == (blockUnlink ? 2 : 1))
        try setPermissions(0o700)
        try await store.runRetention(at: now)
        #expect(try fileCount() == 1)
        #expect(try await store.blobData(hash: shared.hash) == sharedBytes)
        #expect(await service.requestCount == 1)
    }

    @Test func deleteImmediatelyConfirmsBeforeErasingOnlyTheOpenChat() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let sharedBytes = Data("Shared attachment".utf8)
        let shared = AskDraftAttachment(data: sharedBytes, kind: "text")
        let unique = AskDraftAttachment(data: Data("Unique attachment".utf8), kind: "text")
        let sharedCard = AskAttachmentRef(blobHash: shared.hash, name: "Shared.txt")
        let uniqueCard = AskAttachmentRef(blobHash: unique.hash, name: "Unique.txt")
        let scope = AskScope(shipped: [.dictations])
        func firstVersion(_ text: String, cards: [AskAttachmentRef]) throws -> AskVersion {
            let thread = AskThread.start(text: text, attachments: cards, lookIn: scope, at: now)
            return try #require(thread.selectedPath().first)
        }
        let id = try await store.createConversation(
            firstVersion: firstVersion("Erase this chat", cards: [sharedCard, uniqueCard]),
            attachments: [shared, unique], at: now)
        let neighbor = try await store.createConversation(
            firstVersion: firstVersion("Keep this chat", cards: [sharedCard]), attachments: [shared], at: now)
        let library = await model(store)
        let service = HeldGeneration()
        let runner = AskRunner(store: store, service: service, tier: .essentials)
        library.askRunner = runner
        let controller = MainWindowController(model: library, ask: AskSession(store: store, runner: runner))
        let window = controller.window
        window.setFrameAutosaveName("")
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        controller.show()
        library.state.open(.item(.chat, id))
        let menu = withAppMenusKept { MainMenu.make(registry: library.state.registry) }
        let item = try #require(menu.item(withTitle: "File")?.submenu?.item(withTitle: "Delete Immediately…"))
        #expect(ShortcutCollisions.chord(item) == KeyChord(KeyChord.deleteKey, [.option, .command]))
        let action = try #require(item.action)
        let original = try #require(try await store.conversation(id: id))

        func startDelete() async throws -> NSView {
            try #require(window.makeFirstResponder(nil))
            try #require(controller.validateMenuItem(item))
            try #require(NSApp.sendAction(action, to: controller, from: item))
            try await waitUntil { window.attachedSheet != nil }
            return try #require(window.attachedSheet?.contentView)
        }
        // SwiftUI publishes the sheet's buttons only while an assistive client is on.
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        func press(_ title: String, in sheet: NSView) async throws {
            var button: NSObject?
            try await waitUntil {
                sheet.layoutSubtreeIfNeeded()
                button = Self.accessibilityButton(title, in: sheet)
                return button != nil
            }
            _ = button?.perform(NSSelectorFromString("accessibilityPerformPress"))
        }

        let sheet = try await startDelete()
        let copy = library.state.copy(for: .deleteChat(id: id, title: "Erase this chat"))
        #expect(library.state.alert == .deleteChat(id: id, title: "Erase this chat"))
        #expect(copy.isDestructive && copy.title.contains("Erase this chat"))
        for kind in ["messages", "versions", "replies", "attachments"] {
            #expect(copy.message?.contains(kind) == true)
        }
        #expect(!controller.validateMenuItem(item))
        try await press("Cancel", in: sheet)
        try await waitUntil { window.attachedSheet == nil }
        #expect(try await store.conversation(id: id) == original)
        #expect(try await store.trashRows().isEmpty)
        #expect(try await store.blob(hash: unique.hash) != nil)
        #expect(library.state.path.last == .item(.chat, id))

        let version = try #require(original.selectedPath().first)
        let model = AskRunner.Model(id: HardwareModelTiers.qwen4B, contextTokens: 8_192)
        try await runner.enqueue(chatID: id, versionID: version.id, model: model)
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while await runner.preview(in: id)?.text != "Original partial", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await runner.preview(in: id)?.text == "Original partial")
        let queued = AskVersion(turnID: UUID().uuidString, ordinal: 1, text: "Unsent", sentAt: now, lookIn: scope)
        try await runner.queueMessage(in: id, version: queued, attachments: [], model: model)

        let confirmation = try await startDelete()
        try await press("Delete Immediately", in: confirmation)
        try await waitUntil { library.state.path.isEmpty }
        #expect(try await store.conversation(id: id) == nil)
        #expect(await runner.preview(in: id) == nil)
        #expect(await runner.queuedMessage(in: id) == nil)
        #expect(await service.requestCount == 1)
        #expect(try await store.conversation(id: neighbor)?.selectedPath().first?.attachments == [sharedCard])
        #expect(try await store.blobData(hash: shared.hash) == sharedBytes)
        #expect(try await store.blob(hash: unique.hash) == nil)
        #expect(try await store.trashRows().isEmpty)
        #expect(window.undoManager?.canUndo == false)
    }

    /// SwiftUI's accessibility nodes answer the selectors without conforming to `NSAccessibilityProtocol`.
    static func accessibilityButton(_ title: String, in element: NSObject, depth: Int = 0) -> NSObject? {
        func attribute(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        if attribute("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
            attribute("accessibilityLabel") as? String == title || attribute("accessibilityTitle") as? String == title
        {
            return element
        }
        guard depth < 40 else { return nil }
        for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
            if let found = accessibilityButton(title, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Keep chats deletes an old chat while it is open: the window closes it, Quick Ask lets go of it and Recent reads
    /// again. The hourly pass and the Settings confirmation both go through `chatsExpired`.
    @Test func keepChatsClosesAnExpiredOpenChat() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let old = Date.now.addingTimeInterval(-40 * 86_400)
        let expiring = AskThread.start(text: "old question", lookIn: AskScope(shipped: [.dictations]), at: old)
        try await store.createConversation(
            id: expiring.id, firstVersion: try #require(expiring.selectedPath().first), attachments: [], at: old)
        let kept = AskThread.start(text: "new question", lookIn: AskScope(shipped: [.dictations]), at: .now)
        try await store.createConversation(
            id: kept.id, firstVersion: try #require(kept.selectedPath().first), attachments: [], at: .now)
        let library = await model(store)
        var removed: [String?] = []
        library.host.chatRemoved = { removed.append($0) }
        library.state.select(.section(.ask))
        library.state.open(.askChatList)
        library.state.open(.item(.chat, expiring.id))
        library.state.selection = [LibraryWindowState.rowID(.chat, expiring.id)]
        let revision = library.chatsRevision

        let expired = try await store.expireChats(keepDays: 30, at: .now)
        #expect(expired == [expiring.id])
        await library.chatsExpired(expired)
        #expect(library.state.path == [.askChatList])
        #expect(library.state.selection.isEmpty)
        #expect(removed == [expiring.id])
        #expect(library.chatsRevision != revision)

        await library.chatsExpired([])
        #expect(removed == [expiring.id])
        #expect(try await store.conversation(id: kept.id) != nil)
    }

    private func model(_ store: LocalStore) async -> LibraryWindowModel {
        let registry = LibrarySectionRegistry(shipped: [.home, .ask, .notes, .dictations])
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        return library
    }

    private func waitUntil(
        seconds: Double = 2, at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(seconds))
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
            try await Task.sleep(for: waitLimit(.seconds(10)))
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
