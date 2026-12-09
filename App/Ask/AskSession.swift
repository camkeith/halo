import Foundation
import HaloCore
import HaloData
import Observation

/// The library owner supplies the draft and routes; the app-owned runner owns evidence retrieval.
@Observable final class AskSession {
    struct Transcript {
        let thread: AskThread
        let replies: [String: AskReplyDetails]
    }

    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let runner: AskRunner
    @ObservationIgnored private var chatRead = UUID()
    var draft = ""
    private(set) var isSending = false
    private(set) var notice: String?
    private(set) var recent: [AskConversationRow] = []
    private(set) var transcript: Transcript?
    private(set) var scope = AskScope(shipped: [.dictations, .chats])

    init(store: LocalStore, runner: AskRunner) {
        self.store = store
        self.runner = runner
    }

    var canSend: Bool { !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func updateScope(_ id: String) {
        if id == "everything" {
            scope.everything()
        } else if let kind = AskScope.Kind(rawValue: id) {
            scope.toggle(kind: kind)
        }
    }

    func refreshRecent() async {
        if let rows = try? await store.recentConversations(limit: 5), !Task.isCancelled { recent = rows }
    }

    func showChat(_ id: String) async {
        let read = UUID()
        chatRead = read
        do {
            guard let thread = try await store.conversation(id: id) else { throw StoreError.invalidChat }
            let replies = try await store.replyDetails(conversationID: id)
            if !Task.isCancelled, chatRead == read { transcript = Transcript(thread: thread, replies: replies) }
        } catch {
            if !Task.isCancelled, chatRead == read { notice = "Ask can’t open your library right now." }
        }
    }

    /// Only the first, search-only send is wired. Publish the saved question before waiting for local evidence.
    func sendFirst(open: (String) -> Void) async {
        guard canSend else { return }
        let text = draft
        let now = Date.now
        let thread = AskThread.start(text: text, lookIn: scope, at: now)
        guard let version = thread.selectedPath().first else { return }
        notice = nil
        isSending = true
        defer { isSending = false }
        do {
            let id = try await store.createConversation(id: thread.id, firstVersion: version, attachments: [], at: now)
            if draft == text { draft = "" }
            chatRead = UUID()
            transcript = Transcript(thread: thread, replies: [:])
            open(id)
            try await runner.enqueue(chatID: id, versionID: version.id, model: nil)
            await runner.waitForReply(in: id)
            if transcript?.thread.id == id { await showChat(id) }
            await refreshRecent()
        } catch {
            notice = "Ask can’t open your library right now."
        }
    }
}
