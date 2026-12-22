import AppKit
import HaloCore
import HaloData
import HaloUI
import Observation
import SwiftUI

@MainActor @Observable final class QuickAskController {
    struct Display {
        let id: CGDirectDisplayID?
        let visibleFrame: CGRect

        init(id: CGDirectDisplayID?, visibleFrame: CGRect) {
            self.id = id
            self.visibleFrame = visibleFrame
        }

        init(screen: NSScreen) {
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            self.init(id: number?.uint32Value, visibleFrame: screen.visibleFrame)
        }
    }

    private(set) var chatID: String?
    /// The chat the panel let go of for a new one (the idle reset, New Chat), for the status item's Continue row.
    private var previousChat: (id: String, title: String)?
    private(set) var isPresented = false
    private var summons = 0
    var onboardingPlaceholder: String? {
        QuickAskDismissal.placeholder(summons: summons, hasChat: chatID != nil)
    }
    private var display: Display?
    private(set) var composerHeight: CGFloat = 0
    let panel = QuickAskPanel()
    let field = AskComposerFieldHandle()
    let session: AskSession
    let dictationKey: () -> String?
    private let currentDisplay: () -> Display?
    private let present: (QuickAskPanel) -> Void
    private let now: () -> ContinuousClock.Instant
    /// Settings › Ask › Start a new chat after (add-ask D12); read at each summon.
    private let idleTimeout: () -> AskSettingsView.IdleTimeout
    private let handoff: (String?, AskSession.Draft) -> Bool
    @ObservationIgnored private var hiddenAt: ContinuousClock.Instant?
    @ObservationIgnored private var idleSummon: Task<Void, Never>?
    @ObservationIgnored private var erasedWords: Task<Void, Never>?
    @ObservationIgnored private var localMouseMonitor: Any?
    @ObservationIgnored private var globalMouseMonitor: Any?
    @ObservationIgnored private var outsideClick = QuickAskDismissal()
    @ObservationIgnored private var offsets: [CGDirectDisplayID: CGPoint] = [:]
    @ObservationIgnored private var appliedOrigin: CGPoint?
    /// Citations in Quick Ask open the same popover as the main window (D18): Play through the Dictations player,
    /// Open in Halo through the app, which shows the dictation in the main window.
    @ObservationIgnored weak var dictations: DictationsModel?
    @ObservationIgnored var openDictation: ((String) -> Void)?
    @ObservationIgnored var openIndexedCitation: ((ItemKind, String, Int) -> Void)?
    @ObservationIgnored private var citationRouter: AskCitationRouter?

    func showCitation(
        _ record: AskSourceRecord, source: AskSourceInput, replyID: String?, anchor: NSView, chat: String,
        isReplyCurrent: @escaping @MainActor () -> Bool
    ) {
        guard isPresented, chatID == chat else { return }
        let router =
            citationRouter
            ?? AskCitationRouter(
                session: session, dictations: dictations,
                openIndexed: { [weak self] kind, replyID, number in
                    guard let self, let openIndexedCitation else { return }
                    hide()
                    openIndexedCitation(kind, replyID, number)
                },
                openDictation: { [weak self] id in
                    self?.hide()
                    self?.openDictation?(id)
                })
        citationRouter = router
        router.show(record, source: source, replyID: replyID, anchor: anchor) { [weak self] in
            self?.isPresented == true && self?.chatID == chat && isReplyCurrent()
        }
    }

    convenience init(
        session: AskSession, visibleFrame: @escaping () -> CGRect?, dictationKey: @escaping () -> String?,
        present: @escaping (QuickAskPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
        now: @escaping () -> ContinuousClock.Instant = { .now },
        idleTimeout: @escaping () -> AskSettingsView.IdleTimeout = { AskSettings.defaultIdleTimeout },
        openInHalo: @escaping (String?, AskSession.Draft) -> Bool
    ) {
        self.init(
            session: session, display: { visibleFrame().map { Display(id: nil, visibleFrame: $0) } },
            dictationKey: dictationKey, present: present, now: now, idleTimeout: idleTimeout, openInHalo: openInHalo)
    }

    init(
        session: AskSession, display: @escaping () -> Display?, dictationKey: @escaping () -> String?,
        present: @escaping (QuickAskPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
        now: @escaping () -> ContinuousClock.Instant = { .now },
        idleTimeout: @escaping () -> AskSettingsView.IdleTimeout = { AskSettings.defaultIdleTimeout },
        openInHalo: @escaping (String?, AskSession.Draft) -> Bool
    ) {
        self.session = session
        self.idleTimeout = idleTimeout
        currentDisplay = display
        self.dictationKey = dictationKey
        self.present = present
        self.now = now
        handoff = openInHalo
        panel.onOpenInHalo = { [weak self] in self?.openInHalo() }
        panel.onHide = { [weak self] in self?.hide() }
        panel.onNewChat = { [weak self] in self?.newChat() }
        panel.onStop = { [weak self] in self?.stopReply() ?? false }
        panel.onAttach = { [weak self] in
            guard let self, isPresented, panel.attachedSheet == nil else { return }
            Task { await self.session.attachFiles(in: self.panel) }
        }
        panel.copyAnswerAction = { [weak self] in
            guard let self, self.isPresented, let chatID = self.chatID else { return nil }
            return self.session.copyAnswerAction(in: self.panel, field: self.field, chatID: chatID)
        }
        let hosting = NSHostingView(rootView: QuickAskContent(controller: self, session: session))
        hosting.sizingOptions = []
        panel.contentView = hosting
        erasedWords = Task { [weak self, store = session.store] in
            await followErasedWords(in: store) { await self?.readPreviousTitle(in: store) }
        }
    }

    isolated deinit {
        erasedWords?.cancel()
        removeMouseMonitors()
    }

    /// The title may have been made from a message that was just erased (add-agent-memory D6).
    private func readPreviousTitle(in store: LocalStore) async {
        guard let id = previousChat?.id else { return }
        let title = try? await store.conversation(id: id)?.title
        guard previousChat?.id == id else { return }
        previousChat = title.map { (id, $0) }
    }

    func summon() {
        let decision = QuickAskDismissal.summon(
            isPresented: isPresented, isKey: panel.isKeyWindow, hasChat: chatID != nil,
            hiddenFor: hiddenAt.map { now() - $0 }, timeout: idleTimeout())
        if decision == .hide {
            hide()
            return
        }
        guard let display = currentDisplay(), !display.visibleFrame.isEmpty else { return }
        guard decision == .checkIdleReset, let chatID else {
            show(on: display, isSummon: true)
            return
        }
        idleSummon?.cancel()
        let session = self.session
        idleSummon = Task { [weak self] in
            let pending = await session.hasPendingReply(in: chatID)
            guard let self, !Task.isCancelled else { return }
            if QuickAskDismissal.startsFreshChat(
                pendingReply: pending, canMoveDraft: session.canMoveDraft, sheetOpen: panel.attachedSheet != nil)
            {
                // Keep the composer intact and detach only from the old conversation.
                previousChat = heldChat ?? previousChat
                self.chatID = nil
            }
            show(on: display, isSummon: true)
        }
    }

    private var heldChat: (id: String, title: String)? {
        guard let chatID, let thread = session.transcript?.thread, thread.id == chatID, !thread.title.isEmpty
        else { return nil }
        return (chatID, thread.title)
    }

    /// The status item's "Continue: {title}" row: the chat the hidden panel holds, or, while the composer is empty
    /// after the idle reset or New Chat, the chat before it (quick-ask spec).
    var continueChat: (id: String, title: String)? {
        guard chatID != nil else { return previousChat }
        return isPresented ? nil : heldChat
    }

    /// The chat, or every chat for nil, went to Trash or was erased: let go of it and keep the draft.
    func chatRemoved(_ id: String?) {
        if id == nil || previousChat?.id == id { previousChat = nil }
        guard let chatID, id == nil || chatID == id else { return }
        session.attachmentPreview.close()
        session.retireWebPresentation()
        self.chatID = nil
        applyFrame()
    }

    /// Notice Open always presents the requested chat; it never toggles the panel out of sight.
    func openChat(_ id: String) -> Bool {
        guard chatID == id || (panel.attachedSheet == nil && session.canMoveDraft),
            let display = currentDisplay(), !display.visibleFrame.isEmpty
        else { return false }
        if chatID != id {
            session.attachmentPreview.close()
            session.retainWeb(in: id)
            chatID = id
        }
        show(on: display, isSummon: false)
        return true
    }

    /// Shows a new chat with a voice command's question in the composer and the selected text attached as pasted text
    /// (add-voice-commands D12). Nothing is sent or stored: the person presses Send. False, with nothing changed, while
    /// the composer holds a draft or is busy, so no draft is ever overwritten. Never toggles the panel out of sight.
    func open(question: CommandController.Question) -> Bool {
        guard panel.attachedSheet == nil, session.canMoveDraft, session.draft.isEmpty, session.draftFiles.isEmpty,
            let display = currentDisplay(), !display.visibleFrame.isEmpty
        else { return false }
        if let selection = question.selection {
            guard let card = session.attachPastedText(selection) else { return false }
            if question.isOwnWriting {
                _ = session.editPastedText(id: card.id, text: selection, ownWriting: true)
            }
        }
        session.updateDraft(question.words)
        session.draftOrigins = question.origins
        if chatID != nil {
            session.attachmentPreview.close()
            session.retireWebPresentation()
            previousChat = heldChat ?? previousChat
            chatID = nil
        }
        show(on: display, isSummon: false)
        return true
    }

    private func show(on display: Display, isSummon: Bool) {
        idleSummon?.cancel()
        idleSummon = nil
        hiddenAt = nil
        rememberMovedOrigin()
        self.display = display
        appliedOrigin = nil
        if isSummon, !isPresented { summons += 1 }
        session.beginCopyPresentation()
        isPresented = true
        applyFrame()
        panel.contentView?.layoutSubtreeIfNeeded()
        present(panel)
        field.focus()
        installMouseMonitors()
        session.notices?.refreshVisibility()
        // VoiceOver follows focus into the non-activating panel and names it once.
        NSAccessibility.post(element: panel, notification: .focusedWindowChanged)
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: "Quick Ask", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// ⌘. in the panel: stops the reply writing in this chat, keeping its partial text.
    func stopReply() -> Bool {
        guard isPresented, let chatID, let versionID = session.stoppableVersion(in: chatID) else { return false }
        Task { await session.stopReply(in: chatID, versionID: versionID) }
        return true
    }

    func hide() {
        guard isPresented else { return }
        session.endCopyPresentation()
        rememberMovedOrigin()
        removeMouseMonitors()
        session.attachmentPreview.close()
        citationRouter?.close()
        session.retireWebPresentation()
        isPresented = false
        hiddenAt = now()
        panel.orderOut(nil)
    }

    private func installMouseMonitors() {
        guard localMouseMonitor == nil, globalMouseMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.observeMouse(event, global: true) }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.observeMouse(event, global: false) }
            return event
        }
    }

    private func removeMouseMonitors() {
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        localMouseMonitor = nil
        globalMouseMonitor = nil
        outsideClick.reset()
    }

    private func observeMouse(_ event: NSEvent, global: Bool) {
        guard isPresented, panel.isVisible else { return }
        let target = global ? nil : event.window
        let point = global ? event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation : event.locationInWindow
        let windows = [panel as NSWindow] + (panel.childWindows ?? [])
        let inside = windows.contains { window in
            window === target || (target == nil && window.isVisible && window.frame.contains(point))
        }
        let dictating = field.mountedFieldID.map { session.dictation?.composerFieldID == $0 } ?? false
        let press: QuickAskDismissal.Press
        switch event.type {
        case .leftMouseDown: press = .leftDown
        case .leftMouseUp: press = .leftUp
        case .rightMouseDown: press = .rightDown
        case .rightMouseUp: press = .rightUp
        default: return
        }
        // A press waits for its release so a Finder press can become a drag into the panel.
        if outsideClick.observe(press, inside: inside, dictating: dictating, sheetOpen: panel.attachedSheet != nil) {
            hide()
        }
    }

    func openInHalo() {
        guard isPresented, panel.attachedSheet == nil, session.canMoveDraft else { return }
        // Order out before activating the other host. Restore this panel if that host cannot accept the draft.
        hide()
        guard handoff(chatID, session.draftForHandoff) else {
            session.reportHandoffUnavailable()
            session.beginCopyPresentation()
            isPresented = true
            present(panel)
            field.focus()
            installMouseMonitors()
            return
        }
        if let chatID { session.notices?.movedToMain(chatID) }
        chatID = nil
        session.clearAfterHandoff()
    }

    func send(_ webReview: AskSession.WebReview? = nil) {
        let id = chatID
        Task {
            @MainActor func stillInComposer() -> Bool {
                isPresented && chatID == id && (webReview?.requiresVisibleSurface != true || webSurfaceIsCurrent)
            }
            guard stillInComposer() else { return }
            if let id {
                guard session.canSendFollowUp(in: id) else { return }
                await session.sendFollowUp(in: id, webReview: webReview, webRouteIsCurrent: stillInComposer)
            } else {
                await session.sendFirst(webReview: webReview, webRouteIsCurrent: stillInComposer) { id in
                    chatID = id
                    session.notices?.quickOpened(id)
                    applyFrame()
                }
            }
        }
    }

    var canNewChat: Bool { isPresented && panel.attachedSheet == nil && session.canMoveDraft }

    fileprivate var webSurfaceIsCurrent: Bool { isPresented && panel.isVisible && field.window === panel }

    func newChat() {
        guard canNewChat else { return }
        session.attachmentPreview.close()
        session.retireWebPresentation()
        previousChat = heldChat ?? previousChat
        chatID = nil
        applyFrame()
        field.focus()
    }

    func sendQueuedMessageNow(in id: String?, versionID: String? = nil) {
        guard let id else { return }
        Task {
            guard isPresented, chatID == id else { return }
            await session.sendQueuedMessageNow(in: id, versionID: versionID)
        }
    }

    func handleQueueRecovery(_ action: AskMessageAction, in id: String, versionID: String) {
        Task {
            guard isPresented, chatID == id else { return }
            await session.handleQueueRecovery(action, in: id, versionID: versionID)
        }
    }

    func undoQueuedRemoval(in id: String) {
        Task {
            guard isPresented, chatID == id else { return }
            await session.undoQueuedRemoval(in: id)
        }
    }

    func measureComposer(_ height: CGFloat) {
        guard height > 0, height != composerHeight else { return }
        composerHeight = height
        applyFrame()
    }

    private func applyFrame() {
        rememberMovedOrigin()
        guard let display else { return }
        let placement = QuickAskPlacement(visibleFrame: display.visibleFrame)
        let height = max(1, composerHeight) + (chatID == nil ? 0 : 340)
        let frame = placement.frame(
            height: height.rounded(.up), offset: display.id.flatMap { offsets[$0] },
            composerHeight: composerHeight.rounded(.up))
        appliedOrigin = frame.origin
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        appliedOrigin = panel.frame.origin
    }

    private func rememberMovedOrigin() {
        guard isPresented, let display, display.id != nil, let appliedOrigin, panel.frame.origin != appliedOrigin
        else { return }
        let destination = (panel.isVisible ? panel.screen.map { Display(screen: $0) } : nil) ?? display
        guard let id = destination.id else { return }
        let origin = panel.frame.origin
        offsets[id] = CGPoint(x: origin.x - destination.visibleFrame.minX, y: origin.y - destination.visibleFrame.minY)
        self.display = destination
    }
}

private struct QuickAskContent: View {
    /// One popover radius. The chat box is inset, so it does not share this curve.
    static let popoverRadius: CGFloat = 16

    // The controller owns the panel, which owns this view. Keep the reference weak.
    weak var controller: QuickAskController?
    let session: AskSession

    var body: some View {
        if let controller {
            let id = controller.chatID
            let appearance = AskAppearance.system
            VStack(spacing: 0) {
                if let id {
                    VStack(spacing: 0) {
                        header(
                            controller,
                            title: session.transcript.flatMap { $0.thread.id == id ? $0.thread.title : nil }
                                ?? "Quick Ask")
                        AskThreadSurface(
                            rows: session.transcript(in: id).map {
                                AskViewInputs.rows(
                                    $0, session: session, appearance: appearance, canChangeVersion: false,
                                    moveToTrash: nil,
                                    isShowingChat: { [weak controller] in
                                        controller?.isPresented == true && controller?.chatID == id
                                    }, isShowingWeb: { [weak controller] in controller?.webSurfaceIsCurrent == true },
                                    allowsFailedReplyRetry: true,
                                    showCitation: { [weak controller] record, source, replyID, anchor, isReplyCurrent in
                                        controller?.showCitation(
                                            record, source: source, replyID: replyID, anchor: anchor, chat: id,
                                            isReplyCurrent: isReplyCurrent)
                                    })
                                    + queuedRows(in: id, transcript: $0, appearance: appearance)
                            } ?? [], appearance: appearance, inset: 0, field: controller.field, revealedVersion: nil)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                // The scope keeps this closure while the panel shows it, and the controller owns the panel.
                AskObservationScope { [weak controller] in
                    if let controller {
                        AskSessionComposer(
                            session: session, field: controller.field, chatID: id, appearance: appearance,
                            dictationKey: controller.dictationKey(), host: .quickAsk, showsThreadDraft: true,
                            canSendInThread: id.map { session.canSendFollowUp(in: $0) } ?? false,
                            webSurfaceVisible: controller.isPresented,
                            placeholder: controller.onboardingPlaceholder,
                            escape: { [weak controller] in controller?.hide() },
                            openInHalo: { [weak controller] in controller?.openInHalo() },
                            undoQueuedRemoval: undoAction(in: id),
                            sendNow: { [weak controller] in controller?.sendQueuedMessageNow(in: id) },
                            send: { [weak controller] in controller?.send($0) }
                        )
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(HaloTokens.Spacing.lg)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak controller] height in
                    controller?.measureComposer(height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // The panel is `surface`, so Ask's cards on it are raised one fill step to `sunken`.
            .environment(\.askCardOnPanel, true)
            .background(HaloTokens.Color.surface.color)
            .clipShape(RoundedRectangle(cornerRadius: Self.popoverRadius, style: .continuous))
            .animation(nil, value: id)
            .transaction { $0.animation = nil }
            .task { await session.watchActivity() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) {
                [weak controller] event in
                if let controller, event.object as? NSWindow === controller.panel {
                    session.notices?.refreshVisibility()
                }
            }
            .task(id: id) {
                if let id { await session.watchChat(id) }
            }
        }
    }

    private func queuedRows(in id: String, transcript: AskSession.Transcript, appearance: AskAppearance)
        -> [AskThreadRow]
    {
        let refused = session.refusedFollowUp
        guard let queued = refused?.message ?? session.queuedMessage,
            transcript.thread.version(id: queued.version.id) == nil
        else {
            return []
        }
        let versionID = queued.version.id
        return [
            AskViewInputs.queuedRow(
                queued, appearance: appearance, refused: refused,
                canRetry: session.preview?.saveFailed != true
                    && refused?.canRetry(after: transcript.thread.selectedPath().last?.id) == true,
                canRestore: session.canRestoreRefusedFollowUp
            ) { [weak controller] action in
                switch action {
                case .sendNow: controller?.sendQueuedMessageNow(in: id, versionID: versionID)
                case .retrySend, .restoreDraft, .remove:
                    controller?.handleQueueRecovery(action, in: id, versionID: versionID)
                default: break
                }
            }
        ]
    }

    private func undoAction(in id: String?) -> (@MainActor () -> Void)? {
        guard let id, session.canUndoQueuedRemoval(in: id) else { return nil }
        return { [weak controller] in controller?.undoQueuedRemoval(in: id) }
    }

    private func header(_ controller: QuickAskController, title: String) -> some View {
        QuickAskHeader(
            title: title, canNewChat: controller.canNewChat, close: { [weak controller] in controller?.hide() },
            openInHalo: { [weak controller] in controller?.openInHalo() },
            newChat: { [weak controller] in controller?.newChat() })
    }
}
