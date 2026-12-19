import AppKit
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskEditForkTests {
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
