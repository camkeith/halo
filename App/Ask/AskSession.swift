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
    @ObservationIgnored private let resolveModel: () -> AskRunner.Model?
    @ObservationIgnored private var chatRead = UUID()
    var draft = ""
    private(set) var isSending = false
    private(set) var notice: String?
    private(set) var recent: [AskConversationRow] = []
    private(set) var transcript: Transcript?
    private(set) var preview: AskRunner.Preview?
    private(set) var scope = AskScope(shipped: [.dictations, .chats])

    init(store: LocalStore, runner: AskRunner, resolveModel: @escaping () -> AskRunner.Model? = { nil }) {
        self.store = store
        self.runner = runner
        self.resolveModel = resolveModel
    }

    var modelID: String? { resolveModel()?.id }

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

    func watchChat(_ id: String) async {
        let read = UUID()
        chatRead = read
        preview = nil
        let updates = await runner.previews(in: id)
        await readChat(id, read: read)
        for await update in updates {
            guard !Task.isCancelled, chatRead == read else { return }
            if let update {
                preview = update
            } else {
                await readChat(id, read: read)
                if !Task.isCancelled, chatRead == read { preview = nil }
            }
        }
    }

    private func readChat(_ id: String, read: UUID) async {
        do {
            guard let thread = try await store.conversation(id: id) else { throw StoreError.invalidChat }
            let replies = try await store.replyDetails(conversationID: id)
            if !Task.isCancelled, chatRead == read { transcript = Transcript(thread: thread, replies: replies) }
        } catch {
            if !Task.isCancelled, chatRead == read { notice = "Ask can’t open your library right now." }
        }
    }

    /// Publish the saved first question before waiting for local evidence or a model reply.
    func sendFirst(open: (String) -> Void) async {
        guard canSend else { return }
        let text = draft
        let model = resolveModel()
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
            preview = nil
            open(id)
            try await runner.enqueue(chatID: id, versionID: version.id, model: model)
            await refreshRecent()
        } catch {
            notice = "Ask can’t open your library right now."
        }
    }
}
