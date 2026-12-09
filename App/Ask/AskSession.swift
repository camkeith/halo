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

    func stopReply(in chatID: String) async {
        await runner.stop(chatID: chatID)
    }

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
        defer {
            if chatRead == read {
                transcript = nil
                preview = nil
            }
        }
        async let saved: Void = watchSavedConversation(id, read: read)
        let updates = await runner.previews(in: id)
        for await update in updates {
            guard !Task.isCancelled, chatRead == read else { return }
            // Retain the last preview until the atomic terminal snapshot replaces it in the view.
            if let update,
                transcript?.thread.selectedPath().contains(where: {
                    $0.id == update.versionID && $0.reply?.state.isFinal == true
                }) != true
            {
                preview = update
            }
        }
        _ = await saved
    }

    private func watchSavedConversation(_ id: String, read: UUID) async {
        do {
            let snapshots = try await store.observeAskConversation(id: id)
            for try await snapshot in snapshots {
                guard !Task.isCancelled, chatRead == read else { return }
                guard let snapshot else { throw StoreError.invalidChat }
                transcript = Transcript(thread: snapshot.thread, replies: snapshot.replies)
                if snapshot.thread.selectedPath().contains(where: {
                    $0.id == preview?.versionID && $0.reply?.state.isFinal == true
                }) {
                    preview = nil
                }
            }
        } catch {
            if !Task.isCancelled, chatRead == read {
                transcript = nil
                preview = nil
                notice = "Ask can’t open your library right now."
            }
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
