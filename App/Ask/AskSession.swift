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

    func watchChat(_ id: String, revealing versionID: String? = nil) async {
        let read = UUID()
        chatRead = read
        if transcript?.thread.id != id || versionID != nil { transcript = nil }
        preview = nil
        defer {
            if chatRead == read {
                transcript = nil
                preview = nil
            }
        }
        async let saved: Void = watchSavedConversation(id, revealing: versionID, read: read)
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

    private func watchSavedConversation(_ id: String, revealing versionID: String?, read: UUID) async {
        do {
            let snapshots = try await store.observeAskConversation(id: id)
            for try await snapshot in snapshots {
                guard !Task.isCancelled, chatRead == read else { return }
                guard let snapshot else { throw StoreError.invalidChat }
                var thread = snapshot.thread
                if let versionID { reveal(versionID, in: &thread) }
                transcript = Transcript(thread: thread, replies: snapshot.replies)
                if thread.selectedPath().contains(where: {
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

    /// A search result can be on a hidden fork. Select its ancestors only in the displayed snapshot.
    private func reveal(_ versionID: String, in thread: inout AskThread) {
        var next: String? = versionID
        var visited = Set<String>()
        while let id = next, visited.insert(id).inserted,
            let turn = thread.turns.first(where: { $0.versions.contains { $0.id == id } })
        {
            thread.select(versionID: id)
            next = turn.parentVersionID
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
