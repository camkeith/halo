import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskEditForkTests {
    @Test func attachAsFileStagesMaterialUntilExplicitSend() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let text = "Read " + String(repeating: "these café notes. ", count: 30) + "\r\n"
        let marks = [AskInputSpan(0..<5, .typed), AskInputSpan(5..<text.utf16.count, .outside)]
        let kept = AskDraftAttachment(data: Data("Existing notes".utf8), kind: "text")
        let ref = AskAttachmentRef(blobHash: kept.hash, name: "Notes.txt", ownWriting: true)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, origins: marks, sentAt: .now,
            lookIn: .init(shipped: [.dictations]), attachments: [ref])
        let chat = try await store.createConversation(firstVersion: version, attachments: [kept], at: .now)
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        try await runner.enqueue(
            chatID: chat, versionID: version.id, model: .init(id: HardwareModelTiers.qwen4B, contextTokens: 1_250))
        await runner.waitForReply(in: chat)
        let session = AskSession(store: store, runner: runner)
        session.draft = "Separate draft"
        session.draftOrigins = [AskInputSpan(0..<8, .typed)]
        let separate = try #require(session.attachPastedText("Separate file"))
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript != nil }
        let transcript = try #require(session.transcript)
        let failed = try #require(transcript.thread.selectedPath().first)
        let details = transcript.replies[failed.id]
        let quick = AskViewInputs.replyResult(
            failed.reply, details: details, canRetry: false, canRetryFailedReply: true)
        #expect(quick.notice?.message.contains("Open in Halo") == true && quick.notice?.recovery == nil)
        #expect(AskViewInputs.replyResult(failed.reply, details: details, canRetry: false).notice?.recovery == nil)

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
            return allViews(in: content).compactMap(\.menu).first { $0.item(withTitle: "Attach as File") != nil }
        }
        try await waitUntil { recoveryMenu() != nil }
        let menu = try #require(recoveryMenu())
        #expect(menu.item(withTitle: "Retry") == nil)
        let attach = try #require(menu.item(withTitle: "Attach as File"))
        let action = try #require(attach.action)
        #expect(NSApp.sendAction(action, to: attach.target, from: attach))
        let edit = try #require(session.edit)
        let file = try #require(edit.addedFiles.first?.file)
        #expect(edit.text.isEmpty && edit.origins.isEmpty && edit.lookIn == failed.lookIn)
        #expect(edit.cards == [0] && edit.attachmentCount == 2)
        #expect(file.draft.kind == "pasted" && !file.reference.ownWriting)
        session.cancelEdit(edit.id)
        #expect(try await store.blob(hash: file.draft.hash) == nil)
        #expect(try await store.conversation(id: chat)?.turns.first?.versions == [failed])

        session.attachMessageAsFile(failed, in: "another chat")
        #expect(session.edit == nil)
        session.attachMessageAsFile(failed, in: chat)
        let next = try #require(session.edit)
        session.changeEdit(next.id) { $0.text = "Summarize these notes" }
        session.attachMessageAsFile(failed, in: chat)
        #expect(session.edit?.id == next.id)
        await session.sendEdit(next.id)
        try await waitUntil { session.transcript?.thread.selectedPath().first?.reply?.state == .searchOnly }
        let saved = try #require(try await store.conversation(id: chat))
        let fork = try #require(saved.selectedPath().first)
        #expect(saved.version(id: version.id) == failed && failed.origins == marks)
        #expect(fork.text == "Summarize these notes" && fork.lookIn == failed.lookIn)
        #expect(fork.attachments == [ref, file.reference])
        #expect(try await store.blobData(hash: file.draft.hash) == Data(text.utf8))
        #expect(session.draft == "Separate draft" && session.draftOrigins == [AskInputSpan(0..<8, .typed)])
        #expect(session.draftFiles.map(\.id) == [separate.id])
        session.attachMessageAsFile(failed, in: chat)
        #expect(session.edit == nil)
    }

    @Test func attachAsFileRequiresSpaceForAnotherCard() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let file = AskDraftAttachment(data: Data("Existing notes".utf8), kind: "text")
        let refs = (0..<AskAttachmentLimits.perMessage).map { AskAttachmentRef(blobHash: file.hash, name: "\($0).txt") }
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Long question", sentAt: .now,
            lookIn: .init(shipped: [.dictations]), attachments: refs)
        let chat = try await store.createConversation(firstVersion: version, attachments: [file], at: .now)
        let id = try await store.beginReply(versionID: version.id, at: .now)
        try await store.finishReply(
            id: id, state: .failed, text: "", modelID: nil, durationMs: 1, sources: [],
            failure: AskLogLine.FailureReason.tooLong.rawValue, at: .now)
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        let watch = Task { await session.watchChat(chat) }
        defer { watch.cancel() }
        try await waitUntil { session.transcript != nil }
        let failed = try #require(session.transcript?.thread.selectedPath().first)
        #expect(!session.canAttachMessageAsFile(failed, in: chat))
        session.attachMessageAsFile(failed, in: chat)
        #expect(session.edit == nil)
    }

    @Test func editRemovesOneCardAndPreviousVersionRestoresBothCardsAndOriginalAnswer() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let kept = AskDraftAttachment(data: Data("Keep this synthetic file".utf8), kind: "text")
        let dropped = AskDraftAttachment(data: Data("Drop this synthetic file".utf8), kind: "text")
        let refs = [
            AskAttachmentRef(blobHash: kept.hash, name: "Keep.txt"),
            AskAttachmentRef(blobHash: dropped.hash, name: "Drop.txt"),
        ]
        var scope = AskScope(shipped: [.dictations, .chats])
        scope.toggle(kind: .chats)
        let quote = "We promised Dev the deck."
        let dictation = try await store.insertDictation(rawText: quote, cleanedText: nil, bundleID: nil, createdAt: now)
        let thread = AskThread.start(text: "What did we promise Dev?", attachments: refs, lookIn: scope, at: now)
        let first = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [kept, dropped], at: now)
        let reply = try await store.beginReply(versionID: first.id, at: now)
        let answer = "Original answer [1]."
        try await store.finishReply(
            id: reply, state: .done, text: answer, modelID: HardwareModelTiers.qwen4B, durationMs: 10,
            sources: [.init(number: 1, kind: "dictation", itemID: dictation, excerpt: quote)], at: now)

        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, thread.id))
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        let session = AskSession(store: store, runner: runner)
        #expect(session.scope.isEverything)
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)

        func nativeButton(_ name: String) -> NSButton? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == name }
        }
        try await waitUntil { nativeButton("Edit") != nil }
        try #require(nativeButton("Edit")).performClick(nil)
        try await waitUntil("The Edit action did not create a draft") { session.edit?.versionID == first.id }
        #expect(session.edit?.lookIn == scope)
        let unchanged = try #require(session.edit)
        await session.sendEdit(unchanged.id)
        #expect(session.edit == nil)
        #expect(try await store.conversation(id: thread.id)?.turns.first?.versions.map(\.id) == [first.id])
        try await waitUntil { nativeButton("Edit") != nil }
        try #require(nativeButton("Edit")).performClick(nil)
        try await waitUntil { session.edit?.id != nil && session.edit?.id != unchanged.id }
        let draft = try #require(session.edit)
        let original = try #require(session.transcript)
        #expect(
            AskViewInputs.message(original, version: first, now: now, edit: draft).cards.map(\.name) == [
                "Keep.txt", "Drop.txt",
            ])
        // SwiftUI's controls aren't exposed in the detached window's accessibility tree. Call their handlers directly.
        session.removeEditCard(draft.id, index: 1)
        #expect(
            AskViewInputs.message(original, version: first, now: now, edit: session.edit).cards.map(\.name) == [
                "Keep.txt"
            ])
        // The attachment change alone must be enough to fork.
        await session.sendEdit(draft.id)
        try await waitUntil {
            session.transcript?.thread.selectedPath().first.map { $0.ordinal == 2 && $0.reply?.state == .searchOnly }
                == true
        }
        let fork = try #require(try await store.conversation(id: thread.id)?.selectedPath().first)
        #expect(fork.attachments == [refs[0]])
        #expect(fork.lookIn == scope)
        #expect(fork.text == first.text)
        let details = try await store.replyDetails(conversationID: thread.id)[fork.id]
        #expect(details?.evidence?.kinds == ["dictations"])

        await session.stepVersion(fork.id, by: -1)
        try await waitUntil { session.transcript?.thread.selectedPath().first?.id == first.id }
        let restored = try #require(try await store.conversation(id: thread.id)?.selectedPath().first)
        #expect(restored.attachments == refs)
        #expect(restored.reply?.text == answer)
        #expect(session.transcript?.replies[first.id]?.sources.map(\.itemID) == [dictation])
        #expect(try await store.blobData(hash: kept.hash) == Data("Keep this synthetic file".utf8))
        #expect(try await store.blobData(hash: dropped.hash) == Data("Drop this synthetic file".utf8))
        try await waitUntil {
            session.transcript?.thread.versionLabel(turnID: first.turnID) == "1/2"
                && nativeButton("Retry") != nil
        }
        try #require(nativeButton("Retry")).performClick(nil)
        try await waitUntil {
            session.transcript?.thread.selectedPath().first.map { $0.ordinal == 3 && $0.reply?.state == .searchOnly }
                == true
        }
        let retried = try #require(try await store.conversation(id: thread.id)?.selectedPath().first)
        #expect(retried.text == first.text)
        #expect(retried.lookIn == scope)
        #expect(retried.attachments == refs)
        #expect(retried.reply?.id != reply)
    }

    @Test func inlineAddFilesKeepsNewAttachmentInTheForkOnly() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let originalFile = AskDraftAttachment(data: Data("Original fixture".utf8), kind: "text")
        let originalRef = AskAttachmentRef(blobHash: originalFile.hash, name: "Original.txt")
        let addedBytes = Data("Additional fixture".utf8)
        let addedHash = AskDraftAttachment(data: addedBytes, kind: "text").hash
        let addedURL = fixture.support.appending(path: "Additional.txt")
        try addedBytes.write(to: addedURL)
        let thread = AskThread.start(
            text: "Find the fixture", attachments: [originalRef], lookIn: .init(shipped: [.dictations, .chats]), at: now
        )
        let first = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [originalFile], at: now)
        let reply = try await store.beginReply(versionID: first.id, at: now)
        let answer = "The original answer."
        try await store.finishReply(
            id: reply, state: .done, text: answer, modelID: HardwareModelTiers.qwen4B, durationMs: 10,
            sources: [], at: now)

        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        library.state.open(.item(.chat, thread.id))
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials)
        var chooserCount = 0
        weak var chooserWindow: NSWindow?
        let session = AskSession(
            store: store, runner: runner,
            chooseFiles: { window in
                chooserCount += 1
                chooserWindow = window
                return [addedURL]
            })
        session.draft = "Independent composer draft"
        let controller = MainWindowController(model: library, ask: session)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        let content = try #require(window.contentView)

        func button(_ title: String) -> NSButton? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.first {
                $0.identifier?.rawValue == title || $0.title == title
            }
        }
        try await waitUntil { button("Edit") != nil }
        try #require(button("Edit")).performClick(nil)
        try await waitUntil { session.edit?.versionID == first.id }
        let draftID = try #require(session.edit?.id)
        try await waitUntil("The inline editor did not expose Add Files") { button("Add Files…") != nil }
        try #require(button("Add Files…")).performClick(nil)
        try await waitUntil("The selected file did not appear in the inline edit") {
            guard let transcript = session.transcript, let edit = session.edit, edit.id == draftID else { return false }
            return AskViewInputs.message(transcript, version: first, now: now, edit: edit).cards.map(\.name)
                == ["Original.txt", "Additional.txt"]
        }
        #expect(chooserCount == 1)
        #expect(chooserWindow === window)
        #expect(try await store.blob(hash: addedHash) == nil)
        #expect(session.draftFiles.isEmpty)
        #expect(session.draft == "Independent composer draft")

        await session.sendEdit(draftID)
        try await waitUntil {
            session.transcript?.thread.selectedPath().first.map { $0.ordinal == 2 && $0.reply?.state == .searchOnly }
                == true
        }
        let fork = try #require(session.transcript?.thread.selectedPath().first)
        let addedRef = AskAttachmentRef(blobHash: addedHash, name: "Additional.txt")
        #expect(fork.attachments == [originalRef, addedRef])
        #expect(fork.text == first.text)
        #expect(fork.lookIn == first.lookIn)
        await session.stepVersion(fork.id, by: -1)
        try await waitUntil { session.transcript?.thread.selectedPath().first?.id == first.id }

        let reopened = try await fixture.reopened()
        let saved = try #require(try await reopened.conversation(id: thread.id))
        let restored = try #require(saved.selectedPath().first)
        #expect(restored.id == first.id)
        #expect(restored.attachments == [originalRef])
        #expect(restored.reply?.text == answer)
        #expect(saved.version(id: fork.id)?.attachments == [originalRef, addedRef])
        #expect(try await reopened.blobData(hash: addedHash) == addedBytes)
    }

    private func waitUntil(
        _ message: Comment? = nil, at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), message, sourceLocation: location)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("The search-only fixture must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}
