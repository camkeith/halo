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
        /// Halo hidden by the user: show only an admitted blocker or hide confirmation, or the O16 live mark.
        case hidden(captureIndicator: Bool)
        /// Hide While Presenting: order out at once, without a farewell frame.
        case presenting
        /// The screen is locked or asleep: order out at once, without a fade or input.
        case screenUnavailable
        /// Presenting with Halo's status item hidden: only the live mark, no notices, labels, words or names (O16).
        case captureOnly

        var showsCaptureIndicator: Bool {
            self == .captureOnly || self == .hidden(captureIndicator: true)
        }

        func allowsNotice(_ notice: HaloNotice) -> Bool {
            switch self {
            case .shows: true
            case .hidden: notice.tier == .p0 || notice.row == .c1
            case .yieldsToIsland, .presenting, .screenUnavailable, .captureOnly: false
            }
        }

        var isUserHidden: Bool {
            if case .hidden = self { return true }
            return false
        }
    }

    /// The bar's kind for a dictation state. A failure draws nothing here: its notice comes from `NoticeCenter`
    /// (improve-notch-island D16).
    static func inputKind(_ state: DictationState, presentation: Presentation = .shows) -> FloatingBarInput.Kind {
        switch presentation {
        case .yieldsToIsland, .hidden(captureIndicator: false), .presenting, .screenUnavailable:
            return .idle
        case .captureOnly, .hidden(captureIndicator: true):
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
        case .failed: return .idle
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

    static func input(
        _ state: DictationState, presentation: Presentation, notice: HaloNotice? = nil,
        levelDBFS: Double, reduceMotion: Bool, at: Date, language: ShownLanguage? = nil
    ) -> FloatingBarInput {
        if let notice, presentation.allowsNotice(notice) {
            return FloatingBarInput(kind: .notice(notice), levelDBFS: levelDBFS, reduceMotion: reduceMotion, at: at)
        }
        return FloatingBarInput(
            kind: inputKind(state, presentation: presentation), levelDBFS: levelDBFS,
            reduceMotion: reduceMotion, at: at, markOnly: presentation.showsCaptureIndicator, language: language)
    }
}

/// Shows the floating bar for the live dictation controller. It never becomes key and never announces:
/// `DictationController` speaks the state, `NoticeCenter` the notices and `MeetingAnnouncer` the meetings. It also
/// shows meetings (add-meeting-capture D15): a dictation shows its own states, and meeting mode returns when it is
/// idle again.
@MainActor final class FloatingBarController {
    private let dictation: DictationController
    private let displays: () -> [FloatingBarPanel.Display]
    private let pointer: () -> CGPoint
    /// The recorded pause chord ("⌃⇧Space"), named in the Pause tag; nil when none is recorded.
    private let pauseShortcut: @MainActor () -> String?
    /// Seconds on a monotonic clock, for the hold after Pause and Resume swap.
    private let now: @MainActor () -> TimeInterval
    /// Whether the meeting the bar last drew was paused, and when that last changed: a click in the 300 ms after
    /// Pause turned into Resume (or back) was aimed at the old button (add-notch-meetings D8).
    private var drawnMeetingPaused: Bool?
    private var meetingPauseSwappedAt: TimeInterval?
    /// The notices' owner: it hands the bar the notice posted for it and runs its action (D16).
    private let notices: NoticeCenter
    /// The presentation `NoticeCenter` shows on the bar, nil when none.
    private var notice: NoticeQueue.Shown?
    private var captureSession: UUID?
    /// Meeting mode; empty until `attach(meetings:)`.
    private let meetings = FloatingBarMeetingFeed()
    private var captureDisplay: UInt32?
    private var meetingPosition: (id: String, display: UInt32, origin: CGPoint)?
    private var noticeDisplay: UInt32?
    private var model = FloatingBarModel.hidden
    #if DEBUG
        var renderedModel: FloatingBarModel { model }
    #endif
    private var hide = FloatingBarHide()
    private var panel: FloatingBarPanel?
    private var writingTask: Task<Void, Never>?
    private var gettingReadyTask: Task<Void, Never>?
    /// Syncs once when a running timer reaches an hour, so the bar widens for h:mm:ss.
    private var hourTask: Task<Void, Never>?
    nonisolated(unsafe) private var reduceMotionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var displayObserver: NSObjectProtocol?
    /// Whether the speech model is being prepared again after a macOS update (add-model-self-test D16); the app
    /// binds it to the model checks.
    var gettingReady: @MainActor () -> Bool = { false }

    init(
        dictation: DictationController, notices: NoticeCenter,
        displays: @escaping () -> [FloatingBarPanel.Display] = { FloatingBarPanel.Display.live() },
        pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation },
        pauseShortcut: @escaping @MainActor () -> String? = { nil },
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.now = now
        self.dictation = dictation
        self.notices = notices
        self.displays = displays
        self.pointer = pointer
        self.pauseShortcut = pauseShortcut
        reduceMotionObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: NSWorkspace.shared, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPlacement() }
        }
    }

    deinit {
        if let reduceMotionObserver {
            NotificationCenter.default.removeObserver(reduceMotionObserver)
        }
        if let displayObserver {
            NotificationCenter.default.removeObserver(displayObserver)
        }
    }

    /// Runs after every change of what the bar shows and where, for the live captions card beside it
    /// (add-notch-meetings D13).
    var onSync: (@MainActor () -> Void)?
    /// The bar's own frame (without its shadow's margin) and its display's usable frame; nil while no bar is on screen.
    var shownFrame: (bar: CGRect, usable: CGRect)? {
        guard let panel, panel.isVisible, !panel.isDismissing else { return nil }
        return (panel.barFrame, usableFrame(forNotice: model.notice != nil))
    }

    private(set) var presentation = FloatingBarStateMap.Presentation.shows
    /// The notch draws an open meeting, so the bar leaves meeting mode out (add-notch-meetings D6).
    private(set) var meetingOnNotch = false

    func start() { observe() }

    /// The meeting coordinator exists once the library opens; from then on the bar shows meetings.
    func attach(meetings coordinator: MeetingCoordinator) {
        meetings.onChange = { [weak self] in self?.sync() }
        meetings.attach(coordinator)
        sync()
    }

    /// Whether the island, not the bar, shows dictation now.
    var showsOnIsland: Bool { presentation == .yieldsToIsland }

    func setPresentation(_ presentation: FloatingBarStateMap.Presentation, meetingOnNotch: Bool) {
        guard self.presentation != presentation || self.meetingOnNotch != meetingOnNotch else { return }
        self.presentation = presentation
        self.meetingOnNotch = meetingOnNotch
        if presentation.showsCaptureIndicator {
            // Retire the previous frame before installing the mark-only view.
            panel?.orderOutImmediately()
        }
        sync()
    }

    private func observe() {
        withObservationTracking {
            _ = dictation.state
            _ = dictation.presenter
            _ = dictation.isCommand
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        defer { onSync?() }
        if meetingPosition?.id != meetings.coordinator?.currentMeetingID { meetingPosition = nil }
        // A dictation into Halo's own Ask composer draws in the composer's capsule, never on the bar (add-ask D13).
        let state = dictation.presenter == .system ? dictation.state : .idle
        switch state {
        case .inserted:
            break  // Ready is the final frame of the same capture.
        default:
            let session = FloatingBarStateMap.sessionID(state)
            if captureSession != session {
                captureSession = session
                captureDisplay = nil
            }
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if presentation != .screenUnavailable {
            // A meeting shows on the bar only when the notch does not draw it (add-notch-meetings D6); a user hide does
            // not hide a live meeting (DESIGN.md Hidden), and presenting hides both (the choice reads the hide state).
            // The call offer is a toast on either surface (add-notch-meetings D10).
            switch meetings.choice(
                dictationIdle: state == .idle, hideState: dictation.hideState, onNotch: meetingOnNotch)
            {
            case .meeting(let meeting):
                cancelWritingChecks()
                hourTask?.cancel()
                hourTask = nil
                model = FloatingBarReducer.meeting(model, meeting, reduceMotion: reduceMotion)
                noteMeetingPauseSwap()
                present(model)
                return
            case .hidden:
                drawnMeetingPaused = nil
                hideImmediately()
                return
            case .dictation:
                break
            }
        }
        drawnMeetingPaused = nil
        if presentation == .screenUnavailable || presentation == .presenting || presentation == .yieldsToIsland {
            hideImmediately()
            return
        }
        var input = FloatingBarStateMap.input(
            state, presentation: presentation, notice: notice?.notice,
            levelDBFS: dictation.level,
            reduceMotion: reduceMotion,
            at: Date(),
            language: dictation.announcer.language.map { ShownLanguage($0) })
        input.command = dictation.isCommand
        if case .finalizing = input.kind { input.gettingReady = gettingReady() }
        if input.markOnly, input.kind == .idle {
            hideImmediately()
            return
        }
        if let snapshot = listeningSnapshot(before: input) {
            model = FloatingBarReducer.step(model, snapshot)
        }
        let noteBefore = model.writingNote
        model = FloatingBarReducer.step(model, input)
        if let note = model.writingNote, noteBefore == nil { notices.announce(note.text) }
        if case .finalizing = input.kind {
            scheduleWritingCheck()
            if input.gettingReady { scheduleGettingReadyCheck() }
        } else {
            cancelWritingChecks()
        }
        scheduleHourCheck()
        let suppressed = hide.note(session: FloatingBarStateMap.sessionID(state))
        let showHiddenNotice = presentation.isUserHidden && model.notice != nil
        if suppressed && !showHiddenNotice {
            var hidden = FloatingBarModel.hidden
            hidden.reduceMotion = model.reduceMotion
            present(hidden)
        } else {
            present(model)
        }
    }

    private func hideImmediately() {
        model = .hidden
        cancelWritingChecks()
        hourTask?.cancel()
        hourTask = nil
        panel?.orderOutImmediately()
        panel?.update(model: .hidden, level: { FloatingBarMotion.loudnessFloorDBFS }, pause: {}, hide: {}, open: {})
    }

    /// A listening bar's timer turns h:mm:ss at an hour; one sync then widens the bar (DESIGN.md state table).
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

    /// A second check once Writing has lasted `gettingReadyDelay`, only while the model is being prepared (D16).
    private func scheduleGettingReadyCheck() {
        guard gettingReadyTask == nil else { return }
        gettingReadyTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(FloatingBarMotion.gettingReadyDelay))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.sync() }
        }
    }

    private func cancelWritingChecks() {
        writingTask?.cancel()
        writingTask = nil
        gettingReadyTask?.cancel()
        gettingReadyTask = nil
    }

    private func present(_ model: FloatingBarModel) {
        guard model.kind != .hidden else {
            panel?.update(
                model: model,
                level: { [weak self] in self?.level ?? FloatingBarMotion.loudnessFloorDBFS },
                pause: { [weak self] in self?.pauseTapped() },
                hide: { [weak self] in self?.hideCurrent() },
                open: {})
            panel?.dismiss(reduceMotion: model.reduceMotion)
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let presentationID = notice?.presentationID
        panel.update(
            model: model,
            level: { [weak self] in self?.level ?? FloatingBarMotion.loudnessFloorDBFS },
            pause: { [weak self] in self?.pauseTapped() },
            hide: { [weak self] in self?.hideCurrent() },
            open: { [weak self] in
                guard let self else { return }
                if case .meeting = model.kind {
                    self.meetings.openMeeting()
                    return
                }
                guard case .notice(let notice) = model.kind, let presentationID,
                    self.presentation.allowsNotice(notice)
                else { return }
                self.notices.actOnCard(notice, presentationID: presentationID, surface: .floatingBar)
            }, pauseShortcut: showsMeeting ? nil : pauseShortcut(),
            stop: { [weak self] in self?.meetings.stop() },
            moveMeeting: { [weak self] grab in self?.moveMeeting(grab: grab) })
        place(panel)
        if !panel.isVisible || panel.isDismissing {
            panel.present(reduceMotion: model.reduceMotion, interactive: !model.markOnly)
        } else {
            panel.ignoresMouseEvents = model.markOnly
        }
        panel.trackNotice(model.notice) { [weak self] hovering, notice in
            self?.notices.setFloatingHover(hovering, for: notice)
        }
    }

    private func place(_ panel: FloatingBarPanel) {
        panel.place(
            model: model, usableFrame: usableFrame(forNotice: model.notice != nil),
            meetingOrigin: showsMeeting ? meetingPosition?.origin : nil)
    }

    private func moveMeeting(grab: CGPoint) {
        guard showsMeeting, let panel, let id = meetings.coordinator?.currentMeetingID else { return }
        // SwiftUI measures the grab from the top left. Use screen coordinates as the window itself moves.
        let mouse = pointer()
        guard let display = displays().first(where: { $0.containsPointer(mouse) }) else { return }
        let origin = CGPoint(x: mouse.x - grab.x, y: mouse.y + grab.y - panel.barFrame.height)
        meetingPosition = (id, display.id, origin)
        refreshPlacement()
    }

    private func refreshPlacement() {
        guard let panel, panel.isVisible, !panel.isDismissing, model.kind != .hidden else { return }
        place(panel)
        onSync?()
    }

    private func usableFrame(forNotice: Bool) -> CGRect {
        let displays = displays()
        let selectedID = forNotice ? noticeDisplay : (showsMeeting ? meetingPosition?.display : nil) ?? captureDisplay
        if let selectedID, let screen = displays.first(where: { $0.id == selectedID }) {
            return screen.usableFrame
        }
        let pointer = pointer()
        guard let screen = displays.first(where: { $0.containsPointer(pointer) }) ?? displays.first else {
            return CGRect(x: 0, y: 80, width: 800, height: 600)
        }
        if forNotice { noticeDisplay = screen.id } else { captureDisplay = screen.id }
        return screen.usableFrame
    }

    /// The writing hold freezes `model.fill`. Record the live level on the first finalizing sample,
    /// while capture is still in its tail. The stopped floor is not a fill.
    private func listeningSnapshot(before input: FloatingBarInput) -> FloatingBarInput? {
        guard case .finalizing = input.kind, model.finalizingSince == nil else { return nil }
        guard case .listening(let labeled) = model.kind else { return nil }
        guard input.levelDBFS.isFinite, input.levelDBFS > FloatingBarMotion.stoppedLevelDBFS else { return nil }
        return FloatingBarInput(
            kind: .listening(labeled: labeled), levelDBFS: input.levelDBFS, reduceMotion: input.reduceMotion,
            at: input.at, language: input.language)
    }

    private func hideCurrent() {
        hide.hide(session: FloatingBarStateMap.sessionID(dictation.state))
        var hidden = FloatingBarModel.hidden
        hidden.reduceMotion = model.reduceMotion
        present(hidden)
    }

    private func makePanel() -> FloatingBarPanel {
        FloatingBarPanel(
            level: { [weak self] in self?.level ?? FloatingBarMotion.loudnessFloorDBFS },
            pause: { [weak self] in self?.pauseTapped() },
            hide: { [weak self] in self?.hideCurrent() },
            open: {})
    }

    private var showsMeeting: Bool {
        if case .meeting = model.kind { true } else { false }
    }

    /// The level, Pause and the body follow a meeting or a dictation, whichever the bar shows.
    private var level: Double { showsMeeting ? meetings.level : dictation.level }

    /// Records when the meeting's Pause turned into Resume, or back, on the bar.
    private func noteMeetingPauseSwap() {
        guard case .meeting(let state) = model.kind else { return }
        let paused = if case .paused = state { true } else { false }
        if let drawn = drawnMeetingPaused, drawn != paused { meetingPauseSwappedAt = now() }
        drawnMeetingPaused = paused
    }

    /// The bar's Pause button. For a meeting it is one-way and holds a stale click, as the notch dial does
    /// (add-notch-meetings D8): the second click of a double-click, and any click in the 300 ms after the button
    /// changed between Pause and Resume, do nothing, so a double-click on Pause never resumes.
    func pauseTapped() {
        guard case .meeting(let state) = model.kind else { return dictation.togglePause() }
        if RepeatClick.isRepeat(NSApp.currentEvent, in: panel) { return }
        if let swappedAt = meetingPauseSwappedAt, now() < swappedAt + BodyClickGate.swapDelay { return }
        if case .paused = state { meetings.resume() } else { meetings.pause() }
    }
}

/// The second (or later) click of a multi-click on a meeting control: the bar's Pause and the library's Record and Stop
/// hold it (add-notch-meetings D8). `NSApp.currentEvent` stays the last event Halo handled, so only a mouse event from
/// the last 100 ms counts, and only one in `window` when the caller names it: a VoiceOver press, which has no event of
/// its own, is never mistaken for the tail of an earlier double-click.
enum RepeatClick {
    static let freshness: TimeInterval = 0.1

    static func isRepeat(
        _ event: NSEvent?, in window: NSWindow? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard let event, event.type == .leftMouseUp || event.type == .leftMouseDown else { return false }
        guard now - event.timestamp < freshness else { return false }
        if let window, let eventWindow = event.window, eventWindow !== window { return false }
        return event.clickCount > 1
    }
}

/// The non-activating panel. Clicks on its buttons work; it does not take key focus from the app being dictated into.
/// It is exactly the bar: macOS gives a panel that takes clicks its clear parts too, so the room for the shadow would
/// swallow clicks meant for the app beneath. The shadow is a child panel that never takes the mouse; it comes, goes and
/// moves with this one.
@MainActor final class FloatingBarPanel: NSPanel {
    struct Display {
        var id: UInt32
        var frame: CGRect
        var usableFrame: CGRect

        /// Screen coordinates include the top pixel row and exclude the shared bottom edge.
        func containsPointer(_ pointer: CGPoint) -> Bool {
            NSMouseInRect(pointer, frame, false)
        }

        @MainActor static func live() -> [Self] {
            var screens = NSScreen.screens
            if let main = NSScreen.main, let index = screens.firstIndex(of: main) {
                screens.insert(screens.remove(at: index), at: 0)
            }
            return screens.compactMap { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                else { return nil }
                var usable = screen.visibleFrame
                let top = screen.frame.maxY - screen.safeAreaInsets.top
                usable.size.height = min(usable.height, top - usable.minY)
                return .init(id: id.uint32Value, frame: screen.frame, usableFrame: usable)
            }
        }
    }

    private let hosting: FirstMouseHostingView<FloatingBarView>
    private let shadowHosting = NSHostingView(rootView: FloatingBarShadow())
    private let shadowPanel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    #if DEBUG
        /// The exact callback passed to the hosted button, for testing retained actions.
        private(set) var noticeAction: (() -> Void)?
    #endif
    private var placedFrame: CGRect?
    /// Where the bar rests, also while the panel fades in.
    var barFrame: CGRect { placedFrame ?? frame }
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
            rootView: FloatingBarView(
                model: .hidden, level: level, pause: pause, hide: hide, open: open, hostMaterial: true))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: FloatingBarFrame.narrowWidth, height: FloatingBarFrame.barHeight),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        for panel in [self, shadowPanel] {
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.sharingType = .none
        }
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        // Halo stays inactive while you dictate into another app, so the controls' tags need this to show.
        allowsToolTipsWhenApplicationIsInactive = true
        contentView = Self.container(hosting: hosting, size: contentRect(forFrameRect: frame).size)
        shadowPanel.ignoresMouseEvents = true
        shadowPanel.setAccessibilityElement(false)
        shadowPanel.contentView = shadowHosting
        addChildWindow(shadowPanel, ordered: .below)
    }

    #if DEBUG
        /// Lets a picture show the bar and its shadow; the live panels keep `sharingType = .none`.
        func allowCapture() {
            for panel in [self, shadowPanel] { panel.sharingType = .readOnly }
        }
    #endif

    /// The bar's material, drawn by AppKit in the always-active state behind the SwiftUI content, which then
    /// draws only the stone tint (`hostMaterial`). SwiftUI glass in this clear, borderless, never-key panel adapts to
    /// the windows behind it instead of carrying its 92 percent tint: a light bar over a dark window measured 2.60:1
    /// for the meeting label (issue #118; DESIGN.md, Reduce Transparency). The live captions card uses it too, with
    /// the `margin` in which it draws its own shadow.
    static func container(hosting: NSView, size: NSSize, margin: CGFloat = 0) -> NSView {
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let material = NSVisualEffectView()
        material.material = .hudWindow
        material.blendingMode = .behindWindow
        material.state = .active
        material.maskImage = roundedMask(radius: HaloTokens.Radius.xl)
        material.frame = container.bounds.insetBy(dx: margin, dy: margin)
        material.autoresizingMask = [.width, .height]
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(material)
        container.addSubview(hosting)
        return container
    }

    /// A stretchable rounded rectangle; only its alpha is used.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }

    func update(
        model: FloatingBarModel, level: @escaping @MainActor () -> Double, pause: @escaping () -> Void,
        hide: @escaping () -> Void, open: @escaping () -> Void, pauseShortcut: String? = nil,
        stop: @escaping () -> Void = {}, moveMeeting: @escaping (CGPoint) -> Void = { _ in }
    ) {
        #if DEBUG
            noticeAction = model.notice?.action == nil ? nil : open
        #endif
        hosting.rootView = FloatingBarView(
            model: model, level: level, pause: pause, hide: hide, open: open, stop: stop,
            hostMaterial: true, pauseShortcut: pauseShortcut, moveMeeting: moveMeeting,
            hoverChanged: { [weak self] hovering in
                self?.shadowHosting.rootView = FloatingBarShadow(hovering: hovering, reduceMotion: model.reduceMotion)
            })
    }

    /// Fits the bar on its selected display. Repeated samples at the same frame do not move it.
    func place(model: FloatingBarModel, usableFrame: CGRect, meetingOrigin: CGPoint? = nil) {
        var frame = FloatingBarFrame.frame(usable: usableFrame, size: model.size(at: Date()), avoiding: nil)
        if case .meeting = model.kind, let origin = meetingOrigin {
            frame.origin.x = max(usableFrame.minX, min(origin.x, usableFrame.maxX - frame.width))
            frame.origin.y = max(usableFrame.minY, min(origin.y, usableFrame.maxY - frame.height))
        }
        guard frame != placedFrame || !isVisible else { return }
        placedFrame = frame
        place(at: frame)
    }

    /// Puts the bar at `frame` and its shadow around it. A move takes the child panel along; a new size does not. The
    /// animator ends a rise that still runs (`present`), which would put the old size back. Not an override of
    /// `setFrame`: Swift would call that on the animator itself, which has no shadow panel.
    func place(at frame: CGRect) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().setFrame(frame, display: true)
        }
        shadowPanel.setFrame(FloatingBarFrame.shadowFrame(around: frame), display: true)
    }

    func present(reduceMotion: Bool, interactive: Bool) {
        let fromHidden = !isVisible
        ignoresMouseEvents = !interactive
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
            shadowPanel.alphaValue = 0
            setFrame(start, display: true)
            orderFrontRegardless()
        } else {
            orderFrontRegardless()
        }
        let duration = reduceMotion ? FloatingBarMotion.reduceMotion : HaloTokens.Motion.quick
        animateAlpha(to: 1, duration: duration, frame: fromHidden ? frame : nil)
    }

    func dismiss(reduceMotion: Bool) {
        trackNotice(nil)
        guard isVisible else { return }
        isDismissing = true
        presentation += 1
        let token = presentation
        placedFrame = nil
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

    func orderOutImmediately() {
        trackNotice(nil)
        presentation += 1
        isDismissing = false
        ignoresMouseEvents = true
        orderOut(nil)
    }

    fileprivate func trackNotice(_ notice: HaloNotice?, onHover: ((Bool, HaloNotice) -> Void)? = nil) {
        hosting.trackNotice(notice, onHover: onHover)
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
        shadowPanel.alphaValue = from
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = target
            shadowPanel.animator().alphaValue = target
            if let frame {
                animator().setFrame(frame, display: true)
            }
        } completionHandler: {
            completion?()
        }
    }
}

/// The panel never becomes key on its own, so Pause and Hide take the first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    private var noticeTracker: NoticeHoverTracker?
    private var noticeArea: NSTrackingArea?
    private var notice: HaloNotice?
    private var onNoticeHover: ((Bool, HaloNotice) -> Void)?

    func trackNotice(_ notice: HaloNotice?, onHover: ((Bool, HaloNotice) -> Void)?) {
        if self.notice?.key != notice?.key {
            noticeTracker?.setHovering(false)
            if let noticeArea { removeTrackingArea(noticeArea) }
            noticeArea = nil
            noticeTracker = notice.map { _ in
                NoticeHoverTracker { [weak self] tracker, hovering in
                    guard let self, tracker === self.noticeTracker, let notice = self.notice else { return }
                    self.onNoticeHover?(hovering, notice)
                }
            }
        }
        self.notice = notice
        onNoticeHover = onHover
        updateNoticeArea()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateNoticeArea()
    }

    private func updateNoticeArea() {
        let rect = bounds
        if let noticeArea, let noticeTracker, noticeArea.owner === noticeTracker, noticeArea.rect == rect { return }
        if let noticeArea { removeTrackingArea(noticeArea) }
        noticeArea = nil
        guard let noticeTracker, !rect.isEmpty else { return }
        let area = NSTrackingArea(
            rect: rect, options: [.activeAlways, .mouseEnteredAndExited], owner: noticeTracker,
            userInfo: ["floatingNotice": true])
        addTrackingArea(area)
        noticeArea = area
        if noticeTracker.hovering, let window,
            !rect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        {
            noticeTracker.setHovering(false)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A queued exit or enter for a retired card cannot affect the next one.
private final class NoticeHoverTracker: NSResponder {
    private let change: (NoticeHoverTracker, Bool) -> Void
    private(set) var hovering = false

    init(change: @escaping (NoticeHoverTracker, Bool) -> Void) {
        self.change = change
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    func setHovering(_ hovering: Bool) {
        guard self.hovering != hovering else { return }
        self.hovering = hovering
        change(self, hovering)
    }
}

extension FloatingBarController: NoticeBarSink {
    func setNotice(_ notice: NoticeQueue.Shown?) {
        if self.notice?.notice.key != notice?.notice.key { noticeDisplay = nil }
        self.notice = notice
        sync()
    }
}
