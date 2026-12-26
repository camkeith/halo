import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import SwiftUI

/// The library route changes the surface behind the composer, not the composer's identity.
struct AskOwnerView: View {
    @Bindable var session: AskSession
    let library: LibraryWindowModel
    let dictations: DictationsModel?
    private var field: AskComposerFieldHandle { session.composerField }
    @State private var citationRouter: AskCitationRouter?
    @State private var composerHeight: CGFloat = 0
    @State private var landingFrame: CGRect = .zero
    @State private var starterResult: (inputs: StarterInputs, questions: [String])?
    @State private var recordsQuickAskShortcut = false
    @State private var shortcutRevision = 0

    private struct StarterInputs: Equatable {
        let dictations: [HaloUI.LibraryItem]
        let day: Date
        let calendar: Calendar

        var facts: AskStarters.Facts {
            let yesterday = calendar.date(byAdding: .day, value: -1, to: day)
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day)
            var counts = AskStarters.Facts()
            for item in dictations {
                if let yesterday, item.createdAt < day, calendar.isDate(item.createdAt, inSameDayAs: yesterday) {
                    counts.yesterdayDictations += 1
                } else if let noon, item.createdAt >= day, item.createdAt < noon {
                    counts.thisMorningDictations += 1
                }
            }
            return counts
        }
    }

    private struct ChatTarget: Equatable {
        let id: String
        let versionID: String?
    }

    private var chatID: String? {
        guard case .item(.chat, let id)? = library.state.path.last else { return nil }
        return id
    }

    var body: some View {
        Group {
            if library.state.path.last == .askChatList {
                AskAllChatsView(session: session, library: library, open: open)
            } else {
                conversation
            }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .toolbar {
            if library.state.canGoBack {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left") { library.state.back() }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("New Chat", systemImage: "square.and.pencil") {
                    Self.startNewChat(session: session, library: library)
                }
                .labelStyle(.iconOnly)
                .help("New Chat (⌥⌘N)")
                .disabled(!session.canMoveDraft)
            }
        }
    }

    static func startNewChat(session: AskSession, library: LibraryWindowModel) {
        guard session.canMoveDraft else { return }
        session.retireWebPresentation()
        library.state.select(.section(.ask))
        library.state.overlay = nil
        library.state.lens.query = ""
        session.requestComposerFocus()
    }

    static func acceptQuickAsk(
        _ chatID: String?, draft: AskSession.Draft, session: AskSession, library: LibraryWindowModel
    ) -> Bool {
        guard session.adoptDraft(draft) else { return false }
        startNewChat(session: session, library: library)
        if let chatID { library.state.open(.item(.chat, chatID)) }
        return true
    }

    private var conversation: some View {
        let appearance = AskAppearance.system
        let id = chatID
        let target = id.map { ChatTarget(id: $0, versionID: library.state.askSearchVersionID) }
        return GeometryReader { column in
            let width = min(
                HaloTokens.Layout.readingMeasure, max(0, column.size.width - 2 * HaloTokens.Layout.contentInset))
            ZStack(alignment: .top) {
                landing(appearance)
                    .allowsHitTesting(id == nil)
                    .accessibilityHidden(id != nil)
                if let id {
                    AskThreadSurface(
                        rows: session.transcript(in: id, revealing: target?.versionID)
                            .map { transcript in
                                AskViewInputs.rows(
                                    transcript, session: session, appearance: appearance,
                                    canChangeVersion: target?.versionID == nil,
                                    moveToTrash: { if chatID == id { library.moveChatToTrash(id) } },
                                    isShowingChat: {
                                        chatID == id && library.state.askSearchVersionID == transcript.requestedRevealID
                                    },
                                    isShowingWeb: { webSurfaceIsCurrent && field.window?.isVisible == true },
                                    branch: { library.branchChat(id, through: $0) },
                                    addEditFiles: { editID in
                                        Task {
                                            guard chatID == id, library.state.askSearchVersionID == nil,
                                                let window = field.window
                                            else { return }
                                            await session.attachEditFiles(editID, in: window)
                                        }
                                    },
                                    showCitation: { record, source, replyID, anchor, isReplyCurrent in
                                        showCitation(
                                            record, source: source, replyID: replyID, anchor: anchor, chat: id,
                                            isReplyCurrent: isReplyCurrent)
                                    }) + queuedRows(in: id, transcript: transcript, appearance: appearance)
                            } ?? [],
                        appearance: appearance, inset: composerHeight + HaloTokens.Layout.contentInset, field: field,
                        revealedVersion: target?.versionID)
                    // The thread scrolls under the docked composer; ground below the composer's middle keeps the
                    // gutter under it clear, so no row shows between the composer and the window's bottom edge.
                    let band = composerHeight / 2 + HaloTokens.Layout.contentInset
                    HaloTokens.Color.ground.color
                        .frame(width: width, height: band)
                        .position(x: column.size.width / 2, y: column.size.height - band / 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                AskObservationScope {
                    if let id, let version = target?.versionID {
                        HStack {
                            Text("Viewing a search result.")
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                            Spacer(minLength: 8)
                            Button("Open Current Chat") {
                                guard chatID == id, library.state.askSearchVersionID == version else { return }
                                library.state.openCurrentChat()
                                session.requestComposerFocus()
                            }
                            .buttonStyle(HaloButtonStyle(.secondary))
                        }
                        .padding(HaloTokens.Spacing.md)
                        .background(HaloTokens.Color.ground.color)
                    } else {
                        composer(appearance)
                    }
                }
                .frame(width: width)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { composerHeight = $0 }
                .position(
                    x: column.size.width / 2,
                    y: id == nil
                        ? landingFrame.minY + composerHeight / 2
                        : column.size.height - HaloTokens.Layout.contentInset - composerHeight / 2)
            }
            .coordinateSpace(.named("askColumn"))
        }
        .onChange(of: target) { closePreviews() }
        .onDisappear { closePreviews() }
        .task(id: target) {
            if let target {
                await session.watchChat(target.id, revealing: target.versionID)
            }
        }
        .task(id: id) { await session.watchHistory(in: id) }
        .task(id: id == nil ? library.chatsRevision : nil) {
            if id == nil { await session.refreshRecent() }
        }
    }

    func landingState(starters: [String]) -> AskLandingState {
        let snapshot = library.state.snapshot
        let shipped = AskSession.shippedKinds(library.state.registry)
        var kinds: Set<AskLandingState.Kind> = []
        if shipped.contains(.meetings), !snapshot.meetings.isEmpty { kinds.insert(.meetings) }
        if shipped.contains(.notes), !snapshot.notes.isEmpty { kinds.insert(.notes) }
        if shipped.contains(.dictations), !snapshot.dictations.isEmpty { kinds.insert(.dictations) }
        return AskLandingState(
            kinds: kinds, hasLibraryItems: !kinds.isEmpty, dictationKey: library.state.dictationKeyName,
            starters: starters, chats: session.recent.map(session.chatRow))
    }

    private func landing(_ appearance: AskAppearance) -> some View {
        let now = library.state.now
        let calendar = Calendar.current
        let dictations = library.state.snapshot.dictations
        let canSuggest = chatID == nil && !dictations.isEmpty && session.scope.kinds.contains(.dictations)
        let inputs =
            canSuggest
            ? StarterInputs(dictations: dictations, day: calendar.startOfDay(for: now), calendar: calendar) : nil
        let state = landingState(starters: starterResult?.inputs == inputs ? starterResult?.questions ?? [] : [])
        return AskLandingView(
            state: state, appearance: appearance, leaving: chatID != nil, shortcut: landingShortcut,
            fillStarter: { question in
                session.updateDraft(question)
                field.focus()
            }, openChat: open, showAll: { library.state.open(.askChatList) },
            composer: {
                Color.clear.frame(height: composerHeight)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("askColumn")) }) { landingFrame = $0 }
            }
        )
        .sheet(isPresented: $recordsQuickAskShortcut) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                Text("Record Shortcut…").haloTextStyle(HaloTokens.Typography.headline)
                ShortcutRecorder(.quickAsk, inApp: InAppShortcuts.chords(registry: library.state.registry)) {
                    shortcutRevision += 1
                }
                Button("Done") { recordsQuickAskShortcut = false }
                    .buttonStyle(HaloButtonStyle(.secondary))
            }
            .padding(HaloTokens.Layout.contentInset)
            .background(HaloTokens.Color.ground.color)
        }
        .task(id: inputs) {
            guard let inputs else {
                starterResult = nil
                return
            }
            let questions = await session.landingStarters(
                facts: inputs.facts, recentDictationIDs: inputs.dictations.prefix(5).map(\.id),
                now: now, calendar: calendar)
            if !Task.isCancelled { starterResult = (inputs, questions) }
        }
    }

    private var landingShortcut: AskLandingShortcut? {
        guard let shortcut = session.quickAskShortcut, !shortcut.state.seen, chatID == nil else { return nil }
        _ = shortcutRevision
        return AskLandingShortcut(
            key: SettingsInputs.shortcutText(.quickAsk, lookup: session.quickAskLookup),
            record: { recordsQuickAskShortcut = true },
            done: { checked in
                guard !shortcut.state.seen else { return }
                shortcut.rowSeen(checked: checked)
            })
    }

    private func composer(_ appearance: AskAppearance) -> some View {
        let id = chatID
        let undo: (@MainActor () -> Void)? = id.flatMap { chat in
            guard library.state.askSearchVersionID == nil, session.canUndoQueuedRemoval(in: chat) else { return nil }
            return {
                Task {
                    guard chatID == chat, library.state.askSearchVersionID == nil else { return }
                    await session.undoQueuedRemoval(in: chat)
                }
            }
        }
        return AskSessionComposer(
            session: session, field: field, chatID: id, appearance: appearance,
            dictationKey: library.state.dictationKeyName, showsThreadDraft: true,
            canSendInThread: id.map { session.canSendFollowUp(in: $0) && library.state.askSearchVersionID == nil }
                ?? false,
            webSurfaceVisible: webSurfaceIsCurrent,
            undoQueuedRemoval: undo, sendNow: { sendQueuedMessageNow(in: id) }, send: send
        )
        .task(id: session.composerFocusRequest) {
            await Task.yield()
            if !Task.isCancelled { field.focus() }
        }
    }

    private var webSurfaceIsCurrent: Bool {
        library.state.section == .ask && library.state.overlay == nil && !library.state.showsSearchResults
            && library.state.askSearchVersionID == nil
    }

    private func send(_ webReview: AskSession.WebReview?) {
        let id = chatID
        Task {
            @MainActor func stillInComposer() -> Bool {
                library.state.destination == .section(.ask) && chatID == id
                    && (id == nil ? library.state.path.isEmpty : library.state.askSearchVersionID == nil)
            }
            guard stillInComposer() else { return }
            let webRouteIsCurrent = { @MainActor in stillInComposer() && webSurfaceIsCurrent }
            if let id {
                await session.sendFollowUp(in: id, webReview: webReview, webRouteIsCurrent: webRouteIsCurrent)
            } else {
                await session.sendFirst(webReview: webReview, webRouteIsCurrent: webRouteIsCurrent) { id in
                    guard library.state.destination == .section(.ask), library.state.path.isEmpty else { return }
                    open(id)
                }
            }
        }
    }

    private func queuedRows(in id: String, transcript: AskSession.Transcript, appearance: AskAppearance)
        -> [AskThreadRow]
    {
        let refused = session.refusedFollowUp
        guard library.state.askSearchVersionID == nil, let queued = refused?.message ?? session.queuedMessage,
            transcript.thread.version(id: queued.version.id) == nil
        else { return [] }
        return [
            AskViewInputs.queuedRow(
                queued, appearance: appearance, refused: refused,
                canRetry: session.preview?.saveFailed != true
                    && refused?.canRetry(after: transcript.thread.selectedPath().last?.id) == true,
                canRestore: session.canRestoreRefusedFollowUp
            ) { action in
                switch action {
                case .sendNow: sendQueuedMessageNow(in: id, versionID: queued.version.id)
                case .retrySend, .restoreDraft, .remove:
                    Task {
                        guard chatID == id, library.state.askSearchVersionID == nil else { return }
                        await session.handleQueueRecovery(action, in: id, versionID: queued.version.id)
                    }
                default: break
                }
            }
        ]
    }

    private func sendQueuedMessageNow(in id: String?, versionID: String? = nil) {
        guard let id else { return }
        Task {
            guard library.state.destination == .section(.ask), chatID == id,
                library.state.askSearchVersionID == nil
            else { return }
            await session.sendQueuedMessageNow(in: id, versionID: versionID)
        }
    }

    private func showCitation(
        _ record: AskSourceRecord, source: AskSourceInput, replyID: String?, anchor: NSView, chat: String,
        isReplyCurrent: @escaping @MainActor () -> Bool
    ) {
        guard chatID == chat else { return }
        let reveal = library.state.askSearchVersionID
        let isCurrent: @MainActor () -> Bool = { [weak library] in
            guard let state = library?.state else { return false }
            return state.destination == .section(.ask) && state.path.last == .item(.chat, chat)
                && state.askSearchVersionID == reveal && isReplyCurrent()
        }
        let router =
            citationRouter
            ?? AskCitationRouter(
                session: session, dictations: dictations,
                openIndexed: { [weak library] kind, replyID, number in
                    library?.openIndexedCitation(kind: kind, replyID: replyID, number: number)
                },
                openDictation: { [weak library] id in
                    library?.showDictations(selecting: id)
                })
        citationRouter = router
        router.show(record, source: source, replyID: replyID, anchor: anchor, isCurrent: isCurrent)
    }

    private func closePreviews() {
        citationRouter?.close()
        session.attachmentPreview.close()
    }

    private func open(_ id: String) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { library.state.open(.item(.chat, id)) }
    }
}

/// Evaluates its content in its own body, so what the content reads (the composer's draft, which every keystroke
/// changes) invalidates only this view and not the thread rows built beside it.
struct AskObservationScope<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

private struct AskAllChatsView: View {
    let session: AskSession
    let library: LibraryWindowModel
    let open: (String) -> Void
    @State private var chats: [AskConversationRow] = []
    @State private var unavailable = false
    @State private var renaming: AskConversationRow?
    @State private var newTitle = ""
    @State private var revision = 0

    var body: some View {
        Group {
            if unavailable {
                EmptyStateView(title: "Chats are unavailable", sentence: "Try opening the list again.")
            } else {
                AskChatListView(
                    chats: chats.map(session.chatRow),
                    now: library.state.now, open: open,
                    rename: { id in
                        guard let row = chats.first(where: { $0.id == id }) else { return }
                        newTitle = row.title
                        renaming = row
                    },
                    moveToTrash: library.moveChatToTrash)
            }
        }
        .alert(
            "Rename Chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { row in
            TextField("Title", text: $newTitle)
            Button("Rename") {
                let title = newTitle
                Task {
                    if await session.renameChat(row.id, to: title) { revision += 1 }
                }
            }
            .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .task(id: "\(library.chatsRevision)-\(revision)") {
            do {
                let rows = try await session.allChats()
                guard !Task.isCancelled else { return }
                chats = rows
                unavailable = false
                // The question names the chat, and its title can have been erased.
                if let renaming, !rows.contains(where: { $0.id == renaming.id && $0.title == renaming.title }) {
                    self.renaming = nil
                }
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }
}

struct AskSessionComposer: View {
    let session: AskSession
    let field: AskComposerFieldHandle
    let chatID: String?
    let appearance: AskAppearance
    /// Nil while VoiceOver reserves the chosen Control and Option key.
    let dictationKey: String?
    var host: AskComposerState.Host = .main
    var showsThreadDraft = false
    var canSendInThread = false
    var webSurfaceVisible = true
    var placeholder: String?
    var escape: @MainActor () -> Void = {}
    var openInHalo: (@MainActor () -> Void)?
    var undoQueuedRemoval: (@MainActor () -> Void)?
    var sendNow: @MainActor () -> Void = {}
    let send: @MainActor (AskSession.WebReview?) -> Void
    @State private var webExpanded = false
    @State private var webQueryBytes: [UInt8] = []
    @State private var webReview: AskSession.WebReview?
    @State private var webInvalidQuery = false
    @State private var dropTargeted = false
    @State private var pasteEditor: AskSession.DraftFile?
    @State private var micRecovery: MicRecovery?
    @State private var micCheck: Task<Void, Never>?
    /// When this composer's dictation started, and the clock its capsule timer reads (joins after 5 s, D13).
    @State private var dictationStarted: Date?
    @State private var dictationClock = Date.now

    private enum MicRecovery {
        case permission, speechModel

        var popover: AskComposerState.MicPopover {
            switch self {
            case .permission: .init(text: "Halo needs microphone access to dictate.", actionTitle: "Open Settings")
            case .speechModel: .init(text: "Dictation needs a speech model.", actionTitle: "Open Models")
            }
        }
    }

    var body: some View {
        let scope = session.scope
        let modelID = session.modelID
        let model = ModelRegistry.languageModels.first { $0.id == modelID }?.displayName ?? "Search only"
        let stoppableVersion = session.stoppableVersion(in: chatID)
        let showsFiles = chatID == nil || showsThreadDraft
        var notice = composerNotice()
        if let retry = session.pasteRetryNotice {
            notice = .init(
                tone: .warning, text: [retry, notice?.text].compactMap { $0 }.joined(separator: " "),
                box: notice?.box, actionTitle: notice?.actionTitle)
        }
        return AskComposerView(
            text: Binding(get: { session.draft }, set: { session.updateDraft($0) }),
            origins: Binding(get: { session.draftOrigins }, set: { session.draftOrigins = $0 }),
            webQuery: Binding(
                get: { webQuery },
                set: { text in
                    session.discardWebReview()
                    webQueryBytes = Array(text.utf8)
                    webReview = nil
                    webInvalidQuery = false
                }),
            state: AskComposerState(
                host: host, placeholder: placeholder ?? scope.placeholder(short: false),
                shortPlaceholder: placeholder ?? scope.placeholder(short: true),
                notice: notice,
                cards: showsFiles ? session.draftFiles.map(AskViewInputs.draftCard) : [],
                lookIn: AskViewInputs.lookIn(scope),
                model: .init(
                    label: model, family: model, tooltip: model,
                    items: session.qualifiedModels.map {
                        .init(id: $0.id, title: $0.displayName, checked: $0.id == modelID)
                    }),
                sendSlot: stoppableVersion == nil ? .send : .stop,
                canSend: activeDictation == nil && pasteEditor == nil
                    && (chatID == nil ? session.canSend : canSendInThread),
                mic: micState,
                micTooltip: dictationKey.map { "Click or hold \($0) to dictate" } ?? "Click to dictate",
                micPopover: micRecovery?.popover,
                isDropTarget: showsFiles && session.canMoveDraft && dropTargeted,
                historyHint: session.historyHint,
                showsOpenInHalo: chatID == nil && openInHalo != nil,
                appearance: appearance,
                web: session.hasWebSearch || session.needsWebSetup
                    ? .init(
                        enabled: session.webEnabled, expanded: webExpanded && webSurfaceVisible,
                        review: webReview.map {
                            .init(
                                provider: $0.query.destination.provider, endpoint: $0.query.destination.endpoint,
                                query: $0.query.query)
                        },
                        canReview: canReviewWeb, invalidQuery: webInvalidQuery, offline: session.webOffline,
                        needsSetup: session.needsWebSetup) : nil),
            actions: AskComposerActions(
                returnPressed: {
                    if let (controller, id) = activeDictation {
                        controller.finishFromComposer(fieldID: id)
                    } else if pasteEditor == nil {
                        send(nil)
                    }
                },
                sendNow: { if pasteEditor == nil && activeDictation == nil { sendNow() } },
                send: { if activeDictation == nil { send(nil) } },
                stop: {
                    guard let chatID, let stoppableVersion else { return }
                    Task { await session.stopReply(in: chatID, versionID: stoppableVersion) }
                },
                escape: {
                    micCheck?.cancel()
                    if let (controller, id) = activeDictation {
                        controller.cancelFromComposer(fieldID: id)
                    } else if let saved = session.restoreHistoryDraft() {
                        field.replace(with: saved, caretAtStart: false)
                    } else {
                        escape()
                    }
                },
                history: { direction in
                    guard let recalled = session.recallHistory(older: direction == .up, in: chatID)
                    else { return false }
                    field.replace(with: recalled, caretAtStart: direction == .up)
                    return true
                },
                longPaste: { text in
                    guard showsFiles, pasteEditor == nil else { return }
                    pasteEditor = session.attachPastedText(text)
                },
                attach: {
                    guard showsFiles, let window = field.window else { return }
                    Task { await session.attachFiles(in: window) }
                },
                toggleLookIn: { id in
                    session.updateScope(id)
                    return AskViewInputs.lookIn(session.scope).menu
                },
                chooseModel: { session.chooseModel($0) },
                getModel: session.getModel,
                mic: toggleMic,
                micPopoverAction: {
                    let recovery = micRecovery
                    micRecovery = nil
                    switch recovery {
                    case .permission: session.openMicrophoneSettings()
                    case .speechModel: session.openSpeechModels()
                    case nil: break
                    }
                },
                dismissMicPopover: { micRecovery = nil },
                noticeAction: {
                    if let undoQueuedRemoval {
                        undoQueuedRemoval()
                    } else if session.canDeleteRefusedDictations {
                        Task { await session.deleteRefusedDictations() }
                    } else {
                        session.getModel()
                    }
                },
                tickNotice: { session.tickAlsoDeleted($0) },
                openInHalo: { openInHalo?() },
                dropTargeted: { dropTargeted = $0 },
                dropFiles: { showsFiles && session.acceptDroppedFiles($0) },
                card: AskCardActions(
                    preview: { id in
                        pasteEditor = session.draftFiles.first { $0.id == id && $0.file.draft.kind == "pasted" }
                    },
                    remove: { session.removeDraftFile(id: $0) },
                    anchoredPreview: { id, anchor in
                        let files = session.draftFiles.filter { $0.file.draft.kind != "pasted" }
                        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
                        session.attachmentPreview.show(files.map(AskViewInputs.draftPreview), at: index, from: anchor)
                    },
                    anchoredPreviewIDs: Set(session.draftFiles.filter { $0.file.draft.kind != "pasted" }.map(\.id))),
                toggleWebPanel: {
                    guard webSurfaceVisible else { return }
                    if session.needsWebSetup {
                        session.openWebSettings()
                    } else if webExpanded {
                        closeWebPanel()
                    } else {
                        webExpanded = true
                    }
                },
                toggleWeb: {
                    session.setWebEnabled(!session.webEnabled)
                    webQueryBytes = []
                    webReview = nil
                    webInvalidQuery = false
                    if !session.webEnabled { field.focus() }
                },
                reviewWeb: {
                    guard canReviewWeb else { return }
                    webReview = session.reviewWeb(webQuery, in: chatID)
                    webInvalidQuery = webReview == nil
                },
                submitWeb: {
                    guard canReviewWeb, let approval = webReview else { return }
                    resetWebPanel()
                    field.focus()
                    send(approval)
                },
                editWebQuery: {
                    session.discardWebReview()
                    webReview = nil
                },
                closeWebPanel: closeWebPanel),
            isLongPaste: { showsFiles && AskPaste.isLong($0) }, fieldHandle: field,
            micLevel: { session.dictation?.level ?? FloatingBarMotion.stoppedLevelDBFS }
        )
        .onDisappear {
            micCheck?.cancel()
            session.retireWebPresentation()
        }
        .onChange(of: activeDictation?.1, initial: true) {
            dictationStarted = activeDictation == nil ? nil : (dictationStarted ?? .now)
            dictationClock = .now
        }
        .task(id: dictationStarted) {
            while dictationStarted != nil, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                dictationClock = .now
            }
        }
        .onChange(of: session.webDraftRevision) {
            webReview = nil
            webInvalidQuery = false
        }
        .onChange(of: session.webConfigurationRevision) {
            resetWebPanel()
        }
        .onChange(of: chatID) {
            resetWebPanel()
            session.retainWeb(in: chatID)
        }
        .onChange(of: webSurfaceVisible) {
            if !webSurfaceVisible {
                resetWebPanel()
                session.retireWebPresentation()
            }
        }
        .sheet(
            item: $pasteEditor, onDismiss: { field.focus() },
            content: { card in
                if case .data(let bytes) = card.file.draft.content {
                    PastedTextEditor(
                        state: .init(
                            text: String(decoding: bytes, as: UTF8.self), ownWriting: card.file.reference.ownWriting),
                        actions: .init(
                            done: { text, ownWriting in
                                if session.editPastedText(id: card.id, text: text, ownWriting: ownWriting) {
                                    pasteEditor = nil
                                }
                            },
                            cancel: { pasteEditor = nil },
                            remove: {
                                session.removeDraftFile(id: card.id)
                                pasteEditor = nil
                            }))
                }
            })
    }

    private var canReviewWeb: Bool {
        webSurfaceVisible && activeDictation == nil && pasteEditor == nil
            && (chatID == nil || canSendInThread) && session.canReviewWeb(in: chatID)
    }

    // Swift string equality ignores canonical spelling differences. Keep the editor's original bytes.
    private var webQuery: String { String(decoding: webQueryBytes, as: UTF8.self) }

    private func closeWebPanel() {
        session.discardWebReview()
        resetWebPanel()
        field.focus()
    }

    private func resetWebPanel() {
        webExpanded = false
        webQueryBytes = []
        webReview = nil
        webInvalidQuery = false
    }

    private var activeDictation: (DictationController, UUID)? {
        guard let controller = session.dictation else { return nil }
        switch controller.state {
        case .listening, .paused, .finalizing:
            guard let id = field.mountedFieldID, controller.composerFieldID == id else { return nil }
            return (controller, id)
        case .idle, .inserted, .failed: return nil
        }
    }

    private var micState: AskComposerState.Mic {
        guard let (controller, _) = activeDictation else { return .idle }
        let kind: FloatingBarKind
        switch controller.state {
        case .listening: kind = .listening(labeled: false)
        case .paused: kind = .paused(labeled: false)
        case .finalizing: kind = .writing(labeled: false)
        case .idle, .inserted, .failed: return .idle
        }
        let model = FloatingBarModel(kind: kind, reduceMotion: appearance.reduceMotion)
        return .live(
            model, timer: Self.capsuleTimer(since: dictationStarted, now: dictationClock),
            value: model.accessibilityLabel)
    }

    /// The live capsule's elapsed time, shown once a dictation passes 5 s (composer spec 12.1).
    static func capsuleTimer(since start: Date?, now: Date) -> String? {
        guard let start else { return nil }
        let elapsed = Int(now.timeIntervalSince(start))
        return elapsed >= 5 ? TimerFormat.dictation(elapsed) : nil
    }

    private func toggleMic() {
        guard pasteEditor == nil, let controller = session.dictation else { return }
        if let (_, id) = activeDictation {
            field.focus()
            controller.finishFromComposer(fieldID: id)
        } else {
            guard micCheck == nil else { return }
            guard controller.hasMicrophoneAccess else {
                micRecovery = .permission
                return
            }
            micRecovery = nil
            field.focus()
            guard let id = field.dictationFieldID else { return }
            guard let checkSpeechStatus = session.checkSpeechStatus else {
                controller.startFromComposer(fieldID: id)
                return
            }
            micCheck = Task { @MainActor in
                defer { micCheck = nil }
                let status = await checkSpeechStatus()
                guard !Task.isCancelled, pasteEditor == nil, session.dictation === controller,
                    field.window?.isVisible == true, field.dictationFieldID == id, activeDictation == nil
                else { return }
                if !controller.hasMicrophoneAccess {
                    micRecovery = .permission
                } else if let status, !controller.canDictate(using: status) {
                    micRecovery = .speechModel
                } else {
                    controller.startFromComposer(fieldID: id)
                }
            }
        }
    }

    private func composerNotice() -> AskComposerState.Notice? {
        if undoQueuedRemoval != nil { return .init(text: "Queued message removed.", actionTitle: "Undo") }
        if let notice = session.notice {
            let also = session.alsoDeleted
            return .init(
                text: [notice, also?.line.text].compactMap { $0 }.joined(separator: " "), box: also?.box,
                actionTitle: session.canDeleteRefusedDictations ? "Delete" : nil)
        }
        guard host == .main, let recommendation = session.missingModelRecommendation else { return nil }
        return .init(
            text: "Ask can search now. Answers need a language model; \(recommendation) fits this Mac.",
            actionTitle: "Get Model…")
    }
}

struct AskThreadSurface: NSViewRepresentable {
    let rows: [AskThreadRow]
    let appearance: AskAppearance
    let inset: CGFloat
    let field: AskComposerFieldHandle
    let revealedVersion: String?

    func makeNSView(context: Context) -> AskThreadView { AskThreadView(frame: .zero) }

    func updateNSView(_ view: AskThreadView, context: Context) {
        view.setComposerInset(inset, field: field)
        view.update(rows: rows, appearance: appearance, revealing: revealedVersion)
    }
}
