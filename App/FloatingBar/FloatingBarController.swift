import AppKit
import HaloPlatform
import HaloUI
import Observation
import QuartzCore
import SwiftUI

/// Maps `DictationState` onto the bar. HaloUI does not import HaloPlatform, so the cases live here.
enum FloatingBarStateMap {
    /// What the bar may draw (improve-notch-island D7, D8).
    enum Presentation: Equatable {
        /// The bar is the surface.
        case shows
        /// The notch island is the surface; the bar stays hidden.
        case yieldsToIsland
        /// Hide While Presenting, or Halo hidden: nothing.
        case hidden
        /// Presenting or hidden while Halo's status item is hidden behind the housing: only a capturing
        /// dictation's push-to-talk state (the live mark, no label, words or names), so the live microphone shows
        /// somewhere (O16).
        case captureOnly
    }

    /// `context` carries the facts a failure's notice needs (`NoticeMapping`).
    static func inputKind(
        _ state: DictationState, context: NoticeMapping.Context = NoticeMapping.Context(),
        presentation: Presentation = .shows
    ) -> FloatingBarInput.Kind {
        switch presentation {
        case .yieldsToIsland, .hidden:
            return .idle
        case .captureOnly:
            switch state {
            case .listening, .paused: return .listening(labeled: false)
            case .idle, .finalizing, .inserted, .failed: return .idle
            }
        case .shows:
            break
        }
        switch state {
        case .idle: return .idle
        case .listening(let mode, _): return .listening(labeled: mode != .pushToTalk)
        case .paused: return .paused
        case .finalizing: return .finalizing
        case .inserted: return .inserted
        case .failed(let failure): return .notice(NoticeMapping.notice(for: failure, context: context))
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

    /// The dictation an Open action selects: the last dictation (its session) or the newest recovered dictation.
    /// Nil for every other effect.
    static func openID(
        for effect: HaloNotice.Action.Effect, lastSession: UUID?, recoveredID: String?
    ) -> String? {
        switch effect {
        case .openLastDictation: lastSession.map(DictationHistory.key)
        case .openRecovered: recoveredID
        default: nil
        }
    }
}

/// Shows the floating bar for the live dictation controller. It never becomes key and never announces:
/// `DictationController` already speaks the state.
@MainActor final class FloatingBarController {
    /// How long a notice the bar shows on its own (the recovered notice) stays: L1's life (D16).
    static let noticeSeconds = Duration.seconds(NoticeCatalog.l1(count: 1).life)

    private let dictation: DictationController
    /// The facts a failure's notice needs, read when it appears (`NoticeMapping`).
    private let context: @MainActor () -> NoticeMapping.Context
    /// Runs a notice's action (`NoticeEffects`), with the dictation an Open selects.
    private let perform: @MainActor (HaloNotice, String?) -> Void
    /// A notice shown while dictation is idle (the recovered notice, D4), and the dictation its Open selects.
    private var ownNotice: (notice: HaloNotice, id: String?)?
    private var ownNoticeTask: Task<Void, Never>?
    private var model = FloatingBarModel.hidden
    private var hide = FloatingBarHide()
    private var panel: FloatingBarPanel?
    private var writingTask: Task<Void, Never>?
    nonisolated(unsafe) private var reduceMotionObserver: NSObjectProtocol?

    init(
        dictation: DictationController,
        context: @escaping @MainActor () -> NoticeMapping.Context = { NoticeMapping.Context() },
        perform: @escaping @MainActor (HaloNotice, String?) -> Void = { _, _ in }
    ) {
        self.dictation = dictation
        self.context = context
        self.perform = perform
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

    private(set) var presentation = FloatingBarStateMap.Presentation.shows

    func start() { observe() }

    /// Whether the island, not the bar, shows dictation now.
    var showsOnIsland: Bool { presentation == .yieldsToIsland }

    /// Shows the recovered notice once while dictation is idle, announced to VoiceOver (no dictation speaks for
    /// it); a dictation that starts replaces it (D4).
    func showRecovered(count: Int, newestID: String) {
        let notice = NoticeCatalog.l1(count: count)
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: notice.announce.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        ownNotice = (notice, newestID)
        ownNoticeTask?.cancel()
        ownNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.noticeSeconds)
            guard !Task.isCancelled else { return }
            self?.ownNotice = nil
            self?.sync()
        }
        sync()
    }

    func setPresentation(_ presentation: FloatingBarStateMap.Presentation) {
        guard self.presentation != presentation else { return }
        self.presentation = presentation
        sync()
    }

    private func observe() {
        withObservationTracking {
            _ = dictation.state
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        if presentation == .yieldsToIsland || presentation == .hidden {
            present(FloatingBarModel.hidden)
            return
        }
        let state = dictation.state
        if case .idle = state {} else { ownNotice = nil }
        let kind: FloatingBarInput.Kind =
            if let ownNotice, presentation == .shows { .notice(ownNotice.notice) } else {
                FloatingBarStateMap.inputKind(state, context: context(), presentation: presentation)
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
        let suppressed = hide.note(session: FloatingBarStateMap.sessionID(state))
        if suppressed {
            var hidden = FloatingBarModel.hidden
            hidden.reduceMotion = model.reduceMotion
            present(hidden)
        } else {
            present(model)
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
                open: { [weak self] in self?.runNoticeAction() })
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
            open: { [weak self] in self?.runNoticeAction() })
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

    /// The notice's action: an Open selects its dictation; every effect runs through `perform`.
    private func runNoticeAction() {
        guard case .notice(let notice) = model.kind, let effect = notice.action?.effect else { return }
        let id = FloatingBarStateMap.openID(
            for: effect, lastSession: dictation.lastTranscript?.sessionID, recoveredID: ownNotice?.id)
        ownNotice = nil
        perform(notice, id)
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
            open: { [weak self] in self?.runNoticeAction() })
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
        open: @escaping () -> Void
    ) {
        hosting = FirstMouseHostingView(
            rootView: FloatingBarView(model: .hidden, level: level, pause: pause, hide: hide, open: open))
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
        hide: @escaping () -> Void, open: @escaping () -> Void
    ) {
        hosting.rootView = FloatingBarView(model: model, level: level, pause: pause, hide: hide, open: open)
    }

    /// Puts the visible bar at the bottom center of the pointer's screen, the first time and whenever the
    /// state's size changes. A later loudness change does not move it.
    func place(model: FloatingBarModel) {
        let size = model.size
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
