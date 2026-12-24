import Foundation
import HaloCore
import HaloData
import Synchronization
import os

nonisolated protocol AskStreamingService: Sendable {
    func streamAsk(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult
    func cancel(requestID: UUID) async
    /// Text Ask may have read was removed, for the `count`th time: what is kept of earlier prompts goes at once.
    func textRemoved(count: Int) async
}

extension LLMServiceClient: AskStreamingService {
    func streamAsk(
        _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
    ) async throws -> LLMResult {
        // Check on the client actor, before the request goes out. A Stop racing dispatch can then either
        // prevent the send or cancel a request that has already gone out on the same connection.
        try Task.checkCancellation()
        return try await generateStreaming(generation, onEvent: onEvent)
    }
}

/// The app owns the runs; opening or closing a view does not own or cancel their tasks.
actor AskRunner: AskQuitWork {
    typealias AppendTurn = @Sendable (String, String, AskVersion, [AskDraftAttachment]) async throws -> Void
    enum ReplyWrite: Sendable {
        case flush, finish
    }

    struct Model: Sendable {
        let id: ModelSpec.ID
        let contextTokens: Int
        let waitUntilReady: (@Sendable () async throws -> Bool)?

        /// The model's check took longer than a question waits, for no known lack of memory.
        struct StillChecking: Error, Equatable {}

        init(id: ModelSpec.ID, contextTokens: Int, waitUntilReady: (@Sendable () async throws -> Bool)? = nil) {
            self.id = id
            self.contextTokens = contextTokens
            self.waitUntilReady = waitUntilReady
        }
    }

    struct LiveWebSource: Sendable {
        let citation: AskWebSearch.Citation
        let excerpt: String?
    }

    /// The host binds all three operations to one explicitly approved provider request.
    struct LiveWeb: Sendable {
        let fetch: @Sendable () async throws -> [LiveWebSource]
        let commit: @Sendable (_ publish: () throws -> Void) throws -> Bool
        let cancel: @Sendable () -> Void

        var isCurrent: Bool { (try? commit({})) == true }
    }

    struct SessionWebReply: Sendable {
        let replyID: String
        let answer: String?
        let modelID: String?
        let localSourceNumbers: Set<Int>
        let citations: [AskWebSearch.Citation]
    }

    struct Preview: Sendable {
        let versionID: String
        var text = ""
        var phase: LLMPhase?
        var evidenceLine: String?
        var sources: [AskSourceRecord] = []
        var webSources: [AskWebSearch.Citation] = []
        var waitingForModelID: ModelSpec.ID?
        var saveFailed = false
    }

    enum Activity: Equatable, Sendable {
        case waitingForModel
        case queued(position: Int, predecessor: String?)
        case writing(since: Date)
    }

    struct QueuedMessage: Sendable {
        fileprivate let parentRequestID: UUID
        fileprivate(set) var version: AskVersion
        fileprivate(set) var attachments: [AskDraftAttachment]
        let model: Model?
    }

    struct RefusedFollowUp: Sendable {
        enum Reason: Sendable {
            case invalidAttachment, libraryUnavailable, versionChanged, replyCancelled, stoppedAll
        }

        let message: QueuedMessage
        let parentVersionID: String
        let reason: Reason

        func canRetry(after versionID: String?) -> Bool {
            switch reason {
            case .invalidAttachment, .libraryUnavailable: parentVersionID == versionID
            case .versionChanged, .replyCancelled, .stoppedAll: false
            }
        }
    }

    struct Update: Sendable {
        let preview: Preview?
        let sessionWebReplies: [String: SessionWebReply]
        let queued: QueuedMessage?
        let refused: RefusedFollowUp?
    }

    struct WebWork {
        let producer: Task<Void, Never>
        let finish: @Sendable () -> Void

        func cancel() {
            finish()
            producer.cancel()
        }
    }

    struct Run {
        let versionID: String
        let requestID = UUID()
        let model: Model?
        var preview: Preview
        var webApproval: AskWebSearch.Approval?
        var webWork: WebWork?
        var liveWeb: LiveWeb?
        let excerpts: [Int: String]
        /// How often text had been removed before anything was read for this reply (speed-up-answers D6). Its requests
        /// carry it, so one that is out of date uses no kept prompt and leaves none.
        let removedTexts: Int
        var cancelGroundedStream: (@Sendable () -> Void)?
        var guardedWebFinish = false
        var title: String?
        var replyID: String?
        var admittedAt: Date?
        var task: Task<Void, Never>?
        var producer: Task<Void, Never>?
        var producerRequestID: UUID?
        var followUpSave: Task<Void, Error>?
        var stopping = false
        var finalizing = false
        var suppressFollowUp = false
        var stoppedAll = false
    }

    private struct UnwrittenReply {
        let replyID: String
        let preview: Preview
        let save: @Sendable () async throws -> Void
        let completedTitle: String?
        var retry: Task<Bool, Never>?
    }

    let store: LocalStore
    private let service: any AskStreamingService
    let retriever: AskRetriever
    /// The tools' side of the app (add-agent-tools D3); nil gives no tools.
    let agent: Agent?
    nonisolated let webSearch: AskWebSearch?
    private let appendTurn: AppendTurn
    private let beforeSavingReply: @Sendable (ReplyWrite) async throws -> Void
    let memory: MemorySwitch
    /// The count of removed text for the early prompt (`loadEarly`), as every question carries it (speed-up-answers
    /// D6). Nil, as in this build, reads no prompt early: a draft would hold what earlier questions left for longer than
    /// the Privacy Policy says, and drop the state that the next question of a chat starts from (add-agent-tools 2.0).
    private let promptRemovals: @Sendable () async -> Int?
    private let now: @Sendable () -> Date
    private let replyCompleted: @MainActor @Sendable (String, String) -> Void
    /// A reply ended with a saved failure (not a Stop); its chat id only (add-ask D25).
    private let replyFailed: @MainActor @Sendable (String) -> Void
    private var admission: AskAdmission<String>
    private var streamWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var modelWaiters: [UUID: CheckedContinuation<Bool, Error>] = [:]
    var runs: [String: Run] = [:] {
        didSet { updateWorkBeforeQuit() }
    }
    private var unwrittenReplies: [String: UnwrittenReply] = [:] {
        didSet { updateWorkBeforeQuit() }
    }
    private var sessionWebReplies: [String: [String: SessionWebReply]] = [:]
    private var observers: [String: [UUID: AsyncStream<Update>.Continuation]] = [:]
    private var activityObservers: [UUID: AsyncStream<[String: Activity]>.Continuation] = [:]
    private var queuedMessages: [String: QueuedMessage] = [:]
    private var refusedFollowUps: [String: RefusedFollowUp] = [:]
    private var followUpRetries: [String: Task<Void, Never>] = [:] {
        didSet { updateWorkBeforeQuit() }
    }
    /// Whether Quit has anything to stop or save, kept in step with the state above so `applicationShouldTerminate`
    /// can answer without awaiting the actor.
    private nonisolated let workBeforeQuit = Mutex(false)
    private enum RemovalPhase { case checkingTrash, stoppingWork }
    private var removals: [String: RemovalPhase] = [:]
    private var recovery: Task<Int, Error>?
    private var meetingErasureWatch: Task<Void, Never>?
    private var meetingErasureWatchID: UUID?
    private let removedTextWatch: Task<Void, Never>
    private var erasedMeetingReplies: Set<String> = []
    /// The request of `loadEarly` that reads the shared start of the next question, and how many questions were sent.
    private var earlyRequestID: UUID?
    private var questionsSent = 0
    private var stoppingAll = 0
    private var admissionEpoch = UUID()

    init(
        store: LocalStore, service: any AskStreamingService, tier: HardwareTier,
        embedder: (any PassageEmbedder)? = nil, webSearch: AskWebSearch? = nil,
        appendTurn: AppendTurn? = nil, now: @escaping @Sendable () -> Date = { .now },
        beforeSavingReply: @escaping @Sendable (ReplyWrite) async throws -> Void = { _ in },
        memory: MemorySwitch = MemorySwitch(),
        promptRemovals: @escaping @Sendable () async -> Int? = { nil },
        replyCompleted: @escaping @MainActor @Sendable (String, String) -> Void = { _, _ in },
        replyFailed: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        agent: Agent? = nil
    ) {
        self.agent = agent
        self.store = store
        self.service = service
        self.webSearch = webSearch
        retriever = AskRetriever(store: store, tier: tier, embedder: embedder)
        admission = AskAdmission(tier: tier)
        self.now = now
        self.beforeSavingReply = beforeSavingReply
        self.memory = memory
        self.promptRemovals = promptRemovals
        self.replyCompleted = replyCompleted
        self.replyFailed = replyFailed
        self.appendTurn =
            appendTurn ?? { chat, parent, version, attachments in
                try await store.appendTurn(
                    conversationID: chat, parentVersionID: parent, version: version, attachments: attachments,
                    startsReply: true)
            }
        // Only this actor's requests leave a prompt in the service, so it also says when one has to go.
        removedTextWatch = Task { [counts = store.removedText.counts] in
            for await count in counts { await service.textRemoved(count: count) }
        }
    }

    deinit {
        meetingErasureWatch?.cancel()
        removedTextWatch.cancel()
    }

    /// Recover old partial replies once, before accepting any new live work.
    @discardableResult
    func start() async throws -> Int {
        if let recovery { return try await recovery.value }
        let store = self.store
        let task = Task {
            let count = try await store.markInterruptedReplies(at: .now)
            let changes = try await store.observeErasedAskMeetingReplies()
            let watchID = UUID()
            meetingErasureWatchID = watchID
            meetingErasureWatch = Task.detached { [weak self = self] in
                do {
                    for try await erased in changes { await self?.retireMeetingReplies(erased) }
                } catch {
                    // Store close also finishes its observations.
                }
                await self?.meetingErasureObservationEnded(watchID)
            }
            return count
        }
        recovery = task
        do {
            return try await task.value
        } catch {
            recovery = nil
            throw error
        }
    }

    /// Capture the Stop All boundary before saving. Recovery must finish before the new waiting row is written.
    func prepareAdmission() async throws -> UUID {
        let epoch = stoppingAll == 0 ? admissionEpoch : UUID()
        try await start()
        return epoch
    }

    /// Each card's own text, by its place in the message; empty for one Halo can't read. Content is stored once per
    /// hash, so the stored text can come from another card with the same bytes. A place without an entry (a kept or
    /// retried attachment) reads the stored text.
    nonisolated static func excerpts(_ drafts: [AskDraftAttachment], from first: Int = 0) -> [Int: String] {
        Dictionary(
            uniqueKeysWithValues: drafts.enumerated().map { (first + $0.offset, $0.element.extractedText ?? "") })
    }

    /// Loads the model of the next reply while the owner types (speed-up-answers D2). The question that follows reports
    /// its own errors, so any error here is dropped.
    ///
    /// With tools and `promptRemovals`, which this build does not give, the model then reads the start that every question of this chat's model shares:
    /// the real system text and the tool list (add-agent-tools 2.0). It writes one token that nobody sees, and the
    /// question goes on from there. Sending a question cancels it, so the question waits for one step at most.
    func loadEarly(_ model: Model) async {
        guard model.waitUntilReady == nil else { return }
        var request = LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "Hello")], maxTokens: 0)
        request.expectedModelID = model.id
        let sent = questionsSent
        _ = try? await service.streamAsk(request) { _ in }
        guard let removals = await promptRemovals(), let early = await earlyPrompt(model, removals: removals),
            questionsSent == sent, runs.isEmpty, earlyRequestID == nil
        else { return }
        earlyRequestID = early.id
        defer { if earlyRequestID == early.id { earlyRequestID = nil } }
        _ = try? await service.streamAsk(early) { _ in }
    }

    /// The same system message and tools as a question's that has no date and follows no change, with a short message.
    /// Nil without tools.
    private func earlyPrompt(_ model: Model, removals: Int) async -> LLMRequest? {
        guard let tools = agentTools(for: model.id) else { return nil }
        let calendar = Calendar.current
        let sentAt = now()
        var recalled: AskPrompt.Memory?
        if memory.isRead(by: model.id) {
            recalled = try? await AskMemory.recall(
                for: "", asked: sentAt, store: store, tier: retriever.tier, calendar: calendar
            ).memory
            recalled?.facts = []
            recalled?.offersCard = Self.offersCard(tools)
        }
        let system = AskPrompt.systemText(now: sentAt, locale: .current, timeZone: calendar.timeZone)
        let promptTools = Self.promptTools(tools, changed: [])
        let built =
            if let recalled {
                AskPrompt.build(
                    system: system, turns: [], message: "Hello", attachments: [], passages: [], memory: recalled,
                    tools: promptTools, contextTokens: model.contextTokens
                ).result
            } else {
                AskPrompt.build(
                    system: system, turns: [], message: "Hello", attachments: [], passages: [], tools: promptTools,
                    contextTokens: model.contextTokens)
            }
        guard case .ready(let messages, _, _) = built else { return nil }
        var request = LLMRequest(role: .agent, messages: messages, maxTokens: 1)
        request.expectedModelID = model.id
        request.tools = tools
        request.removals = removals
        return request
    }

    static func promptTools(_ tools: [LLMTool], changed: [AskPrompt.Tools.ChangedItem]) -> AskPrompt.Tools {
        AskPrompt.Tools(
            rules: AgentRules.text(changes: tools.contains { AgentToolName(rawValue: $0.name)?.changes == true }),
            listTokens: AgentTools.promptTokens(tools), changed: changed)
    }

    static func offersCard(_ tools: [LLMTool]?) -> Bool {
        tools?.contains { $0.name == AgentToolName.offerToRemember.rawValue } == true
    }

    /// A question takes the model from the early prompt.
    private func cancelEarlyPrompt() {
        questionsSent += 1
        guard let id = earlyRequestID else { return }
        earlyRequestID = nil
        Task { [service] in await service.cancel(requestID: id) }
    }

    /// Starts work for a saved version unless Stop All crossed its save. One run per chat.
    func enqueue(
        chatID: String, versionID: String, model: Model?, excerpts: [Int: String] = [:], epoch: UUID? = nil,
        webApproval: AskWebSearch.Approval? = nil, liveWeb: LiveWeb? = nil
    ) async throws {
        cancelEarlyPrompt()
        let ticket: UUID
        if let epoch { ticket = epoch } else { ticket = try await prepareAdmission() }
        if runs[chatID]?.versionID == versionID { return }
        guard stoppingAll == 0, admissionEpoch == ticket, runs[chatID] == nil, unwrittenReplies[chatID] == nil,
            removals[chatID] != .stoppingWork
        else {
            webApproval?.cancel()
            liveWeb?.cancel()
            try await store.stopUnadmittedReply(versionID: versionID, at: .now)
            return
        }
        startRun(
            chatID: chatID, versionID: versionID, model: model, excerpts: excerpts,
            webApproval: liveWeb == nil ? webApproval : nil, liveWeb: liveWeb)
    }

    /// Turning Web off releases a pending search without stopping the local reply.
    func cancelWebSearch(in chatID: String, versionID: String) {
        guard let run = runs[chatID], run.versionID == versionID else { return }
        run.webApproval?.cancel()
        run.liveWeb?.cancel()
        run.webWork?.cancel()
        run.cancelGroundedStream?()
        runs[chatID]?.webApproval = nil
        runs[chatID]?.webWork = nil
        runs[chatID]?.liveWeb = nil
        runs[chatID]?.cancelGroundedStream = nil
        if !run.preview.webSources.isEmpty {
            runs[chatID]?.preview.webSources = []
            publishPreview(in: chatID)
        }
        if run.liveWeb != nil { store.removedText.raise() }
    }

    func retireLiveWebResults() {
        let visibleChats = Array(sessionWebReplies.keys)
        sessionWebReplies.removeAll()
        let liveRuns = runs.compactMap { id, run in run.liveWeb == nil ? nil : (id, run.versionID) }
        for (id, versionID) in liveRuns { cancelWebSearch(in: id, versionID: versionID) }
        for id in visibleChats { publishPreview(in: id) }
        // The prompt of an answer that already ended may hold excerpts too.
        store.removedText.raise()
    }

    func preview(in chatID: String) -> Preview? { unwrittenReplies[chatID]?.preview ?? runs[chatID]?.preview }

    /// Includes retrieval, waiting for a model or slot, and terminal persistence.
    func hasPendingReply(in chatID: String) -> Bool { runs[chatID] != nil || unwrittenReplies[chatID] != nil }

    func isWriting() -> Bool {
        runs.values.contains { ($0.producer != nil || $0.cancelGroundedStream != nil) && !$0.stopping }
    }

    /// The queue and preview reflect the same actor turn. Neither owns a run.
    func updates(in chatID: String) -> AsyncStream<Update> {
        let id = UUID()
        let (stream, sink) = AsyncStream<Update>.makeStream(bufferingPolicy: .bufferingNewest(1))
        sink.onTermination = { [weak self] _ in Task { await self?.removeObserver(id, chatID: chatID) } }
        observers[chatID, default: [:]][id] = sink
        sink.yield(update(in: chatID))
        return stream
    }

    private func removeObserver(_ id: UUID, chatID: String) {
        observers[chatID]?[id] = nil
        if observers[chatID]?.isEmpty == true { observers[chatID] = nil }
    }

    func publishPreview(in chatID: String) {
        guard let sinks = observers[chatID] else { return }
        let state = update(in: chatID)
        for sink in sinks.values { sink.yield(state) }
    }

    private func update(in chatID: String) -> Update {
        let run = runs[chatID]
        let queued = queuedMessages[chatID]
        return Update(
            preview: preview(in: chatID), sessionWebReplies: sessionWebReplies[chatID] ?? [:],
            queued: queued?.parentRequestID == run?.requestID ? queued : nil,
            refused: refusedFollowUps[chatID])
    }

    func queuePosition(in chatID: String) -> Int? { admission.position(of: chatID) }

    func activityUpdates() -> AsyncStream<[String: Activity]> {
        let id = UUID()
        let (stream, sink) = AsyncStream<[String: Activity]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        activityObservers[id] = sink
        sink.onTermination = { [weak self] _ in Task { await self?.removeActivityObserver(id) } }
        sink.yield(activity())
        return stream
    }

    private func removeActivityObserver(_ id: UUID) { activityObservers[id] = nil }

    private func activity() -> [String: Activity] {
        var result: [String: Activity] = [:]
        for (id, run) in runs where !run.stopping {
            if let position = queuePosition(in: id) {
                // A different resident model can make a stream wait even below the cap.
                let predecessor = (admission.startsAfter(of: id) ?? admission.running.first).flatMap { runs[$0]?.title }
                result[id] = .queued(position: position, predecessor: predecessor)
            } else if let date = run.admittedAt {
                result[id] = .writing(since: date)
            } else if run.preview.waitingForModelID != nil {
                result[id] = .waitingForModel
            }
        }
        return result
    }

    private func publishActivity() {
        guard !activityObservers.isEmpty else { return }
        let snapshot = activity()
        for sink in activityObservers.values { sink.yield(snapshot) }
    }

    func queuedMessage(in chatID: String) -> QueuedMessage? { queuedMessages[chatID] }
    func hasRefusedFollowUp(in chatID: String) -> Bool { refusedFollowUps[chatID] != nil }

    /// A follow-up stays in memory until the current reply has been written to the library.
    func queueMessage(
        in chatID: String, version: AskVersion, attachments: [AskDraftAttachment], model: Model?,
        afterVersionID: String? = nil
    ) throws {
        guard refusedFollowUps[chatID] == nil,
            let run = runs[chatID], run.task != nil, !run.stopping, !run.finalizing,
            afterVersionID == nil || run.versionID == afterVersionID
        else {
            throw StoreError.invalidChat
        }
        let first = QueuedMessage(
            parentRequestID: run.requestID, version: version, attachments: attachments, model: model)
        var message = queuedMessages[chatID] ?? first
        guard message.parentRequestID == run.requestID else { throw StoreError.invalidChat }
        if queuedMessages[chatID] != nil {
            let start = message.version.text.isEmpty ? 0 : message.version.text.utf16.count + 2
            message.version.origins += version.origins.shifted(by: start)
            message.version.text = [message.version.text, version.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            message.version.attachments += version.attachments
            message.attachments += attachments
        }
        guard message.version.attachments.count <= AskAttachmentLimits.perMessage else {
            throw StoreError.invalidAttachment
        }
        queuedMessages[chatID] = message
        publishPreview(in: chatID)
    }

    @discardableResult
    func removeQueuedMessage(in chatID: String, versionID: String? = nil) -> QueuedMessage? {
        guard versionID == nil || queuedMessages[chatID]?.version.id == versionID else { return nil }
        let removed = queuedMessages.removeValue(forKey: chatID)
        publishPreview(in: chatID)
        return removed
    }

    func restoreQueuedMessage(_ message: QueuedMessage, in chatID: String) {
        guard let run = runs[chatID], run.requestID == message.parentRequestID,
            !run.stopping, !run.finalizing, queuedMessages[chatID] == nil
        else { return }
        queuedMessages[chatID] = message
        publishPreview(in: chatID)
    }

    @discardableResult
    func takeRefusedFollowUp(in chatID: String, versionID: String) -> RefusedFollowUp? {
        guard followUpRetries[chatID] == nil, let refused = refusedFollowUps[chatID],
            refused.message.version.id == versionID
        else { return nil }
        refusedFollowUps[chatID] = nil
        publishPreview(in: chatID)
        return refused
    }

    func putBackRefusedFollowUp(_ refused: RefusedFollowUp, in chatID: String) {
        guard refusedFollowUps[chatID] == nil else { return }
        refusedFollowUps[chatID] = refused
        publishPreview(in: chatID)
    }

    func retryRefusedFollowUp(in chatID: String, versionID: String) async {
        guard stoppingAll == 0, removals[chatID] != .stoppingWork, runs[chatID] == nil, unwrittenReplies[chatID] == nil,
            followUpRetries[chatID] == nil, let refused = refusedFollowUps[chatID],
            refused.message.version.id == versionID
        else { return }
        let epoch = admissionEpoch
        let retry = Task { await retryFollowUp(refused, in: chatID, epoch: epoch) }
        followUpRetries[chatID] = retry
        await retry.value
    }

    private func retryFollowUp(_ refused: RefusedFollowUp, in chatID: String, epoch: UUID) async {
        defer { followUpRetries[chatID] = nil }
        do {
            guard let thread = try await store.conversation(id: chatID),
                refused.canRetry(after: thread.selectedPath().last?.id)
            else { return }
            try await appendFollowUp(refused.message, in: chatID, parent: refused.parentVersionID)
        } catch is CancellationError {
            return
        } catch {
            retainRefusedFollowUp(refused.message, in: chatID, parent: refused.parentVersionID, error: error)
            publishPreview(in: chatID)
            return
        }
        refusedFollowUps[chatID] = nil
        publishPreview(in: chatID)
        do {
            try await enqueue(
                chatID: chatID, versionID: refused.message.version.id, model: refused.message.model,
                excerpts: Self.excerpts(refused.message.attachments), epoch: epoch)
        } catch {
            log(AskLogLine.failed(.libraryUnavailable))
        }
    }

    func sendNow(in chatID: String, versionID: String? = nil) async {
        guard let message = queuedMessages[chatID], message.parentRequestID == runs[chatID]?.requestID,
            versionID == nil || message.version.id == versionID
        else { return }
        await stop(chatID: chatID)
    }

    func waitForReply(in chatID: String) async {
        await runs[chatID]?.task?.value
    }

    func stop(chatID: String, versionID: String? = nil) async {
        if let versionID, runs[chatID]?.versionID != versionID { return }
        await requestStop(chatID: chatID)?.value
    }

    /// Cancel only if this version is still waiting for a slot when the click reaches the actor.
    func cancelQueuedReply(chatID: String, versionID: String) async {
        guard admission.position(of: chatID) != nil, let run = runs[chatID], run.versionID == versionID else { return }
        await stopKeepingFollowUp(in: chatID, run: run, reason: .replyCancelled)
    }

    /// Changing versions stops the old path without treating it as Send Now.
    func stopForVersionChange(chatID: String) async {
        guard let run = runs[chatID] else { return }
        await stopKeepingFollowUp(in: chatID, run: run, reason: .versionChanged)
    }

    private func stopKeepingFollowUp(in chatID: String, run: Run, reason: RefusedFollowUp.Reason) async {
        suppressFollowUp(in: chatID)
        await requestStop(chatID: chatID)?.value
        // A cancelled append puts the unsent message back here. An append that already committed
        // is settled by execute() and must not be duplicated as a draft.
        guard let message = queuedMessages[chatID], message.parentRequestID == run.requestID else { return }
        queuedMessages[chatID] = nil
        refusedFollowUps[chatID] = RefusedFollowUp(
            message: message, parentVersionID: run.versionID, reason: reason)
        publishPreview(in: chatID)
    }

    /// Stop just this chat and keep its unsent follow-up in memory. Keep admission closed until Trash commits.
    /// `asking` is the chat whose answer does it (add-agent-tools 2.3). An answer waits here for the other chat's work
    /// to stop, so one whose own chat is being removed may not: two that trash each other would wait forever.
    func trashConversation(id: String, askedBy asking: String? = nil, at time: Date) async throws -> String {
        guard removals[id] == nil, asking.map({ $0 != id && removals[$0] == nil }) ?? true else {
            throw StoreError.invalidChat
        }
        removals[id] = .stoppingWork
        defer { removals[id] = nil }
        await stopWorkForRemoval(in: id)
        guard await saveUnwrittenReply(in: id) else { throw StoreError.fileSystem }
        let undo = try await store.trashConversation(id: id, at: time)
        sessionWebReplies[id] = nil
        publishPreview(in: id)
        return undo
    }

    func deleteConversationNow(id: String, requiringTrash: Bool = false) async throws {
        guard removals[id] == nil else { throw StoreError.invalidChat }
        removals[id] = requiringTrash ? .checkingTrash : .stoppingWork
        defer { removals[id] = nil }
        if requiringTrash {
            // A stale Trash row can name a restored chat with new work. Let it run until the store commits.
            try await store.deleteConversationNow(id: id, requiringTrash: true)
            removals[id] = .stoppingWork
            await stopWorkForRemoval(in: id)
        } else {
            await stopWorkForRemoval(in: id)
            try await store.deleteConversationNow(id: id)
        }
        unwrittenReplies[id] = nil
        sessionWebReplies[id] = nil
        queuedMessages[id] = nil
        refusedFollowUps[id] = nil
        publishPreview(in: id)
    }

    /// Settings › Ask › Delete All Chats…, to Trash: stops every reply, keeps its partial text, and admits no new work
    /// until Trash commits. Returns the change sets for one Undo.
    func trashAllConversations(at time: Date) async throws -> [String] {
        stoppingAll += 1
        defer { stoppingAll -= 1 }
        await stopAll()
        for id in unwrittenReplies.keys.sorted() {
            guard await saveUnwrittenReply(in: id) else { throw StoreError.fileSystem }
        }
        let undo = try await store.trashAllConversations(at: time)
        forgetSessionWebReplies()
        return undo
    }

    /// Delete All Chats… with Erase Immediately: the same stop, then every chat and all work held for one is gone.
    func deleteAllConversationsNow() async throws {
        stoppingAll += 1
        defer { stoppingAll -= 1 }
        await stopAll()
        for id in unwrittenReplies.keys { _ = await unwrittenReplies[id]?.retry?.value }
        try await store.deleteAllConversationsNow()
        unwrittenReplies.removeAll()
        queuedMessages.removeAll()
        refusedFollowUps.removeAll()
        forgetSessionWebReplies()
    }

    private func forgetSessionWebReplies() {
        sessionWebReplies.removeAll()
        for id in observers.keys { publishPreview(in: id) }
    }

    private func stopWorkForRemoval(in id: String) async {
        let retry = followUpRetries[id]
        retry?.cancel()
        await retry?.value
        if let run = runs[id] {
            await stopKeepingFollowUp(in: id, run: run, reason: .replyCancelled)
        }
        _ = await unwrittenReplies[id]?.retry?.value
    }

    /// Stop all current work and wait for its terminal writes. Do not admit a queued reply as a slot frees.
    func stopAll() async {
        stoppingAll += 1
        admissionEpoch = UUID()
        defer { stoppingAll -= 1 }
        let retries = Array(followUpRetries.values)
        for retry in retries { retry.cancel() }
        for id in runs.keys {
            runs[id]?.stoppedAll = true
            suppressFollowUp(in: id)
        }
        let tasks = runs.keys.sorted().compactMap { requestStop(chatID: $0) }
        log(AskLogLine.queue(running: admission.running.count, waiting: admission.queued.count))
        for task in tasks {
            await task.value
        }
        for retry in retries { await retry.value }
    }

    /// A run (writing, queued or waiting for a model), a reply the library has not taken yet, or a follow-up being
    /// saved. Idle, Quit terminates at once.
    nonisolated func hasWorkBeforeQuit() -> Bool { workBeforeQuit.withLock { $0 } }

    private func updateWorkBeforeQuit() {
        let busy = !runs.isEmpty || !unwrittenReplies.isEmpty || !followUpRetries.isEmpty
        workBeforeQuit.withLock { if $0 != busy { $0 = busy } }
    }

    func drainForQuit() async -> Bool {
        stoppingAll += 1
        defer { stoppingAll -= 1 }
        await stopAll()
        for id in unwrittenReplies.keys.sorted() where removals[id] != .stoppingWork {
            _ = await saveUnwrittenReply(in: id)
        }
        return unwrittenReplies.isEmpty
    }

    func retryReplySave(in chatID: String, versionID: String) async {
        guard removals[chatID] != .stoppingWork, unwrittenReplies[chatID]?.preview.versionID == versionID else {
            return
        }
        _ = await saveUnwrittenReply(in: chatID)
    }

    private func saveUnwrittenReply(in chatID: String) async -> Bool {
        guard let reply = unwrittenReplies[chatID] else { return true }
        if let retry = reply.retry { return await retry.value }
        let retry = Task {
            do {
                try await reply.save()
            } catch AskMeetingInputError.erased {
                unwrittenReplies[chatID] = nil
                publishPreview(in: chatID)
                return true
            } catch {
                log(AskLogLine.failed(.libraryUnavailable))
                guard await isErased(chatID) else {
                    unwrittenReplies[chatID]?.retry = nil
                    return false
                }
                unwrittenReplies[chatID] = nil
                publishPreview(in: chatID)
                return true
            }
            unwrittenReplies[chatID] = nil
            publishPreview(in: chatID)
            if let title = reply.completedTitle { await notifyReplyCompleted(chatID: chatID, title: title) }
            return true
        }
        unwrittenReplies[chatID]?.retry = retry
        return await retry.value
    }

    /// The chat's row is gone, so a reply that could not be saved has nowhere to go and must not hold up Quit. A read
    /// that fails is not proof, and a stopped run's cancelled task must not cancel it.
    private func isErased(_ chatID: String) async -> Bool {
        let read = Task { [store] in try await store.conversation(id: chatID) == nil }
        return (try? await read.value) ?? false
    }

    private func notifyReplyCompleted(chatID: String, title: String) async {
        await withCheckedContinuation { continuation in
            // A saved reply can finish during normal use, input tracking, or AppKit's deferred quit.
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { [replyCompleted] in
                MainActor.assumeIsolated { replyCompleted(chatID, title) }
                continuation.resume()
            }
        }
    }

    private func notifyReplyFailed(chatID: String) async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { [replyFailed] in
                MainActor.assumeIsolated { replyFailed(chatID) }
                continuation.resume()
            }
        }
    }

    private func suppressFollowUp(in chatID: String) {
        runs[chatID]?.suppressFollowUp = true
        runs[chatID]?.followUpSave?.cancel()
    }

    private func requestStop(chatID: String) -> Task<Void, Never>? {
        guard let run = runs[chatID] else { return nil }
        guard !run.stopping else { return run.task }
        if run.finalizing && !run.guardedWebFinish {
            if run.liveWeb != nil { cancelWebSearch(in: chatID, versionID: run.versionID) }
            return run.task
        }
        runs[chatID]?.stopping = true
        run.task?.cancel()
        cancelWebSearch(in: chatID, versionID: run.versionID)
        modelWaiters.removeValue(forKey: run.requestID)?.resume(throwing: CancellationError())
        if let waiter = streamWaiters.removeValue(forKey: chatID) {
            admission.cancel(chatID)
            waiter.resume()
        }
        publishActivity()
        if let producer = run.producer, let requestID = run.producerRequestID {
            producer.cancel()
            // Cancellation is one-way on XPC. Never let service liveness gate a local terminal write.
            Task { [service] in await service.cancel(requestID: requestID) }
        }
        return run.task
    }

    private func settleUnadmittedReply(_ versionID: String) async {
        // Stop can cancel a run before it obtains its waiting reply ID.
        let terminal = Task { [store] in try await store.stopUnadmittedReply(versionID: versionID, at: .now) }
        do {
            try await terminal.value
        } catch {
            log(AskLogLine.failed(.libraryUnavailable))
        }
    }

    private func startRun(
        chatID: String, versionID: String, model: Model?, excerpts: [Int: String],
        webApproval: AskWebSearch.Approval? = nil, liveWeb: LiveWeb? = nil
    ) {
        let run = Run(
            versionID: versionID, model: model, preview: Preview(versionID: versionID), webApproval: webApproval,
            liveWeb: liveWeb, excerpts: excerpts, removedTexts: store.removedText.count)
        runs[chatID] = run
        runs[chatID]?.task = Task { await execute(chatID: chatID, run: run) }
    }

    /// Search and model readiness run before joining the FIFO for streams.
    private func awaitStreamSlot(in chatID: String) async throws {
        try Task.checkCancellation()
        guard !admission.running.contains(chatID) else { return }
        await withCheckedContinuation { waiter in
            streamWaiters[chatID] = waiter
            admission.enqueue(chatID)
            startAdmitted()
        }
        try Task.checkCancellation()
    }

    private func awaitModel(_ wait: @Sendable @escaping () async throws -> Bool, requestID: UUID) async throws -> Bool {
        try Task.checkCancellation()
        // AppKit's termination loop cannot resume a cancelled MainActor readiness observer.
        // Stop releases the runner directly, so that observer cannot hold up the terminal write.
        var observer: Task<Void, Never>?
        defer { observer?.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            modelWaiters[requestID] = continuation
            observer = Task {
                do {
                    let ready = try await wait()
                    modelWaiters.removeValue(forKey: requestID)?.resume(returning: ready)
                } catch {
                    modelWaiters.removeValue(forKey: requestID)?.resume(throwing: error)
                }
            }
        }
    }

    private func startAdmitted() {
        defer { publishActivity() }
        guard stoppingAll == 0 else { return }
        // Changing the service's second slot can evict a resident model. Drain replies using another model first.
        let models = runs.mapValues { $0.model?.id }
        for id in admission.start(while: { next, running in
            guard let requested = models[next] ?? nil else { return true }
            return running.allSatisfy { id in
                guard let active = models[id] ?? nil else { return true }
                return active == requested
            }
        }) {
            runs[id]?.admittedAt = now()
            streamWaiters.removeValue(forKey: id)?.resume()
        }
        log(AskLogLine.queue(running: admission.running.count, waiting: admission.queued.count))
    }

    private func execute(chatID: String, run: Run) async {
        var followUp: QueuedMessage?
        defer {
            let suppressFollowUp = runs[chatID]?.suppressFollowUp == true
            let stoppedAll = runs[chatID]?.stoppedAll == true
            // Only messages that did not commit can still be here when the parent retires.
            if stoppedAll || !suppressFollowUp || unwrittenReplies[chatID] != nil,
                let message = queuedMessages[chatID],
                message.parentRequestID == run.requestID
            {
                queuedMessages[chatID] = nil
                refusedFollowUps[chatID] = RefusedFollowUp(
                    message: message, parentVersionID: run.versionID,
                    reason: stoppedAll ? .stoppedAll : .libraryUnavailable)
            }
            runs[chatID]?.webApproval?.cancel()
            runs[chatID]?.liveWeb?.cancel()
            runs[chatID] = nil
            admission.finish(chatID)
            publishPreview(in: chatID)
            if let followUp, !suppressFollowUp {
                startRun(
                    chatID: chatID, versionID: followUp.version.id, model: followUp.model,
                    excerpts: Self.excerpts(followUp.attachments))
            }
            startAdmitted()
        }
        do {
            try Task.checkCancellation()
            guard let thread = try await store.conversation(id: chatID),
                let version = thread.selectedPath().first(where: { $0.id == run.versionID })
            else { throw StoreError.invalidChat }
            runs[chatID]?.title = thread.title
            let replyID = try await store.beginReply(versionID: run.versionID, at: .now)
            runs[chatID]?.replyID = replyID
            if await answer(chatID: chatID, run: run, thread: thread, version: version, replyID: replyID) {
                followUp = await saveQueuedMessage(in: chatID, after: run)
                if let versionID = followUp?.version.id, runs[chatID]?.suppressFollowUp == true {
                    // The append finished committing before the stop boundary could cancel it.
                    await settleUnadmittedReply(versionID)
                    followUp = nil
                }
            }
        } catch {
            if runs[chatID]?.stopping == true { await settleUnadmittedReply(run.versionID) }
            log(AskLogLine.failed(.libraryUnavailable))
        }
    }

    private func saveQueuedMessage(in chatID: String, after run: Run) async -> QueuedMessage? {
        guard runs[chatID]?.suppressFollowUp == false,
            let message = queuedMessages[chatID], message.parentRequestID == run.requestID
        else { return nil }
        queuedMessages[chatID] = nil
        publishPreview(in: chatID)
        // The stopped producer is cancelled, but a normal Stop still sends its follow-up.
        // Stop All and Trash can cancel this save until the store commits. A committed question is no longer a draft.
        let save = Task { try await appendFollowUp(message, in: chatID, parent: run.versionID) }
        runs[chatID]?.followUpSave = save
        defer { runs[chatID]?.followUpSave = nil }
        do {
            try await save.value
        } catch is CancellationError {
            queuedMessages[chatID] = message
            return nil
        } catch {
            retainRefusedFollowUp(message, in: chatID, parent: run.versionID, error: error)
            return nil
        }
        return message
    }

    private func appendFollowUp(_ message: QueuedMessage, in chatID: String, parent: String) async throws {
        try Task.checkCancellation()
        var version = message.version
        version.sentAt = .now
        try await appendTurn(chatID, parent, version, message.attachments)
    }

    private func retainRefusedFollowUp(_ message: QueuedMessage, in chatID: String, parent: String, error: Error) {
        refusedFollowUps[chatID] = RefusedFollowUp(
            message: message, parentVersionID: parent,
            reason: (error as? StoreError) == .invalidAttachment ? .invalidAttachment : .libraryUnavailable)
        log(AskLogLine.failed(.libraryUnavailable))
    }

    private func answer(
        chatID: String, run: Run, thread: AskThread, version: AskVersion, replyID: String, requestID: UUID? = nil
    ) async -> Bool {
        let clock = ContinuousClock()
        let started = clock.now
        var evidence = AskEvidenceRecord(kinds: [], passages: 0, items: 0)
        var refreshedEvidence: AskEvidenceRecord?
        var allowedSources: [AskSourceRecord] = []
        var state: AskReplyState = .failed
        var failure: AskLogLine.FailureReason?
        var memoryRefusal: AskMemoryRefusal?
        var modelID: String?
        var firstToken: Int?
        var finalText: String?
        var groundedReply: SessionWebReply?
        /// Set when tools were offered: the highest label of what the answer read (add-agent-tools D6).
        var replyTaint: TaintLabel?
        let noSnapshotPassages = "I couldn’t find indexed passages for that time in the selected notes and meetings."
        let liveWeb = runs[chatID]?.liveWeb
        var liveSources: [LiveWebSource] = []
        var sourceWatch: Task<Void, Never>?
        defer { sourceWatch?.cancel() }

        func finishLocallyAfterRevocation() async -> Bool {
            sourceWatch?.cancel()
            cancelWebSearch(in: chatID, versionID: version.id)
            runs[chatID]?.finalizing = false
            runs[chatID]?.guardedWebFinish = false
            do {
                // Stop cancels this run while its guarded web save is in flight. Cleanup must still commit.
                try await Task { [store = self.store] in try await store.resetAskIndexedQuotes(replyID: replyID) }.value
            } catch {
                return false
            }
            return await answer(
                chatID: chatID, run: run, thread: thread, version: version, replyID: replyID, requestID: UUID())
        }

        answering: do {
            try Task.checkCancellation()
            if memory.isOffered, let plan = AskMemory.wholeRequest(version) {
                cancelWebSearch(in: chatID, versionID: version.id)
                finalText = try await AskMemory.reply(to: plan, version: version, isOn: memory.isOn, store: store)
                state = .done
                // Halo's own fixed sentence: it marks no later message as having read outside text.
                if agent != nil { replyTaint = .firstParty }
                break answering
            }
            let attachments = try await chunks(for: version, excerpts: run.excerpts)
            let budget = max(0, (run.model?.contextTokens ?? 0) - AskPrompt.replyTokens)
            let calendar = Calendar.current
            var retriever = retriever
            retriever.remembers = memory.isRead(by: run.model?.id)
            let result = try await retriever.retrieve(
                version.text, scope: version.lookIn, excluding: chatID,
                attachments: attachments, attachmentBudget: Int(Double(budget) * AskPrompt.charactersPerToken * 0.4),
                now: version.sentAt, calendar: calendar)
            evidence = result.evidence
            runs[chatID]?.preview.evidenceLine = result.evidenceLine
            try await store.setReplyEvidence(id: replyID, evidence: evidence)
            publishPreview(in: chatID)
            if result.snapshot == nil {
                await collectWebSources(in: chatID)
                if let liveWeb { liveSources = await collectLiveWebSources(liveWeb, in: chatID) }
            } else {
                cancelWebSearch(in: chatID, versionID: version.id)
            }
            try Task.checkCancellation()
            if result.snapshot == .needsDate {
                state = .searchOnly
                finalText = "What date or time should I use? Try “as of December 7 at 3:07 PM.”"
            } else if result.snapshot != nil && result.passages.isEmpty {
                state = .searchOnly
                finalText = noSnapshotPassages
            } else if let model = run.model {
                var system = AskPrompt.systemText(
                    now: version.sentAt, locale: .current, timeZone: calendar.timeZone)
                if result.snapshot != nil {
                    system += "\nThe passages are from the requested instant. Use only those passages as evidence."
                }
                system += result.datesNote
                let earlier =
                    result.snapshot == nil
                    ? Array(thread.selectedPath().prefix { $0.id != version.id }) : []
                let turns = Self.earlierTurns(earlier)
                // No tools beside a live web search or for an "as of" question (add-agent-tools D3).
                let tools = liveWeb == nil && result.snapshot == nil ? agentTools(for: model.id) : nil
                let changed = tools == nil ? [] : try await changedItems(in: earlier)
                let named =
                    tools == nil
                    ? []
                    : try await namedByEarlierChanges(
                        in: earlier, labels: store.replyDetails(conversationID: chatID).mapValues(\.taint))
                let promptTools = tools.map { Self.promptTools($0, changed: changed.map(\.item)) }
                func prompt(_ passages: [AskPrompt.Passage], withTools: Bool = true) -> AskPrompt.Result {
                    AskPrompt.build(
                        system: system, turns: turns, message: version.text, attachments: result.attachments,
                        passages: passages, tools: withTools ? promptTools : nil, contextTokens: model.contextTokens)
                }
                func remembering(
                    _ passages: [AskPrompt.Passage], _ facts: [AskPrompt.Passage], _ memory: AskPrompt.Memory?,
                    withTools: Bool = true
                ) -> AskPrompt.Remembering {
                    guard var memory else { return .init(result: prompt(passages, withTools: withTools)) }
                    memory.facts = facts
                    memory.offersCard = withTools && Self.offersCard(tools)
                    return AskPrompt.build(
                        system: system, turns: turns, message: version.text, attachments: result.attachments,
                        passages: passages, memory: memory, tools: withTools ? promptTools : nil,
                        contextTokens: model.contextTokens)
                }
                if model.waitUntilReady != nil, case .tooLong = prompt(result.passages) {
                    failure = .tooLong
                    modelID = model.id
                } else {
                    do {
                        let observation = try await store.observeAskSources(result.sources)
                        var updates = observation.makeAsyncIterator()
                        guard let sources = try await updates.next() else { throw CancellationError() }
                        runs[chatID]?.preview.sources = sources
                        runs[chatID]?.preview.waitingForModelID = model.waitUntilReady == nil ? nil : model.id
                        publishPreview(in: chatID)
                        if model.waitUntilReady != nil { publishActivity() }
                        sourceWatch = watchSources(updates, in: chatID)
                    }
                    let ready: Bool
                    if let wait = model.waitUntilReady {
                        ready = try await awaitModel(wait, requestID: run.requestID)
                    } else {
                        ready = true
                    }
                    try Task.checkCancellation()
                    runs[chatID]?.preview.waitingForModelID = nil
                    publishPreview(in: chatID)
                    if ready {
                        try await awaitStreamSlot(in: chatID)
                        sourceWatch?.cancel()
                        try await store.updateReplyText(id: replyID, text: "")
                        // Take a new store snapshot, not the potentially lagging preview from before readiness.
                        // Memory is read here, so the prompt holds what it holds now and not what it held before the wait.
                        let recalled =
                            memory.isRead(by: model.id)
                            ? try await AskMemory.recall(
                                for: version.text, asked: version.sentAt, store: store, tier: retriever.tier,
                                calendar: calendar) : nil
                        let recalledSources = (recalled?.sources ?? []).map { source in
                            var source = source
                            source.number += result.sources.count
                            return source
                        }
                        let observation = try await store.observeAskSources(result.sources + recalledSources)
                        var updates = observation.makeAsyncIterator()
                        guard let found = try await updates.next() else { throw CancellationError() }
                        try Task.checkCancellation()
                        let sources = Array(found.prefix(result.sources.count))
                        let facts = zip(found.dropFirst(result.sources.count), recalled?.memory.facts ?? [])
                            .filter { !$0.0.excerptRemoved }
                        let surviving = sources.filter { !$0.excerptRemoved }
                        let passages = zip(sources, result.passages).compactMap { source, passage in
                            source.excerptRemoved ? nil : passage
                        }
                        if surviving.count != sources.count {
                            evidence.passages = surviving.count
                            evidence.items = Dictionary(grouping: surviving, by: \.kind).values.reduce(0) {
                                $0 + Set($1.map(\.itemID)).count
                            }
                            refreshedEvidence = evidence
                            runs[chatID]?.preview.evidenceLine = AskPassages.evidenceLine(
                                kinds: evidence.kinds.compactMap(AskScope.Kind.init(rawValue:)),
                                passages: evidence.passages, items: evidence.items, dates: evidence.dates)
                        }
                        if result.snapshot != nil && passages.isEmpty {
                            state = .searchOnly
                            finalText = noSnapshotPassages
                        } else if case let built = remembering(passages, facts.map(\.1), recalled?.memory),
                            case .ready(let messages, let passageNumbers, let droppedTurns) = built.result
                        {
                            guard result.snapshot == nil || !passageNumbers.isEmpty else {
                                state = .searchOnly
                                finalText = noSnapshotPassages
                                break answering
                            }
                            if !built.hasPreferences, recalled?.preferences.isEmpty == false {
                                evidence.kinds.append(AskEvidenceRecord.preferencesLeftOut)
                                refreshedEvidence = evidence
                            }
                            let usedFacts = facts.prefix(built.facts).map(\.0)
                            let numbers = Dictionary(
                                uniqueKeysWithValues: zip(
                                    surviving.map(\.number).prefix(passageNumbers.count) + usedFacts.map(\.number),
                                    1...))
                            allowedSources = Self.renumberedSources(found, using: numbers)
                            let previousReplies = earlier.dropFirst(droppedTurns).compactMap { prior -> AskReply? in
                                guard let reply = prior.reply, reply.state.isFinal, !reply.text.isEmpty else {
                                    return nil
                                }
                                return reply
                            }
                            try await store.registerAskMeetingInputs(
                                replyID: replyID, sources: allowedSources, previousReplies: previousReplies,
                                memories: (built.hasPreferences ? recalled?.preferences ?? [] : [])
                                    + usedFacts.map(\.itemID))
                            runs[chatID]?.preview.sources = allowedSources
                            publishPreview(in: chatID)
                            sourceWatch = watchSources(updates, in: chatID, numbers: numbers)
                            let webEvidence = AskPrompt.addingWebEvidence(
                                liveSources.map { .init(title: $0.citation.title, text: $0.excerpt ?? "") },
                                to: messages, contextTokens: model.contextTokens)
                            var request = LLMRequest(
                                id: requestID ?? run.requestID, role: .agent, messages: webEvidence.messages,
                                maxTokens: AskPrompt.replyTokens)
                            request.removals = run.removedTexts
                            request.expectedModelID = model.id
                            // The same prompt without tools, for a model whose template has no tool dialect. It holds
                            // the passages and facts of the prompt with tools, so their numbers stay the same.
                            var plain = request
                            if tools != nil,
                                case .ready(let messages, _, _) = remembering(
                                    Array(passages.prefix(passageNumbers.count)),
                                    Array(facts.prefix(built.facts).map(\.1)),
                                    recalled?.memory, withTools: false
                                ).result
                            {
                                plain.messages = messages
                            }
                            if let liveWeb, !webEvidence.admittedIndices.isEmpty {
                                let output = try await groundedResult(request, liveWeb: liveWeb, in: chatID)
                                guard output.finish != .cancelled, output.stats.modelID == model.id else {
                                    throw LLMServiceError.cancelled
                                }
                                let cited = Self.citedSources(in: output.text, from: allowedSources)
                                groundedReply = SessionWebReply(
                                    replyID: replyID, answer: output.text, modelID: output.stats.modelID,
                                    localSourceNumbers: Set(cited.map(\.number)),
                                    citations: webEvidence.admittedIndices.map { liveSources[$0].citation })
                                state = .searchOnly
                            } else {
                                let output: LLMResult
                                if let tools {
                                    let reader = AgentReader(
                                        store: store, retriever: retriever, scope: version.lookIn, replyID: replyID,
                                        chatID: chatID, now: version.sentAt, calendar: calendar,
                                        readsMemory: { [memory] in memory.isRead(by: model.id) })
                                    let details = try await store.replyDetails(conversationID: chatID)
                                    let asked = Self.hasOutsideText(
                                        version, earlier: Array(earlier.dropFirst(droppedTurns)),
                                        labels: details.mapValues(\.taint))
                                    let opened = TaintLabel.highest(
                                        [
                                            result.taint, recalled?.taint ?? .firstParty,
                                            asked || !result.attachments.isEmpty ? .thirdParty : .firstParty,
                                        ])
                                    let agentRun = AgentRun(
                                        passages: allowedSources.sorted { $0.number < $1.number }.map(Self.agentSource),
                                        changed: changed.map(\.source), outside: opened != .firstParty)
                                    let turn = AgentTurn(
                                        replyID: replyID, chatID: chatID,
                                        message: AskInput(version.text, origins: version.origins),
                                        ownWords: AgentOwnWords(path: earlier + [version]), changedEarlier: named,
                                        scope: version.lookIn)
                                    let ran = try await streamWithTools(
                                        request, plain: plain, tools: tools, run: agentRun, reader: reader,
                                        turn: turn, chatID: chatID, replyID: replyID)
                                    output = ran.output
                                    allowedSources += ran.sources
                                    if ran.changedLibrary {
                                        // A step may have moved a source to Trash or out of Look In. Its number stays
                                        // as plain text (add-agent-tools D8).
                                        allowedSources = try await store.askSourcesStillFound(
                                            replyID: replyID, sources: allowedSources)
                                    }
                                    replyTaint = .highest([opened, ran.label])
                                } else {
                                    output = try await stream(request, chatID: chatID, replyID: replyID)
                                }
                                if output.finish == .cancelled {
                                    failure = .serviceQuit
                                } else {
                                    state = .done
                                    finalText = output.text
                                    modelID = output.stats.modelID
                                    firstToken = output.stats.timeToFirstTokenMilliseconds
                                }
                            }
                        } else {
                            failure = .tooLong
                            modelID = model.id
                        }
                    } else {
                        state = .searchOnly
                        allowedSources = result.sources
                    }
                }
            } else {
                state = .searchOnly
                allowedSources = result.sources
            }
        } catch AskSearchOnlyCommitError.approvalRevoked {
            return await finishLocallyAfterRevocation()
        } catch AskMeetingInputError.erased {
            return false
        } catch StoreError.conflict {
            runs[chatID]?.preview = Preview(versionID: version.id)
            failure = .libraryUnavailable
        } catch let error as LLMServiceError {
            switch error {
            case .integrity, .quickCheckFailed:
                failure = .modelCheckFailed
                modelID = run.model?.id
            case .notEnoughMemory(let neededBytes, let freeBytes):
                failure = .notEnoughMemory
                modelID = run.model?.id
                // Numbers only when they explain the refusal; a wait under memory pressure ends without any.
                if neededBytes > freeBytes {
                    memoryRefusal = AskMemoryRefusal(neededBytes: neededBytes, freeBytes: freeBytes)
                }
            case .cancelled: failure = .serviceQuit
            default: failure = .other
            }
        } catch is Model.StillChecking {
            failure = .modelCheckRunning
            modelID = run.model?.id
        } catch is ServiceClientError {
            // Peer signing refused the connection, or the reply could not be read: the model service, not the library.
            failure = .serviceQuit
        } catch {
            failure = .libraryUnavailable
        }
        let preview = runs[chatID]?.preview.text ?? ""
        if runs[chatID]?.stopping == true {
            state = .stopped
            failure = nil
            memoryRefusal = nil
            finalText = nil
            modelID = nil
            firstToken = nil
            groundedReply = nil
        }
        let guardedWebFinish = state == .searchOnly && !liveSources.isEmpty && liveWeb != nil
        runs[chatID]?.finalizing = true
        runs[chatID]?.guardedWebFinish = guardedWebFinish
        let text = groundedReply == nil ? (finalText ?? preview) : ""
        let sources = state == .searchOnly ? allowedSources : Self.citedSources(in: text, from: allowedSources)
        let elapsed = Int(started.duration(to: clock.now) / .milliseconds(1))
        let savedDuration = guardedWebFinish ? nil : elapsed
        // Stop cancels the producer task; persist the terminal state in a fresh task that is not cancelled.
        let store = self.store
        let save: @Sendable (AskSearchOnlyCommit?) async throws -> Void = {
            [state, modelID, failure, memoryRefusal, refreshedEvidence, beforeSavingReply, replyTaint] approvingCommit
            in
            try await beforeSavingReply(.finish)
            try await store.finishReply(
                id: replyID, state: state, text: text, modelID: modelID,
                durationMs: savedDuration,
                sources: sources, failure: failure?.rawValue, memoryRefusal: memoryRefusal,
                evidence: refreshedEvidence, approvingSearchOnlyCommit: approvingCommit, taint: replyTaint, at: .now)
        }
        do {
            let approvingCommit: AskSearchOnlyCommit?
            if guardedWebFinish, let liveWeb {
                approvingCommit = { commit in _ = try liveWeb.commit(commit) }
            } else {
                approvingCommit = nil
            }
            try await Task { try await save(approvingCommit) }.value
            guard !erasedMeetingReplies.contains(replyID) else { return false }
            let publishedWebAnswer =
                if state == .done || state == .searchOnly, let liveWeb, !liveSources.isEmpty,
                    runs[chatID]?.stopping != true
                {
                    publishSessionWebReply(
                        groundedReply
                            ?? SessionWebReply(
                                replyID: replyID, answer: nil, modelID: nil, localSourceNumbers: [],
                                citations: liveSources.map(\.citation)),
                        liveWeb: liveWeb, chatID: chatID, versionID: version.id)
                } else {
                    false
                }
            if state == .done || (groundedReply != nil && publishedWebAnswer) {
                await notifyReplyCompleted(chatID: chatID, title: thread.title)
            }
            if let failure {
                log(AskLogLine.failed(failure))
                await notifyReplyFailed(chatID: chatID)
            }
            log(
                AskLogLine.run(
                    state: state, passages: evidence.passages, items: evidence.items,
                    firstTokenMilliseconds: firstToken, milliseconds: elapsed,
                    model: ModelRegistry.languageModels.first { $0.id == modelID }?.id))
            return true
        } catch AskSearchOnlyCommitError.approvalRevoked {
            return await finishLocallyAfterRevocation()
        } catch AskMeetingInputError.erased {
            return false
        } catch {
            if await isErased(chatID) {
                log(AskLogLine.failed(.libraryUnavailable))
                return false
            }
            guard !erasedMeetingReplies.contains(replyID) else { return false }
            var preview = runs[chatID]?.preview ?? Preview(versionID: version.id)
            preview.text = text
            preview.phase = nil
            preview.waitingForModelID = nil
            // The store rechecks citation sources when saving. Do not display stale source copies while unsaved.
            preview.sources = []
            preview.webSources = []
            preview.saveFailed = true
            unwrittenReplies[chatID] = UnwrittenReply(
                replyID: replyID, preview: preview, save: { try await save(nil) },
                completedTitle: state == .done ? thread.title : nil)
            log(AskLogLine.failed(.libraryUnavailable))
            return false
        }
    }

    private func collectWebSources(in chatID: String) async {
        guard !Task.isCancelled, let webSearch, let approval = runs[chatID]?.webApproval else { return }

        let (responses, sink) = AsyncStream<[AskWebSearch.Citation]>.makeStream()
        // The transport can ignore cancellation. Closing its only result channel releases the local reply.
        let work = WebWork(
            producer: Task {
                if let citations = try? await webSearch.search(approval) { sink.yield(citations) }
                sink.finish()
            },
            finish: { sink.finish() })
        runs[chatID]?.webWork = work
        defer {
            work.cancel()
            runs[chatID]?.webApproval = nil
            runs[chatID]?.webWork = nil
        }
        for await citations in responses {
            guard runs[chatID]?.webApproval === approval,
                webSearch.commitIfApproved(
                    approval,
                    {
                        runs[chatID]?.preview.webSources = citations
                        publishPreview(in: chatID)
                    })
            else { return }
        }
    }

    private func collectLiveWebSources(_ liveWeb: LiveWeb, in chatID: String) async -> [LiveWebSource] {
        guard runs[chatID]?.liveWeb != nil, !Task.isCancelled else { return [] }
        let (responses, sink) = AsyncStream<[LiveWebSource]>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let work = WebWork(
            producer: Task {
                defer { sink.finish() }
                if let sources = try? await liveWeb.fetch() { sink.yield(sources) }
            },
            finish: { sink.finish() })
        runs[chatID]?.webWork = work
        defer {
            work.cancel()
            runs[chatID]?.webWork = nil
        }
        for await sources in responses where liveWeb.isCurrent { return sources }
        return []
    }

    /// Web-informed text is held outside the ordinary preview and its SQLite flush.
    private func groundedResult(_ request: LLMRequest, liveWeb: LiveWeb, in chatID: String) async throws -> LLMResult {
        guard liveWeb.isCurrent else { throw AskSearchOnlyCommitError.approvalRevoked }
        let (results, sink) = AsyncThrowingStream<LLMResult, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let producer = Task { [service] in
            do {
                try Task.checkCancellation()
                let output = try await service.streamAsk(request) { _ in }
                sink.yield(output)
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
        }
        runs[chatID]?.cancelGroundedStream = { [service] in
            sink.finish(throwing: AskSearchOnlyCommitError.approvalRevoked)
            producer.cancel()
            Task { await service.cancel(requestID: request.id) }
        }
        defer {
            sink.finish()
            producer.cancel()
            runs[chatID]?.cancelGroundedStream = nil
        }
        do {
            for try await output in results where liveWeb.isCurrent { return output }
        } catch {
            if liveWeb.isCurrent { throw error }
        }
        try Task.checkCancellation()
        throw AskSearchOnlyCommitError.approvalRevoked
    }

    private func publishSessionWebReply(
        _ reply: SessionWebReply, liveWeb: LiveWeb, chatID: String, versionID: String
    ) -> Bool {
        guard !erasedMeetingReplies.contains(reply.replyID) else { return false }
        guard (try? liveWeb.commit({ sessionWebReplies[chatID, default: [:]][versionID] = reply })) == true else {
            return false
        }
        publishPreview(in: chatID)
        return true
    }

    private func retireMeetingReplies(_ erased: Set<String>) {
        erasedMeetingReplies.formUnion(erased)
        var affected: Set<String> = []
        for (chat, run) in runs where run.replyID.map(erased.contains) == true {
            runs[chat]?.preview = Preview(versionID: run.versionID)
            _ = requestStop(chatID: chat)
            affected.insert(chat)
        }
        for (chat, reply) in unwrittenReplies where erased.contains(reply.replyID) {
            reply.retry?.cancel()
            unwrittenReplies[chat] = nil
            affected.insert(chat)
        }
        for (chat, replies) in sessionWebReplies {
            let remaining = replies.filter { !erased.contains($0.value.replyID) }
            guard remaining.count != replies.count else { continue }
            sessionWebReplies[chat] = remaining.isEmpty ? nil : remaining
            affected.insert(chat)
        }
        for chat in affected { publishPreview(in: chat) }
    }

    private func meetingErasureObservationEnded(_ watchID: UUID) {
        guard meetingErasureWatchID == watchID else { return }
        meetingErasureWatchID = nil
        meetingErasureWatch = nil
        recovery = nil
        let visible =
            runs.values.compactMap(\.replyID) + unwrittenReplies.values.map(\.replyID)
            + sessionWebReplies.values.flatMap { $0.values.map(\.replyID) }
        retireMeetingReplies(Set(visible))
        for (chat, run) in runs where run.replyID == nil { _ = requestStop(chatID: chat) }
    }

    private func watchSources(
        _ updates: AsyncThrowingStream<[AskSourceRecord], Error>.Iterator, in chatID: String,
        numbers: [Int: Int]? = nil
    ) -> Task<Void, Never> {
        Task {
            var updates = updates
            do {
                // The iterator belongs to the runner; advance it on the runner instead of sending it away.
                while let sources = try await updates.next(isolation: #isolation), !Task.isCancelled {
                    runs[chatID]?.preview.sources =
                        numbers.map { Self.renumberedSources(sources, using: $0) } ?? sources
                    publishPreview(in: chatID)
                }
            } catch {
                guard !Task.isCancelled else { return }
                runs[chatID]?.preview.sources = []
                publishPreview(in: chatID)
            }
        }
    }

    private static func renumberedSources(_ sources: [AskSourceRecord], using numbers: [Int: Int]) -> [AskSourceRecord]
    {
        sources.compactMap { source in
            guard let number = numbers[source.number] else { return nil }
            var source = source
            source.number = number
            return source
        }
    }

    private enum StreamMessage: Sendable {
        case event(LLMStreamEvent)
        case result(LLMResult)
    }

    func stream(_ request: LLMRequest, chatID: String, replyID: String) async throws -> LLMResult {
        let (events, sink) = AsyncThrowingStream<StreamMessage, Error>.makeStream()
        // A structured child must be joined even when its RPC doesn't respond to task cancellation.
        // This producer owns no runner state; closing the local stream retires its only output route.
        let producer = Task { [service] in
            do {
                try Task.checkCancellation()
                let result = try await service.streamAsk(request) { sink.yield(.event($0)) }
                sink.yield(.result(result))
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
        }
        runs[chatID]?.producer = producer
        runs[chatID]?.producerRequestID = request.id
        let flush = Task {
            var persisted = ""
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let text = runs[chatID]?.preview.text else { return }
                do {
                    if text != persisted {
                        try await beforeSavingReply(.flush)
                        try await store.updateReplyText(id: replyID, text: text)
                        persisted = text
                    }
                } catch {
                    if !Task.isCancelled { log(AskLogLine.failed(.libraryUnavailable)) }
                }
            }
        }
        defer {
            sink.finish()
            producer.cancel()
            flush.cancel()
            runs[chatID]?.producer = nil
            runs[chatID]?.producerRequestID = nil
        }
        for try await message in events {
            try Task.checkCancellation()
            switch message {
            case .event(let event) where event.requestID == request.id:
                switch event.kind {
                case .phase(let phase): runs[chatID]?.preview.phase = phase
                case .text(let delta): runs[chatID]?.preview.text += delta
                case .replaceText(let text): runs[chatID]?.preview.text = text
                }
                publishPreview(in: chatID)
            case .event:
                break
            case .result(let result):
                return result
            }
        }
        throw CancellationError()
    }

    private func chunks(for version: AskVersion, excerpts: [Int: String]) async throws -> [AskPrompt.AttachmentChunk] {
        var chunks: [AskPrompt.AttachmentChunk] = []
        for (index, ref) in version.attachments.enumerated() {
            let text: String?
            if let own = excerpts[index] {
                text = own
            } else {
                text = try await store.blob(hash: ref.blobHash)?.extractedText
            }
            if let text, !text.isEmpty {
                chunks.append(.init(name: ref.name, ownWriting: ref.ownWriting, text: text))
            }
        }
        return chunks
    }

    private static func earlierTurns(_ versions: [AskVersion]) -> [AskPrompt.Turn] {
        versions.map { version in
            AskPrompt.Turn(
                text: version.text, attachmentNames: version.attachments.map(\.name),
                reply: version.reply?.state.isFinal == true ? version.reply?.text : nil)
        }
    }

    private static func citedSources(in text: String, from sources: [AskSourceRecord]) -> [AskSourceRecord] {
        let numbers = AskCitations(text, passages: Set(sources.map(\.number))).cited
        // Keep the original passage numbers so persisted replies can parse their raw anchors on reopen.
        return numbers.compactMap { number in sources.first { $0.number == number } }
    }

    func log(_ line: String) {
        HaloLog.llm.notice("\(line, privacy: .public)")
    }
}
