import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo
@testable import HaloData
@testable import HaloModels

@Suite @MainActor struct AskFirstSendNavigationTests {
    @Test(arguments: [false, true])
    func openingAnotherChatDuringTheFirstSaveKeepsItsObserver(editDraft: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        await fixture.store.close()
        let saving = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let store = LocalStore(
            root: fixture.root, keys: fixture.keys, migrationTarget: nil,
            beforeAskAttachmentDirectorySync: { _ in
                // The store syncs Attachments and then its parent. Pause only at the first sync.
                let firstSync = saving.withLock { started in
                    guard !started else { return false }
                    started = true
                    return true
                }
                guard firstSync else { return }
                guard release.wait(timeout: .now() + 15) == .success else { throw StoreError.fileSystem }
            })
        try await store.open()
        let existing = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: "Jon's plan", sentAt: .now, lookIn: .init(shipped: [.chats]))
        let selected = try await store.createConversation(firstVersion: existing, attachments: [], at: .now)
        let endpoint = try #require(URL(string: "https://search.example.invalid/query"))
        let web = try #require(
            AskWebSearch(
                provider: "Fixture Search", endpoint: endpoint, maximumQueryBytes: 64,
                egress: ModelEgressPolicy(isOffline: false)
            ) { _ in
                Issue.record("Leaving the composer must revoke the search")
                return .results([])
            })
        let runner = AskRunner(store: store, service: NoGeneration(), tier: .essentials, webSearch: web)
        let session = AskSession(store: store, runner: runner)
        session.draft = "Cameron's question"
        let card = try #require(session.attachPastedText("Project details"))
        let review = try #require(session.reviewWeb("Public weather", in: nil))
        let send = Task {
            await session.sendFirst(webReview: review) { _ in Issue.record("The saved chat reopened") }
        }
        try #require(await eventually { saving.withLock { $0 } })
        // Claim the selected chat before the store can finish the first write.
        let watch = Task.immediate { await session.watchChat(selected) }
        defer { watch.cancel() }
        if editDraft { session.updateDraft("Next question") }
        release.signal()
        await send.value

        #expect(session.draft == (editDraft ? "Next question" : ""))
        #expect(session.draftFiles.isEmpty)
        let saved = try #require(session.recent.first { $0.id != selected })
        await runner.waitForReply(in: saved.id)
        let sent = try #require(try await store.conversation(id: saved.id)?.selectedPath().first)
        #expect(sent.text == "Cameron's question")
        #expect(sent.attachments == [card.file.reference])
        #expect(sent.reply?.state == .searchOnly)
        try #require(await eventually { session.transcript?.thread.id == selected })
        try await store.renameConversation(id: selected, title: "Revised plan", at: .now)
        #expect(await eventually { session.transcript?.thread.title == "Revised plan" })
        watch.cancel()
        await watch.value
        await store.close()
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Search-only Ask called the language model")
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}
