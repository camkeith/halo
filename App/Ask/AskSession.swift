import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation

/// The library owner supplies the draft and routes; the app-owned runner owns evidence retrieval.
@Observable final class AskSession {
    /// Look in offers every library kind whose section ships, plus Chats (add-ask D26; add-meeting-capture adds
    /// Meetings by shipping its section). The kind and section names are the same words.
    nonisolated static func shippedKinds(_ registry: LibrarySectionRegistry = .shipping) -> [AskScope.Kind] {
        AskScope.Kind.displayOrder.filter { kind in
            kind == .chats || LibrarySection(rawValue: kind.rawValue).map(registry.shipped.contains) == true
        }
    }

    struct Transcript {
        let thread: AskThread
        let replies: [String: AskReplyDetails]
        let blobs: [String: AskAttachmentCardMetadata]
        var memories: [String: AskSavedMemory] = [:]
        var inDictations: Set<String> = []
        /// The search route that loaded this snapshot, even if that version was no longer available.
        var requestedRevealID: String?
    }

    @ObservationIgnored let store: LocalStore
    @ObservationIgnored private(set) lazy var attachmentPreview = AttachmentPreviewController(store: store)
    @ObservationIgnored private let runner: AskRunner
    @ObservationIgnored private let liveWebConfiguration: AskLiveWebConfiguration?
    @ObservationIgnored private let webHostID = UUID()
    @ObservationIgnored private var webOfflineObservation: ModelEgressPolicy.OfflineObservation?
    @ObservationIgnored private var webRun:
        (
            chatID: String, versionID: String, approval: AskWebSearch.Approval, live: Bool
        )?
    @ObservationIgnored private var webQueryRevision = UUID()
    @ObservationIgnored private let resolveModel: () -> AskRunner.Model?
    /// Called when a draft starts, with the model its reply would use (speed-up-answers D2).
    @ObservationIgnored private let loadModelEarly: (AskRunner.Model) -> Void
    @ObservationIgnored private let qualifiedModelsOverride: (() -> [ModelSpec])?
    @ObservationIgnored private let languageModels: LanguageModelCoordinator?
    @ObservationIgnored private let openModels: ((ModelSpec.ID) -> Void)?
    @ObservationIgnored let openMicrophoneSettings: @MainActor () -> Void
    @ObservationIgnored let checkSpeechStatus: (@MainActor () async -> SpeechServiceStatus?)?
    @ObservationIgnored let openSpeechModels: @MainActor () -> Void
    @ObservationIgnored private let chooseFiles: (NSWindow) async -> [URL]
    @ObservationIgnored private let writeToPasteboard: (String) -> Bool
    @ObservationIgnored private let isKeyWindow: (NSWindow) -> Bool
    @ObservationIgnored let announceCopy: (String) -> Void
    let readAloud: ReadAloud
    @ObservationIgnored let presentReplyMenu: ((NSMenu, NSView) -> Void)?
    @ObservationIgnored private var chatRead = UUID()
    @ObservationIgnored private var sharedChatRead: SharedChatRead?
    private(set) var copyPresentationID: UUID? = UUID()
    private var history = AskHistory(chatID: nil)
    @ObservationIgnored let composerField = AskComposerFieldHandle()
    var quickAskShortcut: QuickAskShortcut?
    @ObservationIgnored var quickAskLookup = ShortcutLookup.fixed()
    weak var dictation: DictationController?

    private var recordingWebEnabled = true
    private var recordingWebOffline = false
    private var sessionWebReplies: [String: AskRunner.SessionWebReply] = [:]
    private(set) var webDraftRevision = UUID()

    var webEnabled: Bool { liveWebConfiguration?.isEnabled ?? recordingWebEnabled }
    var webOffline: Bool { liveWebConfiguration?.isOffline ?? recordingWebOffline }
    var webConfigurationRevision: UUID? { liveWebConfiguration?.revision }

    /// The unsent message with where its parts came from (add-agent-memory D4).
    private var input = AskInput("") {
        didSet {
            if hasWebSearch, oldValue.text != input.text { webDraftRevision = UUID() }
            if oldValue.text.isEmpty, !input.text.isEmpty, let model = modelForNextReply() { loadModelEarly(model) }
        }
    }
    /// Text set without marks is of unknown origin.
    var draft: String {
        get { input.text }
        set { input = AskInput(newValue) }
    }
    var draftOrigins: [AskInputSpan] {
        get { input.origins }
        set { input.origins = newValue }
    }
    struct DraftFile: Identifiable {
        let id = UUID().uuidString
        var file: AskAttachmentReader.File
    }

    struct Draft {
        let text: String
        let origins: [AskInputSpan]
        let files: [DraftFile]
        let scope: AskScope
    }

    private(set) var draftFiles: [DraftFile] = [] {
        didSet { if hasWebSearch { webDraftRevision = UUID() } }
    }
    private(set) var isAttaching = false
    private(set) var isSending = false {
        didSet {
            guard !isSending else { return }
            let waiting = sendWaiters
            sendWaiters = []
            for waiter in waiting { waiter.resume() }
        }
    }
    @ObservationIgnored private var sendWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var notice: String? {
        didSet {
            refusedDictations = []
            alsoDeleted = nil
        }
    }
    /// The dictations that spoke a message which was not sent, for Delete on its notice.
    private var refusedDictations: [String] = []
    /// What else that Delete takes, once its notice asks.
    private(set) var alsoDeleted: AskMemory.AlsoDeleted?
    @ObservationIgnored private let memory: MemorySwitch
    private var memoryChoices: [String: AskMemory.Choice] = [:]
    /// What each shown message asks for, read once for each text: erasing replaces the text of a version.
    @ObservationIgnored private var memoryPlans: [String: (textHash: Int, offer: String?, plan: MemoryPlan?)] = [:]
    /// Erases a refused message or dictation and the app's own copies of it. True once its words are gone.
    @ObservationIgnored var eraseMessage: ((String) async -> Bool)?
    @ObservationIgnored var eraseDictation: ((String) async -> Bool)?
    /// Opens a memory in the Memory section.
    @ObservationIgnored var openMemory: ((String) -> Void)?
    /// Settings › Ask › Use memory, from a card that says it is off.
    @ObservationIgnored var useMemory: (() -> Void)?
    /// Remember… on a message and Edit… on a card; nil in Quick Ask, which has no window for the sheet.
    @ObservationIgnored var remember: ((MemoryRequest) -> Void)?
    /// Open on a change card: the item in its section (add-agent-tools D14).
    @ObservationIgnored var openItem: ((AgentItem) -> Void)?
    /// Undo on a change card: `NotesCoordinator.undoStep`, then what shows the change reads again.
    @ObservationIgnored var undoStep: ((_ stepID: String) async throws -> [UndoResult])?
    /// Do It on a waiting card: `AgentWriter.doIt`.
    @ObservationIgnored var doIt: ((_ stepID: String) async -> AgentWriter.Answer)?
    /// Let Ask change your library. A waiting card cannot run while it is off.
    @ObservationIgnored var changesLibrary: () -> Bool = { true }
    /// Asks before Retry on an answer whose changes stand, as a sheet on the chat's window.
    @ObservationIgnored var confirmRetry: ((Int) async -> RetryChoice)?
    var changeChoices: [String: ChangeChoice] = [:]
    @ObservationIgnored var announcedChanges: Set<String> = []
    /// Changes made before this session are not announced.
    @ObservationIgnored let openedAt = Date()
    private(set) var recent: [AskConversationRow] = []
    @ObservationIgnored private var erasedWords: Task<Void, Never>?
    isolated deinit { erasedWords?.cancel() }
    private(set) var activity: [String: AskRunner.Activity] = [:]
    var notices: AskNotices?
    private(set) var transcript: Transcript?
    private(set) var preview: AskRunner.Preview?
    private(set) var queuedMessage: AskRunner.QueuedMessage?
    private(set) var refusedFollowUp: AskRunner.RefusedFollowUp?
    private var removedQueue: (chatID: String, parentID: String, message: AskRunner.QueuedMessage)?
    private(set) var scope = AskScope(shipped: AskSession.shippedKinds()) {
        didSet { if hasWebSearch, oldValue != scope { webDraftRevision = UUID() } }
    }
    private(set) var composerFocusRequest = 0
    private(set) var edit: MessageEdit?
    private(set) var isChangingVersion = false
    @ObservationIgnored private var isRevealingSearch = false

    struct WebReview {
        let query: AskWebSearch.Review
        var requiresVisibleSurface: Bool { configurationRevision != nil }
        fileprivate let search: AskWebSearch
        fileprivate let configurationRevision: UUID?
        fileprivate let chatID: String?
        fileprivate let parentID: String?
        fileprivate let route: UUID
        fileprivate let revision: UUID
        fileprivate let queryRevision: UUID
    }

    private struct WebAuthorization {
        let approval: AskWebSearch.Approval
        var live: AskRunner.LiveWeb?
    }

    struct MessageEdit {
        let id = UUID()
        let versionID: String
        /// The editor reports the whole text, so only the parts that stay keep their marks.
        var text: String {
            didSet { origins = origins.carried(from: oldValue, to: text) }
        }
        private(set) var origins: [AskInputSpan]
        var lookIn: AskScope
        var cards: [Int]
        var addedFiles: [DraftFile] = []

        var attachmentCount: Int { cards.count + addedFiles.count }
    }

    init(
        store: LocalStore, runner: AskRunner, liveWebConfiguration: AskLiveWebConfiguration? = nil,
        chooseFiles: ((NSWindow) async -> [URL])? = nil,
        languageModels: LanguageModelCoordinator? = nil,
        openModels: ((ModelSpec.ID) -> Void)? = nil,
        openMicrophoneSettings: @escaping @MainActor () -> Void = { SystemSettingsPane.microphone.requestAndOpen() },
        checkSpeechStatus: (@MainActor () async -> SpeechServiceStatus?)? = nil,
        openSpeechModels: @escaping @MainActor () -> Void = {},
        writeToPasteboard: ((String) -> Bool)? = nil,
        isKeyWindow: @escaping (NSWindow) -> Bool = { $0.isKeyWindow },
        announceCopy: @escaping (String) -> Void = { announcement in
            NSAccessibility.post(
                element: NSApplication.shared, notification: .announcementRequested,
                userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        },
        readAloud: ReadAloud = ReadAloud(),
        presentReplyMenu: ((NSMenu, NSView) -> Void)? = nil,
        memory: MemorySwitch = MemorySwitch(),
        resolveModel: @escaping () -> AskRunner.Model? = { nil },
        loadModelEarly: @escaping (AskRunner.Model) -> Void = { _ in },
        qualifiedModels: (() -> [ModelSpec])? = nil
    ) {
        self.store = store
        self.runner = runner
        self.liveWebConfiguration = liveWebConfiguration
        self.resolveModel = resolveModel
        self.loadModelEarly = loadModelEarly
        qualifiedModelsOverride = qualifiedModels
        self.chooseFiles = chooseFiles ?? Self.openPanel
        self.languageModels = languageModels
        self.openModels = openModels
        self.openMicrophoneSettings = openMicrophoneSettings
        self.checkSpeechStatus = checkSpeechStatus
        self.openSpeechModels = openSpeechModels
        self.writeToPasteboard = writeToPasteboard ?? Self.writeToGeneralPasteboard
        self.isKeyWindow = isKeyWindow
        self.announceCopy = announceCopy
        self.readAloud = readAloud
        self.presentReplyMenu = presentReplyMenu
        self.memory = memory
        recordingWebOffline = runner.webSearch?.egress.isOffline == true
        webOfflineObservation = runner.webSearch?.egress.observeOffline { [weak self] offline in
            self?.recordingWebOffline = offline
            self?.webDraftRevision = UUID()
            if offline { self?.retireWeb() }
        }
    }

    private static func writeToGeneralPasteboard(_ text: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }

    func copyAnswerAction(
        in window: NSWindow, field: AskComposerFieldHandle, chatID: String, revealing versionID: String? = nil
    ) -> (() -> Void)? {
        guard copyPresentationID != nil, isKeyWindow(window), window.attachedSheet == nil,
            transcript(in: chatID, revealing: versionID) != nil
        else { return nil }
        return field.copyAnswerAction(in: window)
    }

    func beginCopyPresentation() {
        if copyPresentationID == nil { copyPresentationID = UUID() }
    }

    /// The host can keep a mounted thread when it closes. Its captured copy actions expire anyway.
    func endCopyPresentation() {
        copyPresentationID = nil
    }

    func copyText(_ text: String) -> Bool {
        guard !text.isEmpty, writeToPasteboard(text) else { return false }
        announceCopy("Copied")
        return true
    }

    func transcript(in chatID: String, revealing versionID: String? = nil) -> Transcript? {
        guard let transcript, transcript.thread.id == chatID, transcript.requestedRevealID == versionID else {
            return nil
        }
        return transcript
    }

    func livePreview(for version: AskVersion) -> AskRunner.Preview? {
        guard version.reply?.state.isFinal != true, preview?.versionID == version.id else { return nil }
        return preview
    }

    func sessionWebReply(for version: AskVersion) -> AskRunner.SessionWebReply? {
        guard transcript?.requestedRevealID == nil, liveWebConfiguration?.contains(version.id) == true,
            version.reply?.state.isFinal == true,
            let result = sessionWebReplies[version.id], result.replyID == version.reply?.id
        else { return nil }
        return result
    }

    func currentReply(_ version: AskVersion, in chatID: String, revealing versionID: String?) -> AskVersion? {
        guard transcript(in: chatID, revealing: versionID) != nil, let current = visibleVersion(version.id),
            current.reply?.id == version.reply?.id
        else { return nil }
        return current
    }

    func currentWebReply(
        for version: AskVersion, in chatID: String, revealing versionID: String?
    ) -> AskRunner.SessionWebReply? {
        currentReply(version, in: chatID, revealing: versionID).flatMap(sessionWebReply)
    }

    func copyReply(
        _ version: AskVersion, in chatID: String, revealing versionID: String?, requiresWebAnswer: Bool = false
    ) -> Bool {
        guard let current = currentReply(version, in: chatID, revealing: versionID) else { return false }
        let webAnswer = sessionWebReply(for: current)?.answer
        guard !requiresWebAnswer || webAnswer != nil else { return false }
        let live = livePreview(for: current)
        guard current.reply != nil || live?.evidenceLine != nil else { return false }
        return copyText(webAnswer ?? live?.text ?? current.reply?.text ?? "")
    }

    func readReply(
        _ readable: ReadAloud.Reply, from version: AskVersion, in chatID: String, revealing versionID: String?,
        requiresWebAnswer: Bool
    ) {
        guard let current = currentReply(version, in: chatID, revealing: versionID), readable.versionID == current.id
        else { return }
        if requiresWebAnswer {
            guard sessionWebReply(for: current)?.answer != nil else { return }
            liveWebConfiguration?.trackReading(readable, by: readAloud)
        }
        readAloud.read(readable)
    }

    func openWebCitation(
        _ index: Int, url: URL, from version: AskVersion, in chatID: String, revealing versionID: String?
    ) -> Bool {
        guard let web = currentWebReply(for: version, in: chatID, revealing: versionID),
            web.citations.indices.contains(index),
            web.citations[index].url == url, let liveWebConfiguration
        else { return false }
        liveWebConfiguration.openCitation(url)
        return true
    }

    func dictationSource(_ id: String) async throws -> DictationRecord? {
        try await store.dictation(id: id)
    }

    func memory(version id: String) async throws -> MemoryVersion? { try await store.memory(version: id) }

    func indexedCitation(replyID: String, number: Int) async throws -> AskBoundRetrievalCitation? {
        try await store.askRetrievalCitation(replyID: replyID, number: number)
    }

    func citedLocation(replyID: String, number: Int) async throws -> AsyncThrowingStream<AskCitedLocation?, Error> {
        try await store.observeAskCitedLocation(replyID: replyID, number: number)
    }

    private func modelForNextReply() -> AskRunner.Model? {
        if let languageModels { return languageModels.askModel() }
        return resolveModel()
    }

    var modelID: String? { modelForNextReply()?.id }
    var qualifiedModels: [ModelSpec] { qualifiedModelsOverride?() ?? languageModels?.qualifiedAskModels ?? [] }

    /// The largest qualified model smaller than the one that ran out of memory: offered as "Use {smaller} for This
    /// Reply" (D9). Choosing it runs only that reply on it; the Ask model setting is unchanged.
    func smallerModel(than id: ModelSpec.ID?) -> ModelSpec? {
        guard let failed = ModelRegistry.languageModels.first(where: { $0.id == id }) else { return nil }
        return qualifiedModels.filter { $0.id != failed.id && $0.totalBytes < failed.totalBytes }
            .max { $0.totalBytes < $1.totalBytes }
    }

    private var tierModelID: ModelSpec.ID {
        languageModels?.tierDefaultID ?? HardwareModelTiers.recommend(memoryBytes: 0).assistantModelID
    }

    var missingModelRecommendation: String? {
        guard openModels != nil, modelID == nil, languageModels?.hasNoAskModelFiles != false else { return nil }
        return ModelRegistry.languageModels.first { $0.id == tierModelID }?.displayName
    }

    func getModel() { openModels?(tierModelID) }

    var canOpenModels: Bool { openModels != nil }

    func openModelsForFailedReply(_ modelID: ModelSpec.ID?) { openModels?(modelID ?? tierModelID) }

    func chooseModel(_ id: ModelSpec.ID?) {
        guard let model = languageModels?.chooseAskModel(id) else { return }
        notice = "Next replies use \(model.displayName)"
    }

    var canSend: Bool {
        !isSending && !isAttaching
            && (!draftFiles.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var canMoveDraft: Bool { !isSending && !isAttaching && !isChangingVersion && edit == nil }

    private var webSearch: AskWebSearch? { liveWebConfiguration?.search ?? runner.webSearch }

    var hasWebSearch: Bool { webSearch != nil }
    var needsWebSetup: Bool { liveWebConfiguration != nil && !hasWebSearch }

    func openWebSettings() { liveWebConfiguration?.openSettings() }

    func canReviewWeb(in chatID: String?) -> Bool {
        guard webSearch?.egress.isOffline == false, webEnabled, liveWebConfiguration?.isRetiring != true,
            canSend, !isChangingVersion, edit == nil
        else { return false }
        if let chatID { return followUpParent(in: chatID) != nil }
        return true
    }

    func reviewWeb(_ query: String, in chatID: String?) -> WebReview? {
        guard canReviewWeb(in: chatID), let search = webSearch, let result = search.review(query: query) else {
            return nil
        }
        let parentID = chatID.flatMap { followUpParent(in: $0)?.id }
        discardWebReview()
        return WebReview(
            query: result, search: search, configurationRevision: webConfigurationRevision,
            chatID: chatID, parentID: parentID, route: chatRead, revision: webDraftRevision,
            queryRevision: webQueryRevision)
    }

    private func matches(_ review: WebReview, in chatID: String?) -> Bool {
        webEnabled && !webOffline && review.chatID == chatID && review.route == chatRead
            && review.revision == webDraftRevision && review.queryRevision == webQueryRevision
            && review.configurationRevision == webConfigurationRevision && liveWebConfiguration?.isRetiring != true
    }

    func setWebEnabled(_ enabled: Bool) {
        guard hasWebSearch, webEnabled != enabled else { return }
        if let liveWebConfiguration {
            liveWebConfiguration.setEnabled(enabled)
        } else {
            recordingWebEnabled = enabled
        }
        webDraftRevision = UUID()
        if !enabled { retireWeb() }
    }

    func retainWeb(in chatID: String?) {
        if let webRun, webRun.chatID != chatID { retireWeb() }
    }

    func discardWebReview() { webQueryRevision = UUID() }

    /// Closing or replacing a composer invalidates reviews even when the draft has no chat ID.
    func retireWebPresentation() {
        guard hasWebSearch || webRun != nil else { return }
        webDraftRevision = UUID()
        retireWeb()
    }

    func retireWeb() {
        guard let webRun else { return }
        self.webRun = nil
        webRun.approval.cancel()
        liveWebConfiguration?.release(webRun.approval, host: webHostID)
        Task { [runner] in
            await runner.cancelWebSearch(in: webRun.chatID, versionID: webRun.versionID)
        }
    }

    private func authorizeWeb(_ review: WebReview?, chatID: String, versionID: String) -> WebAuthorization? {
        guard let review else { return nil }
        retireWeb()
        let approval = review.query.approve()
        let search = review.search
        let isLive = search.publicationScope == .sessionOnly
        webRun = (chatID, versionID, approval, isLive)
        guard isLive, let liveWebConfiguration else { return WebAuthorization(approval: approval) }
        liveWebConfiguration.register(approval, host: webHostID, versionID: versionID)
        let revision = review.configurationRevision
        let provider = review.query.destination.provider
        let live = AskRunner.LiveWeb(
            fetch: { [weak self] in
                do {
                    return try await search.search(approval).map { source in
                        .init(
                            citation: .init(title: source.title, url: source.url, provider: source.provider),
                            excerpt: source.excerpt)
                    }
                } catch {
                    if !(error is CancellationError) {
                        await self?.reportWebFailure(
                            error, provider: provider, versionID: versionID, revision: revision)

                    }
                    throw error
                }
            },
            commit: { try search.commitIfApproved(approval, $0) },
            cancel: { approval.cancel() })
        return WebAuthorization(approval: approval, live: live)
    }

    private func reportWebFailure(_ error: Error, provider: String, versionID: String, revision: UUID?) {
        guard webRun?.versionID == versionID, webConfigurationRevision == revision else { return }
        if case .rejected(let status) = error as? AskWebHTTPTransport.Failure {
            if status == 429 {
                notice = "\(provider) is limiting search requests. Continuing with local sources."
                return
            }
            if provider == "Exa" && (status == 401 || status == 403) {
                notice = "Exa couldn’t authenticate this search. Check the API key in Settings."
                return
            }
            if provider == "SearXNG" && status == 403 {
                notice = "This SearXNG instance refused the search. Check that it allows JSON results."
                return
            }
        }
        notice =
            (error as? URLError)?.code == .timedOut
            ? "Public search timed out. Continuing with local sources."
            : "Public search was unavailable. Continuing with local sources."
    }

    func hasPendingReply(in chatID: String) async -> Bool {
        await runner.hasPendingReply(in: chatID)
    }

    func watchHistory(in chatID: String?) async {
        guard !Task.isCancelled else { return }
        replaceHistory([], in: chatID)
        do {
            for try await entries in try await store.observeAskHistory(chatID: chatID) {
                guard !Task.isCancelled else { return }
                replaceHistory(entries, in: chatID)
            }
        } catch {
            if !Task.isCancelled { replaceHistory([], in: chatID) }
        }
    }

    private func replaceHistory(_ entries: [AskHistory.Entry], in chatID: String?) {
        if let saved = history.escape() { input = saved }
        history = AskHistory(
            chatID: chatID, session: entries.filter { $0.chatID == chatID },
            library: entries.filter { $0.chatID != chatID })
    }

    var historyHint: String? { history.hint }

    func updateDraft(_ text: String) {
        guard !draft.utf8.elementsEqual(text.utf8) else { return }
        pasteRetryNotice = nil
        _ = history.escape()
        draft = text
    }

    func recallHistory(older: Bool, in chatID: String?) -> AskInput? {
        guard history.chatID == chatID, !isSending, !isAttaching, edit == nil else { return nil }
        let recalled = older ? history.up(from: input) : history.down(from: input)
        if let recalled { input = recalled }
        return recalled
    }

    func restoreHistoryDraft() -> AskInput? {
        guard !isSending, let saved = history.escape() else { return nil }
        input = saved
        return saved
    }

    var draftForHandoff: Draft { Draft(text: draft, origins: draftOrigins, files: draftFiles, scope: scope) }

    /// Do not replace an independent draft already in the receiving window.
    func adoptDraft(_ incoming: Draft) -> Bool {
        guard canMoveDraft, draft.isEmpty, draftFiles.isEmpty else { return false }
        input = AskInput(incoming.text, origins: incoming.origins)
        draftFiles = incoming.files
        scope = incoming.scope
        return true
    }

    func reportHandoffUnavailable() {
        notice = "Finish your draft in Halo before moving this chat."
    }

    func clearAfterHandoff() {
        retireWeb()
        chatRead = UUID()
        draft = ""
        draftFiles = []
        scope.everything()
        transcript = nil
        preview = nil
        queuedMessage = nil
        removedQueue = nil
        notice = nil
        pasteRetryNotice = nil
        refusedFollowUp = nil
    }

    private static func openPanel(_ window: NSWindow) async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }

    func attachFiles(in window: NSWindow) async {
        guard !isAttaching else { return }
        isAttaching = true
        defer { isAttaching = false }
        let urls = await chooseFiles(window)
        // A send still finishing has already taken its files and clears the draft's list when it saves. Files chosen
        // meanwhile wait for it and go with the next message, instead of being dropped (issue #209).
        while isSending { await withCheckedContinuation { sendWaiters.append($0) } }
        await readDraftFiles(urls)
    }

    func acceptDroppedFiles(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, canMoveDraft else { return false }
        isAttaching = true
        Task {
            defer { isAttaching = false }
            await readDraftFiles(files)
        }
        return true
    }

    private func readDraftFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let batch = await AskAttachmentReader.read(urls, existing: draftFiles.count)
        guard !Task.isCancelled else { return }
        draftFiles.append(contentsOf: batch.files.map { DraftFile(file: $0) })
        notice = batch.failures.first?.message ?? batch.notice
    }

    func removeDraftFile(id: String) {
        guard !isSending, !isAttaching else { return }
        draftFiles.removeAll { $0.id == id }
    }

    /// Drops only the cards this send had already captured. A card attached while the save is still in flight
    /// stays for the next message; clearing the whole list races that attach on the Xcode 27 canary (issue #213).
    private func removeDraftFiles(withIDs ids: [String]) {
        guard !ids.isEmpty else { return }
        let drop = Set(ids)
        draftFiles.removeAll { drop.contains($0.id) }
    }

    private(set) var pasteRetryNotice: String?

    func attachPastedText(_ text: String) -> DraftFile? {
        guard canMoveDraft else {
            pasteRetryNotice = "Text wasn’t attached. Paste again when the draft is ready."
            return nil
        }
        pasteRetryNotice = nil
        let limit = AskAttachmentLimits.accept(count: 1, existing: draftFiles.count)
        guard limit.accepted == 1 else {
            notice = limit.message
            return nil
        }
        guard let file = AskAttachmentReader.pastedText(text, ownWriting: false) else {
            notice =
                text.utf8.count > AskAttachmentLimits.maxFileBytes
                ? AskAttachmentLimits.tooLargeMessage(name: "Pasted text") : PastedTextEditorState.emptyHelp
            return nil
        }
        let card = DraftFile(file: file)
        draftFiles.append(card)
        notice = nil
        return card
    }

    func editPastedText(id: String, text: String, ownWriting: Bool) -> Bool {
        guard canMoveDraft, let index = draftFiles.firstIndex(where: { $0.id == id && $0.file.draft.kind == "pasted" }),
            let file = AskAttachmentReader.pastedText(text, ownWriting: ownWriting)
        else { return false }
        draftFiles[index].file = file
        return true
    }

    func stoppableVersion(in chatID: String?) -> String? {
        guard let chatID, transcript?.thread.id == chatID, let preview, !preview.saveFailed,
            let version = visibleVersion(preview.versionID), version.reply?.state.isFinal != true
        else { return nil }
        return version.id
    }

    func stopReply(in chatID: String, versionID: String) async {
        guard stoppableVersion(in: chatID) == versionID else { return }
        await runner.stop(chatID: chatID, versionID: versionID)
    }

    func cancelQueuedReply(in chatID: String, versionID: String) async {
        guard !isRevealingSearch, transcript?.thread.id == chatID else { return }
        await runner.cancelQueuedReply(chatID: chatID, versionID: versionID)
    }

    func chatRow(_ row: AskConversationRow) -> AskChatRowInput {
        AskViewInputs.chatRow(row, activity: activity[row.id], unread: notices?.unread.contains(row.id) == true)
    }

    func watchActivity(updateCount: (Int) -> Void = { _ in }) async {
        for await snapshot in await runner.activityUpdates() {
            guard !Task.isCancelled else { return }
            if activity != snapshot { activity = snapshot }
            updateCount(snapshot.count)
        }
    }

    func sendQueuedMessageNow(in chatID: String, versionID: String? = nil) async {
        guard !isSending, !isChangingVersion, !isRevealingSearch, edit == nil,
            transcript?.thread.id == chatID
        else { return }
        await runner.sendNow(in: chatID, versionID: versionID)
    }

    func canUndoQueuedRemoval(in chatID: String) -> Bool {
        guard let removedQueue, removedQueue.chatID == chatID else { return false }
        return queuedMessage == nil && preview?.versionID == removedQueue.parentID
    }

    func handleQueueRecovery(_ action: AskMessageAction, in chatID: String, versionID: String) async {
        switch action {
        case .retrySend: await retryRefusedFollowUp(in: chatID, versionID: versionID)
        case .restoreDraft: await restoreRefusedFollowUp(in: chatID, versionID: versionID)
        case .remove: await removeQueuedMessage(in: chatID, versionID: versionID)
        default: break
        }
    }

    func removeQueuedMessage(in chatID: String, versionID: String) async {
        guard !isRevealingSearch, transcript?.thread.id == chatID else { return }
        if refusedFollowUp?.message.version.id == versionID {
            await runner.takeRefusedFollowUp(in: chatID, versionID: versionID)
            return
        }
        guard let parentID = preview?.versionID else { return }
        let read = chatRead
        guard let removed = await runner.removeQueuedMessage(in: chatID, versionID: versionID), chatRead == read else {
            return
        }
        removedQueue = (chatID, parentID, removed)
    }

    var canRestoreRefusedFollowUp: Bool {
        canMoveDraft && draft.isEmpty && draftFiles.isEmpty && !isRevealingSearch
    }

    func restoreRefusedFollowUp(in chatID: String, versionID: String) async {
        guard canRestoreRefusedFollowUp, transcript?.thread.id == chatID else { return }
        let read = chatRead
        isSending = true
        defer { isSending = false }
        guard let refused = await runner.takeRefusedFollowUp(in: chatID, versionID: versionID) else { return }
        guard chatRead == read, draft.isEmpty, draftFiles.isEmpty else {
            await runner.putBackRefusedFollowUp(refused, in: chatID)
            return
        }
        let message = refused.message
        _ = history.escape()
        input = AskInput(message.version.text, origins: message.version.origins)
        draftFiles = zip(message.version.attachments, message.attachments).map { ref, file in
            DraftFile(
                file: .init(reference: ref, draft: file, unreadableMessage: nil, extractedTextWasTruncated: false))
        }
        scope = message.version.lookIn
        requestComposerFocus()
    }

    func retryRefusedFollowUp(in chatID: String, versionID: String) async {
        guard !isSending, !isChangingVersion, !isRevealingSearch, edit == nil,
            transcript?.thread.id == chatID
        else { return }
        isSending = true
        defer { isSending = false }
        await runner.retryRefusedFollowUp(in: chatID, versionID: versionID)
    }

    func undoQueuedRemoval(in chatID: String) async {
        guard canUndoQueuedRemoval(in: chatID), !isRevealingSearch, let removedQueue else { return }
        self.removedQueue = nil
        await runner.restoreQueuedMessage(removedQueue.message, in: chatID)
    }

    func updateScope(_ id: String) {
        Self.toggleScope(id, in: &scope)
    }

    func presetScope(for section: String) {
        scope = AskScope.preset(for: section, shipped: scope.shipped)
    }

    func requestComposerFocus() {
        composerFocusRequest += 1
    }

    private static func toggleScope(_ id: String, in scope: inout AskScope) {
        if id == "everything" {
            scope.everything()
        } else if let kind = AskScope.Kind(rawValue: id) {
            scope.toggle(kind: kind)
        }
    }

    func refreshRecent() async {
        if let rows = try? await store.recentConversations(limit: 5), !Task.isCancelled { recent = rows }
        guard memory.isOffered, erasedWords == nil else { return }
        // Recent can name a chat by words that are erased while another section is shown (add-agent-memory D6).
        erasedWords = Task { [weak self, store] in
            await followErasedWords(in: store) {
                if let rows = try? await store.recentConversations(limit: 5) { self?.recent = rows }
            }
            self?.erasedWords = nil
        }
    }

    func allChats() async throws -> [AskConversationRow] {
        try await store.allConversations(before: nil, limit: Int.max)
    }

    /// Renames a chat (one journaled `renamed-chat` change set); an empty title is refused. Recent reloads at once.
    func renameChat(_ id: String, to title: String) async -> Bool {
        do {
            try await store.renameConversation(id: id, title: title, at: .now)
            await refreshRecent()
            return true
        } catch {
            return false
        }
    }

    func landingStarters(facts: AskStarters.Facts, recentDictationIDs: [String], now: Date, calendar: Calendar)
        async -> [String]
    {
        (try? await AskRetriever(store: store).landingStarters(
            facts: facts, recentDictationIDs: recentDictationIDs, now: now, calendar: calendar)) ?? []
    }

    /// The read of the shown chat, shared by every host that shows the same chat and version. On macOS 27 an outgoing
    /// navigation stack appears beside the incoming one, so two hosts start a watch for the same chat at once and the
    /// outgoing one stops first; the read ends only when its last host stops (issue #209).
    @MainActor private final class SharedChatRead {
        let id: String
        let versionID: String?
        let read: UUID
        var hosts = 1
        var finished = false
        var task: Task<Void, Never>?

        init(id: String, versionID: String?, read: UUID) {
            self.id = id
            self.versionID = versionID
            self.read = read
        }
    }

    func watchChat(_ id: String, revealing versionID: String? = nil) async {
        // A replaced SwiftUI task can first run after its successor has claimed the chat.
        guard !Task.isCancelled else { return }
        let shared: SharedChatRead
        if let current = sharedChatRead, current.id == id, current.versionID == versionID, current.read == chatRead,
            !current.finished
        {
            current.hosts += 1
            shared = current
        } else {
            if versionID != nil { retireWeb() } else { retainWeb(in: id) }
            let read = UUID()
            chatRead = read
            edit = nil
            isRevealingSearch = versionID != nil
            if transcript(in: id, revealing: versionID) == nil { transcript = nil }
            preview = nil
            sessionWebReplies = [:]
            queuedMessage = nil
            refusedFollowUp = nil
            removedQueue = nil
            shared = SharedChatRead(id: id, versionID: versionID, read: read)
            sharedChatRead = shared
            shared.task = Task {
                await readChat(id, revealing: versionID, read: read)
                shared.finished = true
            }
        }
        // This host holds its share until its own task is cancelled.
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        shared.hosts -= 1
        guard shared.hosts == 0 else { return }
        // A host that starts while this read winds down starts its own.
        if sharedChatRead === shared { sharedChatRead = nil }
        shared.task?.cancel()
        await shared.task?.value
    }

    private func readChat(_ id: String, revealing versionID: String?, read: UUID) async {
        defer {
            if chatRead == read {
                edit = nil
                transcript = nil
                preview = nil
                sessionWebReplies = [:]
                queuedMessage = nil
                refusedFollowUp = nil
                removedQueue = nil
                // Nothing tells this chat about a Forget while it is closed, so it asks again when it opens.
                dropClosestMemories()
            }
        }
        async let erased: Void = askAgainAfterErasedWords(read: read)
        async let saved: Void = watchSavedConversation(id, revealing: versionID, read: read)
        let updates = await runner.updates(in: id)
        for await state in updates {
            guard !Task.isCancelled, chatRead == read else { return }
            sessionWebReplies = state.sessionWebReplies
            queuedMessage = versionID == nil ? state.queued : nil
            refusedFollowUp = versionID == nil ? state.refused : nil
            if let removedQueue, state.preview?.versionID != removedQueue.parentID || state.queued != nil {
                self.removedQueue = nil
            }
            // Retain the last preview until the atomic terminal snapshot replaces it in the view.
            if let update = state.preview,
                transcript?.thread.selectedPath().contains(where: {
                    $0.id == update.versionID && $0.reply?.state.isFinal == true
                }) != true
            {
                preview = update
            }
        }
        _ = await (saved, erased)
    }

    /// The older sentence on a "Replace what Halo remembered before?" card may be what was just forgotten (D6).
    private func askAgainAfterErasedWords(read: UUID) async {
        guard memory.isOffered else { return }
        await followErasedWords(in: store) {
            guard chatRead == read else { return }
            dropClosestMemories()
            await findClosestMemory()
        }
    }

    private func dropClosestMemories() {
        for id in Array(memoryChoices.keys) {
            memoryChoices[id]?.closest = nil
            memoryChoices[id]?.asked = nil
        }
    }

    private func watchSavedConversation(_ id: String, revealing versionID: String?, read: UUID) async {
        do {
            let snapshots = try await store.observeAskConversation(id: id)
            for try await snapshot in snapshots {
                guard !Task.isCancelled, chatRead == read else { return }
                guard let snapshot else {
                    guard transcript?.thread.id == id else { throw StoreError.invalidChat }
                    // Erased while it was open. The library is fine, and the host lets go of the chat.
                    transcript = nil
                    preview = nil
                    return
                }
                var thread = snapshot.thread
                if let versionID { reveal(versionID, in: &thread) }
                // Only an erasure changes what a sent message says, and its editor still holds the old words.
                if let edit, let before = transcript?.thread.version(id: edit.versionID)?.text,
                    thread.version(id: edit.versionID)?.text != before
                {
                    self.edit = nil
                }
                transcript = Transcript(
                    thread: thread, replies: snapshot.replies, blobs: snapshot.blobs, memories: snapshot.memories,
                    inDictations: snapshot.inDictations, requestedRevealID: versionID)
                announceNewChanges()
                if let webRun, !webRun.live, webRun.chatID == id,
                    thread.version(id: webRun.versionID)?.reply?.state.isFinal == true
                {
                    self.webRun = nil
                }
                if thread.selectedPath().contains(where: {
                    $0.id == preview?.versionID && $0.reply?.state.isFinal == true
                }) {
                    preview = nil
                }
                await findClosestMemory()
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

    func retryReplySave(in chatID: String, versionID: String) async {
        guard transcript?.thread.id == chatID, visibleVersion(versionID) != nil else { return }
        await runner.retryReplySave(in: chatID, versionID: versionID)
    }

    func beginEdit(_ version: AskVersion) {
        guard edit == nil, !isChangingVersion, !isRevealingSearch, preview?.saveFailed != true,
            visibleVersion(version.id) != nil
        else { return }
        edit = MessageEdit(
            versionID: version.id, text: version.text, origins: version.origins, lookIn: version.lookIn,
            cards: Array(version.attachments.indices))
    }

    func canAttachMessageAsFile(_ version: AskVersion, in chatID: String) -> Bool {
        version.reply?.state == .failed && canMoveDraft && !isRevealingSearch
            && transcript?.replies[version.id]?.failure == AskLogLine.FailureReason.tooLong.rawValue
            && preview?.saveFailed != true && currentReply(version, in: chatID, revealing: nil) == version
            && version.attachments.count < AskAttachmentLimits.perMessage
            && version.text.utf8.count <= AskAttachmentLimits.maxFileBytes && !version.text.allSatisfy(\.isWhitespace)
    }

    func attachMessageAsFile(_ version: AskVersion, in chatID: String) {
        guard canAttachMessageAsFile(version, in: chatID),
            let file = AskAttachmentReader.pastedText(version.text, ownWriting: false)
        else { return }
        edit = MessageEdit(
            versionID: version.id, text: "", origins: [], lookIn: version.lookIn,
            cards: Array(version.attachments.indices), addedFiles: [DraftFile(file: file)])
    }

    func changeEdit(_ id: UUID, _ change: (inout MessageEdit) -> Void) {
        guard !isChangingVersion, var draft = edit, draft.id == id else { return }
        change(&draft)
        edit = draft
    }

    func toggleEditScope(_ id: UUID, kind: String) -> AskScope? {
        changeEdit(id) { Self.toggleScope(kind, in: &$0.lookIn) }
        return edit?.id == id ? edit?.lookIn : nil
    }

    func removeEditCard(_ id: UUID, index: Int) {
        changeEdit(id) { $0.cards.removeAll { $0 == index } }
    }

    func removeAddedEditFile(_ id: UUID, fileID: String) {
        changeEdit(id) { $0.addedFiles.removeAll { $0.id == fileID } }
    }

    func attachEditFiles(_ id: UUID, in window: NSWindow) async {
        guard !isAttaching, !isSending, !isChangingVersion, !isRevealingSearch,
            let edit, edit.id == id, edit.attachmentCount < AskAttachmentLimits.perMessage,
            visibleVersion(edit.versionID) != nil
        else { return }
        isAttaching = true
        defer { isAttaching = false }
        let urls = await chooseFiles(window)
        guard !Task.isCancelled, !urls.isEmpty, let draft = self.edit, draft.id == id else { return }
        let batch = await AskAttachmentReader.read(urls, existing: draft.attachmentCount)
        guard !Task.isCancelled, self.edit?.id == id, visibleVersion(edit.versionID) != nil else { return }
        changeEdit(id) { $0.addedFiles.append(contentsOf: batch.files.map { DraftFile(file: $0) }) }
        notice = batch.failures.first?.message ?? batch.notice
    }

    func cancelEdit(_ id: UUID) {
        guard !isChangingVersion, edit?.id == id else { return }
        edit = nil
    }

    func sendEdit(_ id: UUID) async {
        guard !isAttaching, let edit, edit.id == id, var thread = transcript?.thread,
            let original = visibleVersion(edit.versionID),
            edit.attachmentCount > 0 || !edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        if await refusesToSend(AskInput(edit.text, origins: edit.origins)) { return }
        // The answer of the edited message is replaced: its changes are settled first (add-agent-tools D14).
        guard await settleChanges(before: original.id), self.edit?.id == id else { return }
        let files = edit.addedFiles.map(\.file)
        let refs = edit.cards.map { original.attachments[$0] } + files.map(\.reference)
        guard
            let fork = thread.edit(
                versionID: original.id, text: edit.text, origins: edit.origins, attachments: refs, lookIn: edit.lookIn,
                at: .now)
        else {
            cancelEdit(id)
            return
        }
        await saveFork(fork, from: original.id, attachments: files.map(\.draft), closingEdit: id)
    }

    func retry(_ versionID: String, using modelID: ModelSpec.ID? = nil) async {
        guard edit == nil, var thread = transcript?.thread, let fork = thread.retry(versionID: versionID, at: .now)
        else { return }
        let model = modelID.flatMap { id in
            qualifiedModels.contains { $0.id == id }
                ? AskRunner.Model(id: id, contextTokens: FitEstimator.agentContext) : nil
        }
        guard modelID == nil || model != nil else { return }
        await saveFork(fork, from: versionID, model: model)
    }

    private func saveFork(
        _ fork: AskVersion, from versionID: String, attachments: [AskDraftAttachment] = [], closingEdit: UUID? = nil,
        model override: AskRunner.Model? = nil
    ) async {
        let model = override ?? modelForNextReply()
        await changeVersion(of: versionID) { [self] chatID in
            let epoch = try await runner.prepareAdmission()
            try await store.addVersion(
                turnID: fork.turnID, version: fork, attachments: attachments, select: true, startsReply: true)
            if edit?.id == closingEdit { edit = nil }
            try await runner.enqueue(
                chatID: chatID, versionID: fork.id, model: model,
                excerpts: AskRunner.excerpts(attachments, from: fork.attachments.count - attachments.count),
                epoch: epoch)
        }
    }

    func stepVersion(_ versionID: String, by delta: Int) async {
        guard edit == nil, let turn = transcript?.thread.turns.first(where: { $0.selectedVersionID == versionID }),
            let index = turn.versions.firstIndex(where: { $0.id == versionID }),
            turn.versions.indices.contains(index + delta)
        else { return }
        let destination = turn.versions[index + delta].id
        await changeVersion(of: versionID) { [self] _ in try await store.selectVersion(id: destination) }
    }

    private func visibleVersion(_ id: String) -> AskVersion? {
        transcript?.thread.selectedPath().first { $0.id == id }
    }

    private func changeVersion(of versionID: String, work: (String) async throws -> Void) async {
        guard !isSending, !isChangingVersion, !isRevealingSearch, let chatID = transcript?.thread.id,
            visibleVersion(versionID) != nil
        else { return }
        let read = chatRead
        isChangingVersion = true
        notice = nil
        defer { isChangingVersion = false }
        await runner.stopForVersionChange(chatID: chatID)
        guard await runner.preview(in: chatID)?.saveFailed != true else { return }
        guard chatRead == read, visibleVersion(versionID) != nil else { return }
        do {
            try await work(chatID)
        } catch StoreError.invalidAttachment {
            if chatRead == read {
                notice = "An attachment changed or couldn’t be read. Restore it or remove it to send."
            }
        } catch {
            if chatRead == read { notice = "Ask can’t open your library right now." }
        }
    }

    private func followUpParent(in chatID: String) -> AskVersion? {
        guard canSend, refusedFollowUp == nil, !isChangingVersion, edit == nil, !isRevealingSearch, preview == nil,
            let thread = transcript?.thread, thread.id == chatID,
            let parent = thread.selectedPath().last, parent.reply?.state.isFinal == true
        else { return nil }
        return parent
    }

    func canSendFollowUp(in chatID: String) -> Bool {
        if let active = preview, transcript?.thread.id == chatID {
            return canQueueFollowUp(after: active.versionID)
        }
        return followUpParent(in: chatID) != nil
    }

    func sendFollowUp(
        in chatID: String, webReview: WebReview? = nil, webRouteIsCurrent: @MainActor () -> Bool = { true }
    ) async {
        if let webReview, !canReviewWeb(in: chatID) || !matches(webReview, in: chatID) || !webRouteIsCurrent() {
            return
        }
        if let active = preview, transcript?.thread.id == chatID {
            await queueFollowUp(in: chatID, after: active.versionID)
            return
        }
        guard let parent = followUpParent(in: chatID) else { return }
        if let webReview, webReview.parentID != parent.id { return }
        if await refusesToSend(AskInput(draft, origins: draftOrigins)) { return }
        let read = chatRead
        let text = draft
        _ = history.escape()
        let files = draftFiles.map(\.file)
        let draftFileIDs = draftFiles.map(\.id)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, origins: draftOrigins, sentAt: .now, lookIn: scope,
            attachments: files.map(\.reference))
        let model = modelForNextReply()
        let approval = authorizeWeb(webReview, chatID: chatID, versionID: version.id)
        notice = nil
        isSending = true
        var enqueued = false
        defer {
            isSending = false
            if !enqueued, webRun?.versionID == version.id { retireWeb() }
        }
        // The store can publish a terminal reply just before the runner releases its slot.
        if let finishing = await runner.preview(in: chatID) {
            guard finishing.versionID == parent.id else { return }
            await runner.waitForReply(in: chatID)
        }
        do {
            let epoch = try await runner.prepareAdmission()
            guard await !runner.hasRefusedFollowUp(in: chatID), chatRead == read,
                transcript?.thread.selectedPath().last?.id == parent.id
            else { return }
            try await store.appendTurn(
                conversationID: chatID, parentVersionID: parent.id, version: version, attachments: files.map(\.draft),
                startsReply: true)
            if let webReview, !matches(webReview, in: chatID) || !webRouteIsCurrent() { approval?.approval.cancel() }
            if draft == text { draft = "" }
            removeDraftFiles(withIDs: draftFileIDs)
            try await runner.enqueue(
                chatID: chatID, versionID: version.id, model: model, excerpts: AskRunner.excerpts(files.map(\.draft)),
                epoch: epoch,
                webApproval: approval?.live == nil ? approval?.approval : nil, liveWeb: approval?.live)
            enqueued = true
        } catch StoreError.invalidAttachment {
            notice = "An attachment changed or couldn’t be read. Restore it or remove it to send."
        } catch {
            notice = "Ask can’t open your library right now."
        }
    }

    private func canQueueFollowUp(after versionID: String) -> Bool {
        guard canSend, refusedFollowUp == nil, !isChangingVersion, edit == nil, !isRevealingSearch,
            preview?.saveFailed != true,
            let parent = transcript?.thread.selectedPath().last
        else { return false }
        return parent.id == versionID && parent.reply?.state.isFinal != true
    }

    private func queueFollowUp(in chatID: String, after versionID: String) async {
        guard canQueueFollowUp(after: versionID) else { return }
        if await refusesToSend(AskInput(draft, origins: draftOrigins)) { return }
        let text = draft
        _ = history.escape()
        let files = draftFiles.map(\.file)
        let draftFileIDs = draftFiles.map(\.id)
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, origins: draftOrigins, sentAt: .now, lookIn: scope,
            attachments: files.map(\.reference))
        let model = modelForNextReply()
        notice = nil
        isSending = true
        defer { isSending = false }
        do {
            try await runner.queueMessage(
                in: chatID, version: version, attachments: files.map(\.draft), model: model,
                afterVersionID: versionID)
            if draft == text { draft = "" }
            removeDraftFiles(withIDs: draftFileIDs)
        } catch StoreError.invalidAttachment {
            notice = "Add up to \(AskAttachmentLimits.perMessage) files to the queued message."
        } catch {
            notice = "Couldn’t queue that message. Your draft is still here."
        }
    }

    /// Publish the saved first question before waiting for local evidence or a model reply.
    func sendFirst(
        webReview: WebReview? = nil, webRouteIsCurrent: @MainActor () -> Bool = { true }, open: (String) -> Void
    ) async {
        guard canSend else { return }
        if let webReview, !canReviewWeb(in: nil) || !matches(webReview, in: nil) || !webRouteIsCurrent() { return }
        if await refusesToSend(AskInput(draft, origins: draftOrigins)) { return }
        let read = chatRead
        let text = draft
        _ = history.escape()
        let model = modelForNextReply()
        let now = Date.now
        let files = draftFiles.map(\.file)
        let draftFileIDs = draftFiles.map(\.id)
        let thread = AskThread.start(
            text: text, origins: draftOrigins, attachments: files.map(\.reference), lookIn: scope, at: now)
        guard let version = thread.selectedPath().first else { return }
        let approval = authorizeWeb(webReview, chatID: thread.id, versionID: version.id)
        notice = nil
        isSending = true
        var enqueued = false
        defer {
            isSending = false
            if !enqueued, webRun?.versionID == version.id { retireWeb() }
        }
        do {
            let epoch = try await runner.prepareAdmission()
            let id = try await store.createConversation(
                id: thread.id, firstVersion: version, attachments: files.map(\.draft), at: now, startsReply: true)
            if let webReview, !matches(webReview, in: nil) || !webRouteIsCurrent() { approval?.approval.cancel() }
            if draft.utf8.elementsEqual(text.utf8), draftOrigins == version.origins { draft = "" }
            removeDraftFiles(withIDs: draftFileIDs)
            // A chat opened during the save owns the transcript. The saved question still needs its reply.
            if chatRead == read {
                chatRead = UUID()
                transcript = Transcript(thread: thread, replies: [:], blobs: [:])
                preview = nil
                sessionWebReplies = [:]
                open(id)
            }
            try await runner.enqueue(
                chatID: id, versionID: version.id, model: model, excerpts: AskRunner.excerpts(files.map(\.draft)),
                epoch: epoch,
                webApproval: approval?.live == nil ? approval?.approval : nil, liveWeb: approval?.live)
            enqueued = true
            await refreshRecent()
        } catch StoreError.invalidAttachment {
            notice = "An attachment changed or couldn’t be read. Restore it or remove it to send."
        } catch {
            notice = "Ask can’t open your library right now."
        }
    }
}

/// Requests to remember (add-agent-memory D4).
extension AskSession {
    /// True when the message asks Halo to remember what is certainly a secret. It is checked before anything is stored,
    /// and the words stay in the composer.
    private func refusesToSend(_ input: AskInput) async -> Bool {
        guard memory.isOffered, case .refuse(let refusal, _)? = MemoryPlan.read(input), refusal.isCertainSecret else {
            return false
        }
        let text = AskMemory.notSent(refusal)
        notice = text
        let spoken = Array(Set(input.origins.compactMap(\.dictationID)))
        // Unread, the library may still hold it, so Halo says nothing about Dictations.
        guard !spoken.isEmpty, let held = try? await store.heldDictations(spoken), !held.isEmpty, notice == text else {
            return true
        }
        notice = text + " It is in Dictations."
        refusedDictations = held
        return true
    }

    var canDeleteRefusedDictations: Bool { eraseDictation != nil && !refusedDictations.isEmpty }

    func deleteRefusedDictations() async {
        guard let eraseDictation else { return }
        let asked = refusedDictations
        // The first press asks. It cannot be undone.
        guard notice == AskMemory.deletesDictation else {
            let also = await AskMemory.AlsoDeleted.read(in: store, isOffered: memory.isOffered) {
                try await $0.memoryLoss(from: [.dictations(asked)])
            }
            guard refusedDictations == asked, notice != AskMemory.deletesDictation else { return }
            notice = AskMemory.deletesDictation
            refusedDictations = asked
            alsoDeleted = also
            return
        }
        guard await alsoDeleted?.keepsUnticked() ?? true else {
            // The next press asks again.
            notice = AskMemory.notKept
            refusedDictations = asked
            return
        }
        var left: [String] = []
        for id in asked where await !eraseDictation(id) { left.append(id) }
        notice = left.isEmpty ? "Deleted from Dictations." : "Not deleted. It is still in Dictations."
        refusedDictations = left
    }

    func tickAlsoDeleted(_ isOn: Bool) { alsoDeleted?.isTicked = isOn }

    func tickAlsoDeleted(_ isOn: Bool, for version: AskVersion) {
        memoryChoices[version.id]?.alsoDeleted?.isTicked = isOn
    }

    private func memoryPlan(for version: AskVersion) -> MemoryPlan? {
        guard memory.isOffered else { return nil }
        let hash = version.text.hashValue
        let offer = rememberOffer(for: version)?.arguments
        if let known = memoryPlans[version.id], known.textHash == hash, known.offer == offer { return known.plan }
        let message = AskInput(version.text, origins: version.origins)
        let plan =
            AskMemory.plan(for: version)
            ?? AgentRememberOffer(arguments: offer, in: message)?.plan(in: message)
        memoryPlans[version.id] = (hash, offer, plan)
        return plan
    }

    /// The step of a card that Ask offered with `offer_to_remember` (add-agent-tools D10). It stays while the card does,
    /// after Save too, so the card can say what was saved.
    private func rememberOffer(for version: AskVersion) -> AskStepRecord? {
        transcript?.replies[version.id]?.steps.last {
            $0.tool == AgentToolName.offerToRemember.rawValue && $0.state == .proposed
        }
    }

    /// The card under a finished reply.
    func memoryCard(for version: AskVersion) -> AskMemoryCard? {
        guard version.reply?.state.isFinal == true, let transcript, let plan = memoryPlan(for: version) else {
            return nil
        }
        return AskMemory.card(
            for: version, plan: plan, saved: transcript.memories[version.id],
            isInDictations: transcript.inDictations.contains(version.id), choice: memoryChoices[version.id] ?? .init(),
            isLast: transcript.thread.selectedPath().last?.id == version.id && preview == nil,
            isOn: memory.isOn, canOpen: openMemory != nil, canEdit: remember != nil)
    }

    func chooseMemoryKind(_ kind: AskMemoryCard.Kind, for version: AskVersion) {
        memoryChoices[version.id, default: .init()].kind = kind == .fact ? .fact : .preference
    }

    func performMemory(_ action: AskMemoryCard.Action, for version: AskVersion) async {
        guard let plan = memoryPlan(for: version), memoryChoices[version.id]?.isBusy != true else { return }
        let saved = transcript?.memories[version.id]
        switch action {
        case .notNow:
            memoryChoices[version.id, default: .init()].isDismissed = true
            // An offered card also stays closed after a restart.
            if let offer = rememberOffer(for: version) { try? await store.closeCard(id: offer.id, as: .declined) }
        case .edit:
            guard case .card(let card) = plan else { return }
            let kind = AskMemory.kind(of: card, memoryChoices[version.id] ?? .init())
            remember?(MemoryRequest(version, card.words, kind: kind))
        case .open: if let saved { openMemory?(saved.memoryID) }
        case .save:
            let words: Range<Int>
            var kind = MemoryKind.fact
            switch plan {
            case .save(let range): words = range
            case .card(let card):
                words = card.words
                kind = AskMemory.kind(of: card, memoryChoices[version.id] ?? .init())
            case .refuse: return
            }
            await changeMemory(of: version, failed: AskMemory.reason) { store in
                let saved = try await store.saveMemory(
                    AskMemory.words(words, in: version), kind: kind,
                    from: .asked(versionID: version.id, range: words), confirmed: true, at: .now)
                if case .alreadySaved = saved { return AskMemory.alreadySaved }
                return AskMemory.savedLine(kind)
            }
        case .undo:
            guard let undo = saved?.undo else { return }
            let replaced = memoryChoices[version.id]?.replaced
            await changeMemory(of: version) { store in
                // The sentence that Replace ended is true again.
                if let replaced, try await store.undoChangeSet(id: replaced, at: .now).state != .undone {
                    throw MemoryError.changed
                }
                memoryChoices[version.id]?.replaced = nil
                guard try await store.undoChangeSet(id: undo, at: .now).state == .undone else {
                    throw MemoryError.changed
                }
                return "Not in Memory."
            }
        case .turnOn: useMemory?()
        case .keepBoth:
            guard let saved else { return }
            await changeMemory(of: version) { store in
                try await store.answerReplace(id: saved.memoryID)
                memoryChoices[version.id]?.closest = nil
                return "Both kept."
            }
        case .replace:
            guard let saved, let old = memoryChoices[version.id]?.closest else { return }
            await changeMemory(of: version) { store in
                do {
                    memoryChoices[version.id]?.replaced = try await AskMemory.replace(
                        old, with: saved.memoryID, in: store)
                } catch let error as MemoryError {
                    // Changed elsewhere. Ask about it as it is now, unless nothing close is left.
                    let now = try await store.closestMemory(to: saved.memoryID)
                    memoryChoices[version.id]?.closest = now
                    guard now == nil else { throw error }
                    return "There is nothing to replace any more."
                }
                memoryChoices[version.id]?.closest = nil
                return "Replaced."
            }
        case .cancel: memoryChoices[version.id] = nil
        case .delete:
            guard case .refuse = plan else { return }
            guard memoryChoices[version.id]?.isDeleting == true else {
                // Busy until the question is complete.
                memoryChoices[version.id] = .init(isDeleting: true, isBusy: true)
                let also = await AskMemory.AlsoDeleted.read(in: store, isOffered: memory.isOffered) {
                    try await $0.memoryLoss(fromRefusedMessage: version.id)
                }
                memoryChoices[version.id]?.alsoDeleted = also
                memoryChoices[version.id]?.isBusy = false
                return
            }
            memoryChoices[version.id]?.isBusy = true
            guard await memoryChoices[version.id]?.alsoDeleted?.keepsUnticked() ?? true else {
                memoryChoices[version.id]?.problem = AskMemory.notKept
                memoryChoices[version.id]?.isBusy = false
                return
            }
            let isErased = await eraseMessage?(version.id) == true
            memoryChoices[version.id] = isErased ? nil : .init(problem: "Not deleted. Try again.")
        }
    }

    /// Whether the last message saved something close to an older memory (D3).
    private func findClosestMemory() async {
        guard let transcript, let last = transcript.thread.selectedPath().last, last.reply?.state.isFinal == true,
            let saved = transcript.memories[last.id], saved.undo != nil, !saved.hasAnsweredReplace,
            memoryChoices[last.id]?.asked != saved.memoryID
        else { return }
        memoryChoices[last.id, default: .init()].asked = saved.memoryID
        memoryChoices[last.id]?.closest = try? await store.closestMemory(to: saved.memoryID)
    }

    /// `failed` says why nothing changed. A memory that is saved already must not be called unsaved.
    private func changeMemory(
        of version: AskVersion, failed: (any Error) -> String = AskMemory.notChanged,
        _ change: (LocalStore) async throws -> String
    ) async {
        memoryChoices[version.id, default: .init()].isBusy = true
        defer { memoryChoices[version.id]?.isBusy = false }
        do {
            let done = try await change(store)
            memoryChoices[version.id]?.problem = nil
            announceCopy(done)
        } catch {
            memoryChoices[version.id]?.problem = failed(error)
        }
    }
}
