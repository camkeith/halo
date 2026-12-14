import AppKit
import HaloPlatform
import HaloUI
import Observation
import QuartzCore
import SwiftUI

/// Maps `DictationState` onto the bar. HaloUI does not import HaloPlatform, so the cases live here.
enum FloatingBarStateMap {
    /// `saved` is whether a dictation is kept in Dictations now (add-dictation-history D13).
    static func inputKind(_ state: DictationState, saved: Bool = false) -> FloatingBarInput.Kind {
        switch state {
        case .idle:
            .idle
        case .listening(let mode, _):
            .listening(labeled: mode != .pushToTalk)
        case .paused:
            .paused
        case .finalizing:
            .finalizing
        case .inserted:
            .inserted
        case .failed(let failure):
            if let notice = notice(failure, saved: saved) { .failed(notice) } else { .idle }
        }
    }

    static func sessionID(_ state: DictationState) -> UUID? {
        switch state {
        case .listening(_, let id), .paused(_, let id), .finalizing(let id):
            id
        case .idle, .inserted, .failed:
            nil
        }
    }

    static func notice(_ failure: DictationFailure, saved: Bool = false) -> FloatingBarNotice? {
        switch failure {
        case .copiedInstead(.noTextField, _):
            .noTextField(saved: saved)
        case .copiedInstead(_, let appName):
            .copiedInstead(appName: appName)
        case .notInserted(.focusChanged, _):
            .focusChanged
        case .notInserted(.pausedTooLong, _):
            .pausedTooLong
        case .notInserted(.interrupted, _):
            .interrupted
        case .notInserted(.secureField, _):
            .secureField
        case .notInserted(.pasteboardRejected, _):
            .pasteboardRejected
        case .microphoneUnavailable:
            .microphoneUnavailable
        case .noSpeechEngine:
            .noSpeechEngine
        case .transcriptionFailed:
            .transcriptionFailed
        case .nothingHeard:
            nil
        }
    }

    /// The dictation a notice's Open selects: the session of a saved no-field dictation (its last transcript), or the
    /// newest recovered dictation. Nil when the notice has no Open.
    static func openID(for notice: FloatingBarNotice, lastSession: UUID?, recoveredID: String?) -> String? {
        switch notice {
        case .noTextField(saved: true): lastSession.map(DictationHistory.key)
        case .recovered: recoveredID
        default: nil
        }
    }
}

/// Shows the floating bar for the live dictation controller. It never becomes key and never announces:
/// `DictationController` already speaks the state.
@MainActor final class FloatingBarController {
    /// How long a notice the bar shows on its own (the recovered notice) stays, as the island's notices do.
    static let noticeSeconds = Duration.seconds(4)
    /// A confirmation waits longer, so there is time to read it and choose Add.
    static let confirmSeconds = Duration.seconds(8)

    /// A notice shown while no dictation runs: its words, the dictation its Open selects, and its Undo or Add.
    private struct OwnNotice {
        var notice: FloatingBarNotice
        var id: String?
        var action: (@MainActor () -> Void)?
    }

    private let dictation: DictationController
    /// Whether a dictation is kept in Dictations now (add-dictation-history D13).
    private let keepsDictations: @MainActor () -> Bool
    /// Opens the main window on Dictations, selecting the given dictation.
    private let openDictations: @MainActor (String?) -> Void
    /// The recorded pause chord as macOS writes it, for the Pause tag; nil when none is recorded.
    private let pauseShortcut: @MainActor () -> String?
    /// A notice shown while dictation is idle or has just inserted (the recovered notice, D4; learning and Teach
    /// Halo, add-personalization D17). A dictation that starts replaces it.
    private var ownNotice: OwnNotice?
    /// A learning notice asked for during a dictation, shown when it ends (add-personalization D12).
    private var pendingNotice: OwnNotice?
    private var ownNoticeTask: Task<Void, Never>?
    private var model = FloatingBarModel.hidden
    private var hide = FloatingBarHide()
    private var panel: FloatingBarPanel?
    private var writingTask: Task<Void, Never>?
    /// Syncs once when a running timer reaches an hour, so the bar widens for h:mm:ss.
    private var hourTask: Task<Void, Never>?
    nonisolated(unsafe) private var reduceMotionObserver: NSObjectProtocol?

    init(
        dictation: DictationController, keepsDictations: @escaping @MainActor () -> Bool = { false },
        openDictations: @escaping @MainActor (String?) -> Void = { _ in },
        pauseShortcut: @escaping @MainActor () -> String? = { nil }
    ) {
        self.dictation = dictation
        self.keepsDictations = keepsDictations
        self.openDictations = openDictations
        self.pauseShortcut = pauseShortcut
        reduceMotionObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: NSWorkspace.shared, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
    }

    deinit {
        if let reduceMotionObserver {
            NotificationCenter.default.removeObserver(reduceMotionObserver)
        }
    }

    /// When the notch island is the active surface, the bar stays hidden (v1 meetings still use the bar).
    private var yieldsToIsland = false

    func start() { observe() }

    /// Whether the island, not the bar, shows dictation now.
    var showsOnIsland: Bool { yieldsToIsland }

    /// Shows the recovered notice once while dictation is idle, announced to VoiceOver (no dictation speaks for
    /// it); a dictation that starts replaces it (D4).
    func showRecovered(count: Int, newestID: String) {
        guard Self.quiet(dictation.state) else { return }
        ownNotice = nil
        pendingNotice = OwnNotice(notice: .recovered(count: count), id: newestID)
        sync()
    }

    /// Shows a learning or Teach Halo notice now, or after the dictation that is running ends (add-personalization
    /// D12, D17); its action button runs `action`.
    func showPersonal(_ notice: PersonalNotice) {
        pendingNotice = OwnNotice(notice: notice.notice, action: notice.action)
        sync()
    }

    /// Whether the bar may show its own notice: no dictation is running or failing.
    private static func quiet(_ state: DictationState) -> Bool {
        switch state {
        case .idle, .inserted: true
        case .listening, .paused, .finalizing, .failed: false
        }
    }

    /// Moves a waiting notice onto the bar, announced to VoiceOver as displayed (no dictation speaks for it), for
    /// its lifetime.
    private func presentPending() {
        guard let pending = pendingNotice else { return }
        pendingNotice = nil
        ownNotice = pending
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: pending.notice.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let lifetime = pending.notice.cancelTitle == nil ? Self.noticeSeconds : Self.confirmSeconds
        ownNoticeTask?.cancel()
        ownNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            self?.ownNotice = nil
            self?.sync()
        }
    }

    func setYieldsToIsland(_ yields: Bool) {
        guard yieldsToIsland != yields else { return }
        yieldsToIsland = yields
        sync()
    }

    private func observe() {
        withObservationTracking {
            _ = dictation.state
            _ = dictation.hideState
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        if yieldsToIsland {
            present(FloatingBarModel.hidden)
            return
        }
        let state = dictation.state
        if Self.quiet(state) { presentPending() } else { ownNotice = nil }
        // Hide Halo hides dictation on the bar as on the island, until Show Halo; a learning or Teach Halo notice the
        // user asked for still shows.
        if dictation.hideState != .shown, ownNotice == nil {
            var hidden = FloatingBarModel.hidden
            hidden.reduceMotion = model.reduceMotion
            present(hidden)
            return
        }
        let kind: FloatingBarInput.Kind =
            if let ownNotice { .failed(ownNotice.notice) } else {
                FloatingBarStateMap.inputKind(state, saved: keepsDictations())
            }
        let input = FloatingBarInput(
            kind: kind,
            levelDBFS: dictation.level,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            at: Date())
        if let snapshot = listeningSnapshot(before: input) {
            model = FloatingBarReducer.step(model, snapshot)
        }
        model = FloatingBarReducer.step(model, input)
        if case .finalizing = state {
            scheduleWritingCheck()
        } else {
            writingTask?.cancel()
            writingTask = nil
        }
        scheduleHourCheck()
        let suppressed = hide.note(session: FloatingBarStateMap.sessionID(state))
        if suppressed {
            var hidden = FloatingBarModel.hidden
            hidden.reduceMotion = model.reduceMotion
            present(hidden)
        } else {
            present(model)
        }
    }

    private func scheduleHourCheck() {
        hourTask?.cancel()
        hourTask = nil
        guard case .listening = model.kind, model.frozenElapsed == nil else { return }
        let remaining = FloatingBarFrame.hour - model.elapsed(at: Date())
        guard remaining > 0 else { return }
        hourTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining + 0.05))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.sync() }
        }
    }

    private func scheduleWritingCheck() {
        guard writingTask == nil else { return }
        writingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.sync() }
        }
    }

    private func present(_ model: FloatingBarModel) {
        guard model.kind != .hidden else {
            panel?.update(
                model: model,
                level: { [weak self] in self?.dictation.level ?? FloatingBarMotion.loudnessFloorDBFS },
                pause: { [weak self] in self?.dictation.togglePause() },
                hide: { [weak self] in self?.hideCurrent() },
                open: { [weak self] in self?.openFromNotice() }, cancel: { [weak self] in self?.cancelNotice() },
                pauseShortcut: pauseShortcut())
            panel?.dismiss(reduceMotion: model.reduceMotion)
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.update(
            model: model,
            level: { [weak self] in self?.dictation.level ?? FloatingBarMotion.loudnessFloorDBFS },
            pause: { [weak self] in self?.dictation.togglePause() },
            hide: { [weak self] in self?.hideCurrent() },
            open: { [weak self] in self?.openFromNotice() }, cancel: { [weak self] in self?.cancelNotice() },
            pauseShortcut: pauseShortcut())
        panel.place(model: model)
        if !panel.isVisible || panel.isDismissing {
            panel.present(reduceMotion: model.reduceMotion)
        }
    }

    /// The writing hold freezes `model.fill`. Record the live level on the first finalizing sample,
    /// while capture is still in its tail. The stopped floor is not a fill.
    private func listeningSnapshot(before input: FloatingBarInput) -> FloatingBarInput? {
        guard case .finalizing = input.kind, model.finalizingSince == nil else { return nil }
        guard case .listening(let labeled) = model.kind else { return nil }
        guard input.levelDBFS.isFinite, input.levelDBFS > FloatingBarMotion.stoppedLevelDBFS else { return nil }
        return FloatingBarInput(
            kind: .listening(labeled: labeled), levelDBFS: input.levelDBFS, reduceMotion: input.reduceMotion,
            at: input.at)
    }

    /// The notice's action: a learning notice's Undo or a confirmation's Add, otherwise Open, the main window on
    /// Dictations with its dictation selected.
    private func openFromNotice() {
        guard case .notice(let notice) = model.kind else { return }
        if let own = ownNotice, own.notice == notice, let action = own.action {
            ownNotice = nil
            action()
            sync()
            return
        }
        let id = FloatingBarStateMap.openID(
            for: notice, lastSession: dictation.lastTranscript?.sessionID, recoveredID: ownNotice?.id)
        ownNotice = nil
        openDictations(id)
        sync()
    }

    /// A confirmation's Cancel: the notice closes and nothing is stored.
    private func cancelNotice() {
        ownNotice = nil
        sync()
    }

    private func hideCurrent() {
        hide.hide(session: FloatingBarStateMap.sessionID(dictation.state))
        var hidden = FloatingBarModel.hidden
        hidden.reduceMotion = model.reduceMotion
        present(hidden)
    }

    private func makePanel() -> FloatingBarPanel {
        FloatingBarPanel(
            level: { [weak self] in self?.dictation.level ?? FloatingBarMotion.loudnessFloorDBFS },
            pause: { [weak self] in self?.dictation.togglePause() },
            hide: { [weak self] in self?.hideCurrent() },
            open: { [weak self] in self?.openFromNotice() }, cancel: { [weak self] in self?.cancelNotice() })
    }
}

/// The non-activating panel. Clicks on its buttons work; it does not take key focus from the app being dictated into.
@MainActor final class FloatingBarPanel: NSPanel {
    private let hosting: FirstMouseHostingView<FloatingBarView>
    private var placedSize: CGSize = .zero
    /// Bumped by present and dismiss. The fade completion orders out only when it is still current.
    private var presentation = 0
    fileprivate var isDismissing = false
    private var fadeFrom: CGFloat = 1
    private var fadeTo: CGFloat = 1
    private var fadeStartedAt: CFTimeInterval = 0
    private var fadeDuration: CFTimeInterval = 0

    init(
        level: @escaping @MainActor () -> Double, pause: @escaping () -> Void, hide: @escaping () -> Void,
        open: @escaping () -> Void, cancel: @escaping () -> Void
    ) {
        hosting = FirstMouseHostingView(
            rootView: FloatingBarView(
                model: .hidden, level: level, pause: pause, hide: hide, open: open, cancel: cancel))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 68),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        self.level = .statusBar
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = hosting
    }

    func update(
        model: FloatingBarModel, level: @escaping @MainActor () -> Double, pause: @escaping () -> Void,
        hide: @escaping () -> Void, open: @escaping () -> Void, cancel: @escaping () -> Void,
        pauseShortcut: String? = nil
    ) {
        hosting.rootView = FloatingBarView(
            model: model, level: level, pause: pause, hide: hide, open: open, cancel: cancel,
            pauseShortcut: pauseShortcut)
    }

    /// Puts the visible bar at the bottom center of the pointer's screen, the first time and whenever the
    /// state's size changes. A later loudness change does not move it.
    func place(model: FloatingBarModel) {
        let size = model.size(at: Date())
        guard size != placedSize || !isVisible else { return }
        placedSize = size
        let bar = FloatingBarFrame.frame(usable: usableFrame(), size: size, avoiding: nil)
        let frame = FloatingBarFrame.panelFrame(around: bar)
        setFrame(frame, display: true)
    }

    func present(reduceMotion: Bool) {
        let fromHidden = !isVisible
        isDismissing = false
        presentation += 1
        let frame = self.frame
        if fromHidden {
            var start = frame
            if !reduceMotion { start.origin.y -= 2 }
            fadeFrom = 0
            fadeTo = 0
            fadeDuration = 0
            alphaValue = 0
            setFrame(start, display: true)
            orderFrontRegardless()
        } else {
            orderFrontRegardless()
        }
        let duration = reduceMotion ? FloatingBarMotion.reduceMotion : HaloTokens.Motion.quick
        animateAlpha(to: 1, duration: duration, frame: fromHidden ? frame : nil)
    }

    func dismiss(reduceMotion: Bool) {
        guard isVisible else { return }
        isDismissing = true
        presentation += 1
        let token = presentation
        placedSize = .zero
        let duration = reduceMotion ? FloatingBarMotion.reduceMotion : HaloTokens.Motion.land
        animateAlpha(
            to: 0, duration: duration,
            completion: { [weak self] in
                Task { @MainActor in
                    guard let self, self.presentation == token else { return }
                    self.isDismissing = false
                    self.orderOut(nil)
                }
            })
    }

    /// The visible alpha, including a fade that has not finished. The window's model value is already the target.
    private var presentedAlpha: CGFloat {
        guard fadeDuration > 0 else { return alphaValue }
        let t = min(1, max(0, (CACurrentMediaTime() - fadeStartedAt) / fadeDuration))
        let remaining = 1 - t
        let eased = 1 - remaining * remaining * remaining
        return fadeFrom + (fadeTo - fadeFrom) * eased
    }

    private func animateAlpha(
        to target: CGFloat, duration: TimeInterval, frame: NSRect? = nil,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let from = presentedAlpha
        fadeFrom = from
        fadeTo = target
        fadeStartedAt = CACurrentMediaTime()
        fadeDuration = duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        alphaValue = from
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = target
            if let frame {
                animator().setFrame(frame, display: true)
            }
        } completionHandler: {
            completion?()
        }
    }

    private func usableFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return CGRect(x: 0, y: 80, width: 800, height: 600) }
        var usable = screen.visibleFrame
        let topLimit = screen.frame.maxY - screen.safeAreaInsets.top
        if usable.maxY > topLimit {
            let cut = usable.maxY - topLimit
            usable.size.height -= cut
        }
        return usable
    }
}

/// The panel never becomes key on its own, so Pause and Hide take the first click.
/// The shadow margin is not part of the bar: a click there goes to the app underneath.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let bar = bounds.insetBy(dx: FloatingBarFrame.shadowMargin, dy: FloatingBarFrame.shadowMargin)
        guard bar.contains(local) else { return nil }
        return super.hitTest(point)
    }
}
