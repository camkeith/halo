import AppKit
import HaloCore
import HaloPlatform
@_spi(NotchDiagnostics) import HaloUI
import QuartzCore
import os

// MARK: - Seams

/// What the renderer draws through (improve-notch-island D5). Live: `LiveNotchCanvas` over `NotchPanel` and
/// `NotchSensorWindow`; tests pass a fake.
@MainActor protocol NotchCanvas: AnyObject {
    var ignoresMouseEvents: Bool { get set }
    func update(metrics: NotchMetrics)
    /// The hull currently on screen, in panel coordinates; nil uses the committed target.
    var presentedHullPath: CGPath? { get }
    /// Event-free re-tests during an in-flight hull spring only.
    func observeHullFrames(_ onFrame: @escaping () -> Void)
    /// Commits one frame: the content and the hull's target in one transaction, and orders the panel in.
    func commit(_ content: NotchContentState, target: NotchShape, spring: IslandSpring?, at time: TimeInterval)
    /// The transition settled: the static shadow of an expanded shape fades in.
    func settle()
    /// Nothing is drawn: the panel leaves the screen at once, with no farewell frame.
    func orderOut()
    var isShown: Bool { get }
    /// The housing sensor, the only pointer source at rest (D6).
    var sensorActive: Bool { get set }
    /// `BodyClickGate`'s answer for the SwiftUI content.
    var acceptsBodyClicks: Bool { get set }
    /// One pass of the toast cue on the drawn shape (add-app-notification-toasts D9); no shape, mask or hit change.
    func playToastCue(highContrast: Bool)
    /// The approach window (add-notch-membrane M1): ordered in while the membrane gate is open and nothing is
    /// committed, always behind the hull panel and the sensor.
    var approachActive: Bool { get set }
    /// True when no hull transition is in flight.
    var hullSettled: Bool { get }
}

extension NotchCanvas {
    var presentedHullPath: CGPath? { nil }
    func observeHullFrames(_ onFrame: @escaping () -> Void) {}
    var approachActive: Bool {
        get { false }
        set {}
    }
    var hullSettled: Bool { true }
}

/// The floating bar as the renderer drives it (D7, D8). `meetingOnNotch` says the notch draws an open meeting, so
/// the bar leaves it out (add-notch-meetings D6); it is set with no meeting open too.
@MainActor protocol NotchBarSink: AnyObject {
    func setPresentation(_ presentation: FloatingBarStateMap.Presentation, meetingOnNotch: Bool)
}

/// The status item as the renderer drives it (D7, D8).
@MainActor protocol NotchStatusSink: AnyObject {
    /// Hide While Presenting's visible state: the template image with an `eye.slash` badge.
    func setPresentingBadge(_ on: Bool)
    /// The notice line for a notice that was not drawn (presenting, hidden, routed), kept 120 s.
    func setNoticeLine(_ notice: HaloNotice?, center: NoticeCenter)
}

extension FloatingBarController: NotchBarSink {}

/// Where Halo draws and what it may draw (improve-notch-island D3, D7, D8; report 17 §2.7). Pure.
struct NotchEnvironment: Equatable {
    var surface: HaloSurface
    var hide: CaptureHideState
    /// Screen locked or asleep.
    var locked: Bool
    var statusItemHidden: Bool
    /// A dictation captures (listening or paused): the microphone is live.
    var capturing: Bool

    var presenting: Bool { hide == .hiddenWhilePresenting }
    /// Hidden for 1 hour or until Halo relaunches.
    var hiddenByUser: Bool { hide == .hiddenForOneHour || hide == .hiddenUntilNextLaunch }
    /// The notch may draw at all: P0 notices and C1 even while hidden; nothing while presenting or locked.
    var notchDraws: Bool { surface == .island && !presenting && !locked }
    /// Capture wings, Aware and the dial: not while hidden.
    var notchShowsCapture: Bool { notchDraws && !hiddenByUser }
    var sensorOn: Bool { notchShowsCapture }
    /// The notch, not the bar, draws an open meeting (add-notch-meetings D6): exactly when the notch may draw, so a
    /// 1 hour hide keeps the settled dot at the notch and presenting or a locked screen draws it nowhere.
    var meetingOnNotch: Bool { notchDraws }

    /// Presenting suppresses all notices; user hide keeps admitted blockers and the hide confirmation.
    /// Either mode keeps a mark-only capture indicator when the status item is hidden (O16).
    var bar: FloatingBarStateMap.Presentation {
        if locked { return .screenUnavailable }
        let captureIndicator = statusItemHidden && capturing
        if presenting { return captureIndicator ? .captureOnly : .presenting }
        if hiddenByUser { return .hidden(captureIndicator: captureIndicator) }
        return surface == .island ? .yieldsToIsland : .shows
    }
}

/// Why the full-screen fact was cleared, while its probe is in flight (add-notch-membrane M10, review 2 F3).
enum IslandFullScreenPending: Equatable {
    /// An app activated in the same Space: the membrane gate holds its value until the probe answers.
    case activation
    /// A Space or screen change: the membrane gate closes at once.
    case spaceOrScreen
}

/// The HIToolbox menu-tracking notifications on `DistributedNotificationCenter` (add-notch-membrane M9). They are not
/// documented API; Halo is inactive whenever another app's menu is open, and AppKit suspends distributed delivery for
/// an inactive app unless the observer asks for `.deliverImmediately`. Tests record the behaviour and post by hand.
struct MenuTrackingObserver {
    var add: @MainActor (DistributedNotificationCenter.SuspensionBehavior, @escaping @MainActor () -> Void) -> Any
    var remove: @MainActor (Any) -> Void

    #if HALO_APP_STORE
        /// The name is undocumented, so the store edition does not observe it (add-macos-testflight D10): there the
        /// swell can stay while another app's menu is open.
        static var live: MenuTrackingObserver { MenuTrackingObserver(add: { _, _ in NSNull() }, remove: { _ in }) }
    #else
        static let beginTracking = Notification.Name("com.apple.HIToolbox.beginMenuTrackingNotification")

        static var live: MenuTrackingObserver {
            MenuTrackingObserver(
                add: { behavior, onBegin in
                    let receiver = MenuTrackingReceiver(onBegin)
                    DistributedNotificationCenter.default().addObserver(
                        receiver, selector: #selector(MenuTrackingReceiver.began(_:)), name: beginTracking, object: nil,
                        suspensionBehavior: behavior)
                    return receiver
                },
                remove: { token in DistributedNotificationCenter.default().removeObserver(token) })
        }
    #endif
}

#if !HALO_APP_STORE
    private final class MenuTrackingReceiver: NSObject {
        private let onBegin: @MainActor () -> Void

        init(_ onBegin: @escaping @MainActor () -> Void) { self.onBegin = onBegin }

        @objc func began(_ note: Notification) {
            MainActor.assumeIsolated { onBegin() }
        }
    }
#endif

// MARK: - Renderer

/// The notch island's renderer (improve-notch-island D5, D9, D10, D11, D16). It turns the dictation state, the
/// notices and the pointer into one shape and one content value per frame and commits them through the canvas.
/// Nothing is ordered front until the island is the surface and there is something to draw; a test host never
/// creates the live link that feeds it.
@MainActor final class IslandHost {
    /// Everything the renderer reads from the rest of the App, as values.
    struct Snapshot: Equatable {
        var state: DictationState = .idle
        /// The capture is a voice command (add-voice-commands D14).
        var isCommand = false
        var hide: CaptureHideState = .shown
        var surface: HaloSurface = .floatingBar
        var metrics: NotchMetrics?
        var locked = false
        /// Environment requires click or shortcut: full screen, unknown, or an auto-hiding menu bar.
        var clickOnly = false
        var fullScreen = false
        var fullScreenUnconfirmed = false
        /// Why the full-screen fact is being read again, while it is (add-notch-membrane M10, review 2 F3).
        var fullScreenPending: IslandFullScreenPending?
        var settings = IslandSettings.defaults
        var reduceMotion = false
        var increaseContrast = false
        var lastTranscript: LastTranscript?
        var lastTranscriptDisposition: DictationController.TranscriptDisposition?
        var lastOutcome: DictationOutcome?
        var lastOutcomeDate: Date?
        var focus: HotkeyFocusSnapshot?
        /// The dictation's language, nil while the owner dictates in one language
        /// (add-writing-styles-and-languages D7).
        var language: ShownLanguage?
        var historyOn = true
        var speech = DialInputs.Speech.ready
        var holdToTalk = true
        var frontmostApp: String?
        var microphone: String?
        var chords = DialInputs.Chords()
        var quickAsk: DialInputs.QuickAsk?
        /// The library is open, so meetings can start: the rest dial offers Record Meeting (add-notch-meetings D9).
        var meetingsAvailable = false
        /// The last dictation's hallmark: "on this Mac · <engine> · <seconds>", the cleanup model in its help.
        var hallmark: NotchContentState.Hallmark?
        var expectsToKeepDictations = false
        var savedDictationSession: UUID?
        /// The bound Hide While Presenting chord, for the one-time hint; nil when unbound.
        var presentingChord: String?
        /// The one-time presenting hint has shown (D8, `dictation.notch.presentingHintShown`).
        var presentingHintShown = false
    }

    struct Dependencies {
        var makeCanvas: @MainActor (NotchMetrics, NotchContentActions) -> NotchCanvas
        var bar: NotchBarSink?
        var status: NotchStatusSink?
        /// The notice queue's owner and the one poster of notice announcements (D16).
        var notices: NoticeCenter
        var clock: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
        var date: @MainActor () -> Date = { Date() }
        var copyClock: any Clock<Duration> = ContinuousClock()
        var dialWakeClock: any Clock<Duration> = ContinuousClock()
        var pointer: @MainActor () -> NotchPointer = { .live() }
        var monitors: NotchHitTester.Monitors = .live
        var flush: @MainActor () -> Void = { CATransaction.flush() }
        /// A level-101 pop-up menu is on screen; read for pointer intent, never on the dictation hotkey path.
        var popUpMenuOnScreen: @MainActor () -> Bool = { IslandHost.popUpMenuOnScreen() }
        /// The membrane's one pop-up read per band entry, off the main thread (add-notch-membrane M9).
        var membranePopUpRead: @Sendable () async -> Bool = {
            await Task.detached(priority: .userInitiated) { IslandHost.popUpMenuOnScreen() }.value
        }
        /// The menu-tracking observer, installed only while the pointer is in the band (M9).
        var menuTracking: MenuTrackingObserver = .live
        var signpost: @MainActor (StaticString) -> (@MainActor () -> Void) = { name in
            let signposter = HaloLog.signposter
            let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
            return { signposter.endInterval(name, interval) }
        }
        /// A dial control (`StatusItemController.Actions` behind it).
        var perform: @MainActor (DialAction) -> Bool = { _ in false }
        var canUseLiveTranscript: @MainActor (UUID) -> Bool = { _ in true }
        /// A secondary click on the black, or on the housing at rest: the status menu at the notch.
        var secondaryClick: @MainActor (CGPoint) -> Void = { _ in }
        /// The periodic menu bar gaps read runs only while a compact wing or Aware shows (D6).
        var gapsPeriodic: @MainActor (Bool) -> Void = { _ in }
        /// A shelf row's body was clicked: that dictation opens in Dictations (D15).
        var openRow: @MainActor (String) -> Void = { _ in }
        /// A shelf row's Copy (D15).
        var copyRow: @MainActor (String, @escaping @MainActor () -> Bool) -> Void = { _, _ in }
        /// The model download running now, for the status figure (D12); read at most once a second while open.
        var download: @MainActor () -> NotchDownload = { NotchDownload() }
        /// The dial was pinned or unpinned (D17): `DictationController.setDialPinned` registers its keys.
        var dialPinned: @MainActor (Bool) -> Void = { _ in }
        /// The one trackpad haptic of a hover open (O12), aligned with the frame that draws it.
        var haptic: @MainActor () -> Void = {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .drawCompleted)
        }
        /// Whether the speech model is being prepared again after a macOS update (add-model-self-test D16).
        var gettingReady: @MainActor () -> Bool = { false }
        /// The dial showed the one-time presenting hint (D8): `DictationSettings.presentingHintShown` is set.
        var presentingHintSeen: @MainActor () -> Void = {}
    }

    /// The pointer reached the sensor: the live link refreshes the full-screen fact for click-only (never on the
    /// hotkey path).
    var onReachedSensor: (@MainActor () -> Void)?
    /// Runs after each render, so Ask's working ring (add-ask D22) follows the closed notch.
    var onRender: (@MainActor () -> Void)?

    private(set) var snapshot = Snapshot()
    private var deps: Dependencies
    private var machine = IslandMachine()
    private var hover = HoverGate()
    private var captureHovered = false
    /// The notices, owned by `NoticeCenter`.
    var queue: NoticeQueue { deps.notices.queue }
    private var clickGate = BodyClickGate()
    private var wing = FloatingBarModel.hidden
    private(set) var canvas: NotchCanvas?
    private(set) var hitTester: NotchHitTester?
    /// The shape last committed, nil when the panel is out.
    private(set) var committed: NotchShapeState?
    private(set) var committedContent: NotchContentState?
    private var hovered: DialControlID?
    private var openedByClick = false
    private var trackingNotchMenu = false
    private var statusItemHidden = false
    private var gapL: CGFloat = 0
    private var gapR: CGFloat = 0
    /// Ready's hold, then the wings land.
    private var readyTask: Task<Void, Never>?
    private var writingTask: Task<Void, Never>?
    private var gettingReadyTask: Task<Void, Never>?
    private var gateTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    /// Outgoing words may be retained only for this visual transition, never after invalidation.
    private enum BodyFade { case rest, compact }
    private var bodyFade: BodyFade? {
        didSet { if bodyFade != .rest { fadingBody = nil } }
    }
    /// The closing body that membrane frames carry until its rest fade ends (add-notch-membrane M6); held only
    /// while `bodyFade == .rest`.
    private var fadingBody: NotchContentState.Body?
    private var hoverTask: Task<Void, Never>?
    private var hoverWake: TimeInterval?
    private var previewExpiryTask: Task<Void, Never>?
    private var previewExpiry: Date?
    private var elapsedTask: Task<Void, Never>?
    private var elapsedStartedAt: TimeInterval?
    private var elapsedBeforeSegment: TimeInterval = 0
    private var focusTask: Task<Void, Never>?
    /// The open meeting as the live link last handed it (add-notch-meetings D4); empty while none is open.
    private(set) var meeting = MeetingPresence()
    /// The full meeting form shows until this clock time, 10 s after a start, pause or resume (D2).
    private var meetingFullUntil: TimeInterval?
    /// Settles the full meeting form when its 10 s end, as `readyTask` lands Ready (D2).
    private var meetingSettleTask: Task<Void, Never>?
    /// The hit tester holds a shape: false at rest, for the settled meeting and for a meeting while Halo is hidden,
    /// which take no pointer (D3, D6).
    private var hitTesting = false

    /// Both closures use the same monotonic deadline, including while the dial is closed.
    private var copyConfirmation:
        (session: UUID, isUnexpired: () -> Bool, waitForExpiry: @MainActor () async throws -> Void)?
    private var copyTask: Task<Void, Never>?
    /// Undo or Redo AI Edit ran: the meta row confirms it until `until` (date clock, D13).
    private var aiEditConfirmation: (session: UUID, undone: Bool, until: TimeInterval)?
    private var aiEditTask: Task<Void, Never>?
    /// The shelf's rows from `RecentDictationsCache`, newest first (D15); read from memory only.
    private(set) var shelfRows: [NotchShelfRow] = []
    /// Rows whose Copy button reads "Copied" (issue #92). The dictation model owns the two-second timer.
    private var shelfCopied: Set<String> = []
    private var hoveredRow: String?
    /// The last dictation the user deleted: its words leave the dial at once (D14).
    private var deletedSession: UUID?
    /// The status figure's download reading, sampled once a second while a dial is open (D12, D23).
    private var download = NotchDownload()
    private var downloadSampleAt: TimeInterval?
    private var downloadTask: Task<Void, Never>?
    /// The pinned dial's keyboard focus (D17); nil unless the dial is pinned.
    private var pinnedFocus: PinnedFocus?
    /// The pinned state last handed to `deps.dialPinned`.
    private(set) var pinned = false
    /// The clock time of the last haptic (at most one per 0.5 s, O12).
    private var hapticAt: TimeInterval?
    /// This dial open shows the one-time presenting hint (D8) until it closes.
    private var presentingHintOpen = false
    /// The toast presentation the cue last answered, so a toast cues the notch once (D9).
    private var cuedPresentationID: UUID?

    // MARK: Membrane state (add-notch-membrane)

    /// The membrane gate's last value (M10).
    private(set) var membraneGateOpen = false
    /// A motion sample arrived after the latest change the pointer did not cause (M6).
    private var membraneArmed = false
    /// Band entry and exit, computed from the samples' distance (M6).
    private var membraneBand = NotchMembrane.Band()
    private var membraneSweep = SweepFilter()
    /// The swell, the lean or their relaxing tail is drawn while nothing is committed.
    private(set) var membraneDrawn = false
    /// The membrane's current target while it is drawn.
    private(set) var membraneTarget: NotchShape?
    /// A target that arrived less than one display frame after the last retarget (M4).
    private(set) var pendingMembraneTarget: NotchShape?
    private var lastMembraneRetarget: TimeInterval = -.infinity
    /// Counts membrane commits, so a closing body's settle task knows the membrane retargeted during its lead.
    private var membraneCommits = 0
    /// The last accepted sample, shape-local.
    private var membranePoint: CGPoint?
    /// The band entry's pop-up answer (M9).
    private enum MembraneMenu { case unread, reading, allowed, blocked }
    private var membraneMenu = MembraneMenu.unread
    private var membraneMenuRead: Task<Void, Never>?
    private var membraneMenuGeneration = 0
    /// The HIToolbox menu-tracking observer's token, only while the pointer is in the band (M9).
    private var menuTrackingToken: Any?
    /// The hotkey's first wing frame is not flushed yet: the approach window waits (M10).
    private var holdApproachForFirstFrame = false

    init(_ deps: Dependencies) {
        self.deps = deps
        deps.notices.onChange = { [weak self] in self?.render() }
    }

    // MARK: Inputs

    /// The App's facts changed. Dictation edges drive the capture machine; then one frame is rendered.
    func update(_ next: Snapshot) {
        let old = snapshot
        snapshot = next
        if bodyFade != nil,
            (old.settings.showLastDictation && !next.settings.showLastDictation)
                || (old.settings.showRecentDictations && !next.settings.showRecentDictations)
                || (old.historyOn && !next.historyOn)
        {
            hideAll()
        }
        if next.locked && !old.locked {
            // Disable the bar before the notice queue can clear its current card and trigger a redraw.
            deps.bar?.setPresentation(.screenUnavailable, meetingOnNotch: false)
            if deps.notices.usesToasts { syncConditions() }
            hover.dismiss(at: deps.clock())
            hideAll()
        }
        if next.metrics == nil && old.metrics != nil && !next.locked {
            hover.dismiss(at: deps.clock())
            hideAll()
        }
        if next.metrics != old.metrics, let metrics = next.metrics {
            if bodyFade != nil { hideAll() }
            captureHovered = false
            canvas?.update(metrics: metrics)
            Self.logMetrics(metrics)
        }
        machine.showLatency = next.settings.showLatency
        machine.reduceMotion = next.reduceMotion
        hover.setClickOnly(next.clickOnly || next.settings.openOnClick)
        if next.hide != old.hide { hideChanged(from: old.hide, to: next.hide) }
        if next.state != old.state { drive(from: old.state, to: next.state) }
        if next.focus != old.focus, next.focus != nil { resolveFocus() }
        syncConditions()
        render()
    }

    /// A lifecycle edge must hide immediately, without waiting to refresh other live inputs.
    func setScreenSuppressed(_ suppressed: Bool) {
        var next = snapshot
        next.locked = suppressed
        update(next)
    }

    /// The dictation key went down (the hotkey path, D11): the queue retracts, the hover gate closes, and the first
    /// wing frame (hull keyframes and the mark's state) is committed and flushed before capture starts. Reads no
    /// window list and no accessibility attribute.
    func hotkey(modelCold: Bool, microphoneReady: Bool, appName: String?, surface: HaloSurface? = nil) {
        if let surface { snapshot.surface = surface }
        let endSignpost = microphoneReady && hotkeyShowsWings ? deps.signpost("notchFirstFrame") : nil
        let now = deps.clock()
        deps.notices.hotkeyDown()
        hover.dismiss(at: now)
        captureHovered = false
        openedByClick = false
        readyTask?.cancel()
        let step = machine.handle(.hotkey(modelCold: modelCold, microphoneReady: microphoneReady, appName: appName))
        if let notice = step.notice { deps.notices.post(notice, redraw: false, surface: selectedNoticeSurface) }
        if machine.tracked == .warming || machine.tracked == .listening {
            stepWing(.listening(labeled: false))
            armFocus()
            startElapsed(at: now)
        }
        // The approach window leaves on the next main-queue turn after the first wing frame is flushed (M10).
        holdApproachForFirstFrame = true
        render(cause: .hotkey)
        deps.flush()
        endSignpost?()
        holdApproachForFirstFrame = false
        DispatchQueue.main.async { [weak self] in self?.syncMembraneGate() }
    }

    private var hotkeyShowsWings: Bool {
        // The hotkey retracts the current notice, so its surface is not the new frame's surface.
        return selectedSurface == .island && snapshot.hide == .shown && !snapshot.locked
    }

    /// Posts a Halo notice through `NoticeCenter` (D16), which redraws.
    func post(_ notice: HaloNotice) {
        deps.notices.post(notice)
    }

    /// Halo's status item is parked behind the housing (D7).
    func setStatusItemHidden(_ hidden: Bool) {
        guard statusItemHidden != hidden else { return }
        statusItemHidden = hidden
        render()
    }

    /// The meeting coordinator's facts (add-notch-meetings D4), once a second while a meeting is open. A start, pause or
    /// resume shows the full form for 10 s (D2); a stop retracts it. The renderer redraws for a changed phase or offer,
    /// every second while the timer is drawn, and otherwise only when the whole minute changes, for VoiceOver (D15).
    func setMeeting(_ next: MeetingPresence) {
        let old = meeting
        guard next != old else { return }
        meeting = next
        if next.phase != old.phase {
            meetingFullUntil = next.phase == nil ? nil : deps.clock() + Self.meetingFullSeconds
            armMeetingSettle()
        }
        // A meeting that starts or stops under a pinned dial swaps every control: the ring goes back to the first
        // one (Pause), so a Return meant for Paste never stops the recording (D8).
        if next.isOpen != old.isOpen, pinnedFocus != nil {
            pinnedFocus = PinnedFocus(
                slots: DialCatalog.slots(for: dialInputs(now: deps.date().timeIntervalSinceReferenceDate)))
        }
        guard next.changesUntimedForm(from: old) || drawsMeetingTimer else { return }
        render()
    }

    /// How long the full meeting form shows after a start, pause or resume before it settles to the dot (D2).
    static let meetingFullSeconds: TimeInterval = 10

    private func armMeetingSettle() {
        meetingSettleTask?.cancel()
        meetingSettleTask = nil
        guard let until = meetingFullUntil else { return }
        let delay = max(0, until - deps.clock())
        meetingSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.meetingSettleTask = nil
            self.meetingSettleDue()
        }
    }

    /// The full form's 10 s ended: the meeting settles unless the pointer holds the notch or the status item is
    /// hidden (D2, in `shapeState`). A wake before the renderer's clock reached the deadline (the Mac slept) waits
    /// again.
    func meetingSettleDue() {
        guard let until = meetingFullUntil else { return }
        guard deps.clock() >= until else {
            armMeetingSettle()
            return
        }
        meetingFullUntil = nil
        meetingSettleTask?.cancel()
        meetingSettleTask = nil
        render()
    }

    /// The committed shape shows the meeting's timer, so each second redraws.
    private var drawsMeetingTimer: Bool {
        guard meeting.isOpen, let committed else { return false }
        switch committed {
        case .meeting, .capturingDial, .dial, .hub: return !wingsOut
        default: return false
        }
    }

    /// The meeting's mark is the leading wing now, so the live level reads the meeting's tracks (D1).
    var meetingMarkDrawn: Bool {
        guard case .live(let model)? = committedContent?.leading, case .meeting = model.kind else { return false }
        return true
    }

    /// The meeting's mark meters a recording: the wing's meter link stays awake without a dictation's gate (D1).
    var meetingMeterOpen: Bool { meetingMarkDrawn && meeting.phase == .recording }

    /// A transfer started or ended. Wake the figure sampler only if a dial is actually visible.
    func downloadAvailabilityChanged() {
        guard case .dial? = committedContent?.body else { return }
        scheduleDownloadSample()
    }

    /// The cached menu bar gaps (unknown counts as 0, D6). A refresh re-tests the still pointer.
    func setGaps(left: CGFloat, right: CGFloat) {
        guard gapL != left || gapR != right else { return }
        gapL = left
        gapR = right
        if let metrics = snapshot.metrics, let shape = committed {
            hitTester?.setBands(NotchLayout.coveredBands(shape, gapL: left, gapR: right, metrics: metrics))
            if captureHovered, hitTester?.retainsCaptureHover(at: deps.pointer().location) != true {
                captureHovered = false
                render()
            }
            recheckNoticeHover()
        }
    }

    // MARK: Environment

    private var selectedSurface: HaloSurface { snapshot.metrics == nil ? .floatingBar : snapshot.surface }

    private var selectedNoticeSurface: NoticeQueue.Surface {
        selectedSurface == .island ? .notch : .floatingBar
    }

    var environment: NotchEnvironment {
        let drawnSurface: HaloSurface =
            switch legacyVisibleNotice?.surface {
            case .notch: snapshot.metrics == nil ? .floatingBar : .island
            case .floatingBar: .floatingBar
            case nil: selectedSurface
            }
        return NotchEnvironment(
            surface: drawnSurface, hide: snapshot.hide,
            locked: snapshot.locked, statusItemHidden: statusItemHidden, capturing: Self.capturing(snapshot.state))
    }

    private func hideChanged(from old: CaptureHideState, to new: CaptureHideState) {
        if new == .hiddenWhilePresenting {
            // Nothing is drawn, P0 included, and no farewell frame (D8).
            deps.bar?.setPresentation(environment.bar, meetingOnNotch: environment.meetingOnNotch)
            hideAll()
            if deps.notices.usesToasts { syncConditions() }
            deps.notices.announce(Self.presentingOn)
        } else if old == .hiddenWhilePresenting, new == .shown {
            // C2 carries the one "showing again" announcement (D8).
            var c2 = NoticeCatalog.c2()
            c2.announce = .init(text: Self.presentingOff, priority: .medium)
            syncConditions()
            deps.notices.post(c2, redraw: false)
        } else if old == .hiddenWhilePresenting {
            deps.notices.announce(Self.presentingOff)
        }
        if new == .hiddenForOneHour || new == .hiddenUntilNextLaunch {
            // Retire the old panel hit target before drawing the farewell card.
            hover.dismiss(at: deps.clock())
            hideAll()
            syncConditions()
            deps.notices.post(NoticeCatalog.c1(untilRelaunch: new == .hiddenUntilNextLaunch), redraw: false)
        }
        if new == .shown, machine.capture == .hidden {
            machine.handle(.show)
        } else if new != .shown, machine.capture != .hidden {
            machine.handle(.hide)
        }
    }

    static let presentingOn = "Halo hidden while presenting"
    static let presentingOff = "Halo showing again"

    private func syncConditions() {
        let env = environment
        var conditions = queue.conditions
        conditions.dictationActive = Self.active(snapshot.state) || machine.tracked == .warming
        conditions.locked = snapshot.locked
        conditions.presenting = env.presenting
        conditions.hidden = env.hiddenByUser
        conditions.fullScreen = snapshot.fullScreen
        conditions.fullScreenUnconfirmed = snapshot.fullScreenUnconfirmed
        conditions.dialOpen = !deps.notices.usesToasts && (hover.phase == .open || hover.phase == .hub)
        conditions.surface = selectedNoticeSurface
        conditions.notchAvailable = snapshot.metrics != nil
        snapshot.settings.apply(to: &conditions)
        deps.notices.apply(conditions)
    }

    // MARK: Dictation

    /// Edges are judged on `machine.tracked`, so a dictation that moves while Hide Halo is on moves the kept capture
    /// too, and Show Halo never brings back one that ended (the machine draws nothing while hidden).
    private func drive(from old: DictationState, to state: DictationState) {
        let name = snapshot.focus?.appName ?? machine.appName
        switch state {
        case .idle:
            stopElapsed()
            switch machine.tracked {
            case .warming, .listening, .paused:
                machine.handle(.cancel)
                stepWing(.idle)
            case .writing:
                machine.handle(.ended)
                stepWing(.idle)
            case .rest, .ready, .hidden:
                break
            }
        case .listening:
            if machine.tracked == .paused {
                machine.handle(.resume)
                machine.handle(.tick(elapsed: elapsedBeforeSegment))
            } else if machine.tracked == .warming {
                // Capture has started. Keep the destination read pending (or already resolved).
                machine.handle(.modelReady)
            } else if machine.tracked != .listening {
                // A start the hotkey path did not paint (a menu start before `beforeCapturePaint`).
                machine.handle(.hotkey(modelCold: false, microphoneReady: true, appName: name))
                armFocus()
                startElapsed(at: deps.clock())
            }
            stepWing(.listening(labeled: false))
            if elapsedStartedAt == nil { armElapsed(at: deps.clock()) }
        case .paused:
            machine.handle(.silenceCleared)
            if machine.tracked == .listening || machine.tracked == .warming {
                machine.handle(.pause)
            }
            stopElapsed(freeze: true)
            stepWing(.paused)
        case .finalizing:
            if machine.tracked == .listening || machine.tracked == .paused || machine.tracked == .warming {
                machine.handle(.release(over150ms: true))
            }
            stopElapsed(freeze: true)
            stepWing(.finalizing)
            scheduleWritingStreak()
            scheduleGettingReady()
        case .inserted(_, let app):
            stopElapsed()
            guard machine.tracked != .rest, machine.tracked != .ready else { return }
            machine.handle(.pasteDispatched(appName: app))
            if machine.capture == .hidden {
                // Hidden: no Ready flourish to play, and the kept capture is already at rest.
                stepWing(.idle)
                return
            }
            stepWing(.inserted)
            beginReadyHold()
        case .failed:
            stopElapsed()
            machine.handle(.ended)
            stepWing(.idle)
        }
    }

    /// The leading wing's mark follows the bar's reducer, so Writing's streak and Ready's turn are the bar's (O4).
    private func stepWing(_ kind: FloatingBarInput.Kind) {
        let input = FloatingBarInput(kind: kind, levelDBFS: -100, reduceMotion: snapshot.reduceMotion, at: deps.date())
        wing = FloatingBarReducer.step(wing, input)
    }

    private func scheduleWritingStreak() {
        writingTask?.cancel()
        writingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            self.writingTask = nil
            guard self.machine.tracked == .writing else { return }
            self.stepWing(.finalizing)
            self.render()
        }
    }

    /// After 1 s of Writing, says why when the speech model is being prepared after a macOS update: in the dial's
    /// meta row and the VoiceOver value, announced once (add-model-self-test D16).
    private func scheduleGettingReady() {
        gettingReadyTask?.cancel()
        gettingReadyTask = nil
        guard deps.gettingReady() else { return }
        gettingReadyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(FloatingBarMotion.gettingReadyDelay))
            guard let self, !Task.isCancelled else { return }
            self.gettingReadyTask = nil
            self.writingIsSlow()
        }
    }

    func writingIsSlow() {
        guard machine.tracked == .writing, deps.gettingReady() else { return }
        machine.handle(.gettingReady)
        // The bar announces the same words when it is the surface.
        if environment.notchShowsCapture { deps.notices.announce(FloatingBarWritingNote.afterMacOSUpdate.text) }
        render()
    }

    /// Ready: the half turn and the latency stamp, `hold`, then the wings land.
    private func beginReadyHold() {
        readyTask?.cancel()
        let delay = HaloTokens.Motion.turn + HaloTokens.Motion.hold
        readyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.readyTask = nil
            // A hide during the hold still lands the kept capture, so Show Halo does not bring Ready back.
            guard self.machine.tracked == .ready else { return }
            self.machine.handle(.holdFinished)
            self.stepWing(.idle)
            // T1 unfolds from the landing wings, once ever (D16).
            if self.environment.notchShowsCapture { self.deps.notices.readyOnNotch(redraw: false) }
            self.render(cause: .landing)
        }
    }

    /// The destination is known within 100 ms of the hotkey, or the reading stays unknown.
    private func armFocus() {
        focusTask?.cancel()
        focusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self, !Task.isCancelled else { return }
            self.focusTask = nil
            self.focusReadDeadlineReached()
        }
    }

    func focusReadDeadlineReached() {
        guard machine.tracked == .listening || machine.tracked == .warming, machine.destination == .pending else {
            return
        }
        machine.handle(.focusTimedOut)
        render()
    }

    private func resolveFocus() {
        guard machine.tracked == .listening || machine.tracked == .warming, machine.destination == .pending,
            let focus = snapshot.focus
        else { return }
        focusTask?.cancel()
        machine.handle(.focusResolved(hasField: focus.hasTextField && !focus.isSecure))
    }

    private func startElapsed(at now: TimeInterval) {
        stopElapsed()
        elapsedBeforeSegment = 0
        machine.elapsed = 0
        armElapsed(at: now)
    }

    private func armElapsed(at now: TimeInterval) {
        elapsedStartedAt = now
        elapsedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard self.machine.tracked == .listening || self.machine.tracked == .warming else { return }
                self.captureElapsedTick()
            }
        }
    }

    func captureElapsedTick() {
        guard let started = elapsedStartedAt else { return }
        machine.handle(.tick(elapsed: elapsedBeforeSegment + (deps.clock() - started)))
        render()
    }

    private func stopElapsed(freeze: Bool = false) {
        // Capture the transition time, not the last one-second display sample.
        if freeze, let started = elapsedStartedAt {
            elapsedBeforeSegment += deps.clock() - started
            machine.handle(.tick(elapsed: elapsedBeforeSegment))
        }
        elapsedStartedAt = nil
        elapsedTask?.cancel()
        elapsedTask = nil
    }

    /// The microphone stayed digitally silent (S4): the reading turns to `mic.slash`.
    func silence() {
        machine.handle(.silence)
        render()
    }

    func silenceCleared() {
        machine.handle(.silenceCleared)
        render()
    }

    var capture: IslandCapture { machine.capture }

    // MARK: Pointer

    /// A pointer event from the sensor (at rest) or the monitors (a shape shows).
    func pointer(
        _ kind: NotchHitTester.Event.Kind, _ pointer: NotchPointer, region hit: HoverGate.Region? = nil,
        sensorEntry: Bool = false
    ) {
        guard !snapshot.locked, !trackingNotchMenu else { return }
        // While only the membrane is drawn, the monitors' moves feed the membrane and the hit test only, never the
        // hover gate, and a click counts only inside the drawn swell (add-notch-membrane M6, review R3).
        if let hit, committed == nil, membraneDrawn {
            switch kind {
            case .moved, .dragged: membraneSample(pointer)
            case .leftDown: if hit == .target { membraneClick(pointer) }
            case .rightDown: if hit == .target { deps.secondaryClick(pointer.location) }
            }
            return
        }
        // The sensor's motion also feeds the membrane (M6): inside the housing c = 1 until Aware commits (M7).
        if hit == nil, committed == nil, kind == .moved || kind == .dragged { membraneSample(pointer) }
        let now = deps.clock()
        defer { scheduleHover(at: now) }
        let region = hit ?? region(of: pointer.location)
        switch kind {
        case .leftDown:
            click(pointer, region: region, at: now)
            return
        case .rightDown:
            if region == .target { deps.secondaryClick(pointer.location) }
            return
        case .moved, .dragged:
            break
        }
        guard let metrics = snapshot.metrics else { return }
        let y = metrics.top - pointer.location.y
        if hover.menuGuardActive && y - metrics.h >= HaloTokens.Island.gateMenuGuardDropPts {
            refreshMenuGuard(at: now, point: pointer.location)
        }
        switch committed {
        case .compactCapture?, .meetingCapture?:
            updateCaptureHover(kind, pointer, region: region, at: now)
            return
        default:
            break
        }
        let before = hover.phase
        let entering =
            before == .rest && !hover.armed && (!hover.menuGuardActive || sensorEntry)
            && region == .target && pointer.buttons == 0
        if entering { refreshMenuGuard(at: now, point: pointer.location, sensorEntry: sensorEntry) }
        let sample = HoverGate.Sample(
            time: now, location: CGPoint(x: pointer.location.x, y: y), region: region,
            pressedButtons: pointer.buttons)
        advanceHover(from: before, at: now, point: pointer.location, menuChecked: entering) {
            $0.pointerMoved(sample)
        }
        hovered = control(at: pointer.location)
        hoveredRow = row(at: pointer.location)
        syncNoticeHover(inside: region == .target, moved: true)
        hoverChanged(from: before, at: now)
    }

    /// Capture uses an entry/exit latch, not the dial's dwell. Growth is visual only outside the base target.
    private func updateCaptureHover(
        _ kind: NotchHitTester.Event.Kind, _ pointer: NotchPointer, region: HoverGate.Region, at now: TimeInterval
    ) {
        let inside =
            region == .target
            || (captureHovered && hitTester?.retainsCaptureHover(at: pointer.location) == true)
        guard inside != captureHovered else { return }
        if inside {
            guard kind == .moved, pointer.buttons == 0, menuAllowsReveal(at: now, point: pointer.location) else {
                return
            }
        }
        captureHovered = inside
        render(cause: .pointer)
    }

    /// Motion acquires a pause; the notice owns it even when a dwell disarms the reveal gate.
    private func syncNoticeHover(inside: Bool, moved: Bool = false) {
        guard let shown = notchNotice else { return }
        let paused = shown.pausedRemaining != nil
        let inside = inside && !hover.menuGuardActive
        if paused && !inside {
            deps.notices.setHovering(false)
        } else if moved && inside && hover.armed && shown.deadline != nil {
            deps.notices.setHovering(true)
        }
    }

    /// Shape and gap changes can end a pause, but a still pointer cannot acquire one.
    private func recheckNoticeHover() {
        guard notchNotice?.pausedRemaining != nil else { return }
        syncNoticeHover(inside: hitTester?.contains(deps.pointer().location) == true)
    }

    /// The pointer entered the housing sensor at rest.
    func reachedSensor() {
        onReachedSensor?()
        pointer(.moved, deps.pointer(), sensorEntry: true)
    }

    /// Check a possible reveal or reset. A sensor entry can reset without a sample below the housing.
    private func refreshMenuGuard(at now: TimeInterval, point: CGPoint, sensorEntry: Bool = false) {
        guard let metrics = snapshot.metrics else { return }
        let yBelowNotch = metrics.top - point.y - metrics.h
        hover.updateMenuGuard(
            menuOpen: deps.popUpMenuOnScreen(), yBelowNotch: yBelowNotch, sensorEntry: sensorEntry, at: now)
    }

    private func region(of point: CGPoint) -> HoverGate.Region {
        guard let metrics = snapshot.metrics else { return .outside }
        // The settled meeting takes no pointer of its own: the housing sensor reads it as at rest (D3).
        if let hitTester, committed != nil, committed != .rest, committed != .meetingSettled {
            return hitTester.region(at: point)
        }
        let housing = metrics.housing
        if housing.contains(point) { return .target }
        return housing.insetBy(dx: -10, dy: -10).contains(point) ? .keepZone : .outside
    }

    private func click(_ pointer: NotchPointer, region: HoverGate.Region, at now: TimeInterval) {
        if region == .target || hover.phase != .rest {
            guard menuAllowsReveal(at: now, point: pointer.location) else { return }
        }
        let expanded = committed?.isExpanded == true
        if expanded {
            guard region != .target || inExpandedBand(pointer.location) else { return }
            if legacyVisibleNotice?.form == .expanded {
                deps.notices.close()
            } else {
                hover.click(at: now)
            }
            render(cause: .pointer)
            return
        }
        guard region == .target else { return }
        if legacyVisibleNotice?.form == .compact {
            deps.notices.expand()
        } else {
            openedByClick = true
            hover.click(at: now)
        }
        render(cause: .pointer)
    }

    private func menuAllowsReveal(at now: TimeInterval, point: CGPoint) -> Bool {
        let before = hover.phase
        refreshMenuGuard(at: now, point: point)
        guard !hover.menuGuardActive else {
            hoverChanged(from: before, at: now)
            scheduleHover(at: now)
            return false
        }
        return true
    }

    /// The band beside the housing of an open dial or hub (y ≤ T, |x| > N/2), except the status figure.
    private func inExpandedBand(_ point: CGPoint) -> Bool {
        guard let metrics = snapshot.metrics, let local = hitTester?.local(point) else { return false }
        guard local.y <= metrics.t, abs(local.x) > metrics.n / 2 else { return false }
        return committedContent?.statusFigureButtonFrame?.contains(local) != true
    }

    /// The slot under the pointer, from the panel's tracking (never a SwiftUI hover handler, D10).
    private func control(at point: CGPoint) -> DialControlID? {
        guard let content = committedContent, let metrics = snapshot.metrics, let local = hitTester?.local(point)
        else { return nil }
        let slots: [DialSlot?]
        switch content.body {
        case .dial(let dial): slots = dial.slots
        case .notice: slots = content.noticeSlots
        case .none: return nil
        }
        let column = content.column
        let x = local.x + content.panelSize.width / 2 - column.x
        let y = local.y - metrics.t - NotchContentState.rowTop
        guard y >= 0, y <= 28 else { return nil }
        for (index, slot) in slots.enumerated() {
            guard let slot else { continue }
            let frame = content.controlSlotFrame(index)
            if x >= frame.x, x <= frame.x + frame.width { return slot.id }
        }
        return nil
    }

    /// The shelf row under the pointer, from the panel's tracking (D15).
    private func row(at point: CGPoint) -> String? {
        guard let content = committedContent, let metrics = snapshot.metrics, case .dial(let dial) = content.body,
            !dial.shelf.isEmpty, let local = hitTester?.local(point)
        else { return nil }
        let column = content.column
        let x = local.x + content.panelSize.width / 2 - column.x
        let y = local.y - metrics.t - NotchLayout.hubBase(withText: dial.text != nil)
        guard x >= 0, x <= column.width, y >= 0 else { return nil }
        let index = Int(y / HaloTokens.Island.shelfRow)
        return dial.shelf.indices.contains(index) ? dial.shelf[index].id : nil
    }

    private func hoverChanged(from before: HoverGate.Phase, at now: TimeInterval) {
        let after = hover.phase
        if after == .open, before == .aware || before == .rest {
            // A fresh dwell never inherits a previous dial's click or shortcut exemption.
            openedByClick = false
            if legacyVisibleNotice?.form == .compact {
                // A dwell over a compact notice opens the notice, not the dial.
                deps.notices.expand()
                hover.dismiss(at: now)
            }
        }
        if after != before || committedContent?.hoveredControl != hovered || committedContent?.hoveredRow != hoveredRow
        {
            render(cause: .pointer)
        }
    }

    /// Commit a prospective reveal only after a fresh menu check, including stationary dwell.
    private func advanceHover(
        from before: HoverGate.Phase, at now: TimeInterval, point: CGPoint, menuChecked: Bool = false,
        _ step: (inout HoverGate) -> Void
    ) {
        step(&hover)
        if !menuChecked, hover.phase != before, hover.phase == .aware || hover.phase == .open {
            refreshMenuGuard(at: now, point: point)
        }
    }

    /// Sleep to the next hover decision. A menu latch has no deadline; it waits for pointer events.
    private func scheduleHover(at now: TimeInterval) {
        let deadline: TimeInterval? =
            if !environment.notchShowsCapture || trackingNotchMenu {
                nil
            } else {
                hover.nextDeadline(at: now)
            }
        guard deadline != hoverWake else { return }
        hoverTask?.cancel()
        hoverTask = nil
        hoverWake = deadline
        guard let deadline else { return }
        let delay = max(0, deadline + 0.001 - deps.clock())
        hoverTask = dialWake(after: .seconds(delay), clock: deps.dialWakeClock) { host in
            host.hoverTask = nil
            host.hoverWake = nil
            host.hoverTick(at: host.deps.clock())
        }
    }

    private func dialWake(
        after delay: Duration, clock: some Clock<Duration>, action: @escaping @MainActor (IslandHost) -> Void
    ) -> Task<Void, Never> {
        let deadline = clock.now.advanced(by: delay)
        return Task { @MainActor [weak self] in
            try? await clock.sleep(until: deadline, tolerance: nil)
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }

    /// One tick with no pointer event.
    func hoverTick(at now: TimeInterval) {
        defer { scheduleHover(at: now) }
        guard environment.notchShowsCapture, !trackingNotchMenu, !hover.menuGuardActive, snapshot.metrics != nil else {
            return
        }
        let before = hover.phase
        let pointer = deps.pointer()
        let point = pointer.location
        if hover.armed, before == .rest || before == .aware, pointer.buttons != 0 {
            hover.dismiss(at: now)
        } else {
            advanceHover(from: before, at: now, point: point) { $0.tick(at: now) }
        }
        if notchNotice?.pausedRemaining != nil {
            syncNoticeHover(inside: hitTester?.contains(point) == true)
        }
        if before == .open || before == .hub, let deadline = hover.nextDeadline(at: now), now >= deadline {
            hover.pollTopEdge(outside: hitTester?.inKeepZone(point) != true, at: now)
        }
        hoverChanged(from: before, at: now)
    }

    #if DEBUG
        /// Observes the renderer's resources, not the policy table's expected state.
        var restCost: (eventMonitors: Int, displayLinkRunning: Bool, scheduledTimers: Int) {
            let timers = [
                readyTask, writingTask, gateTask, settleTask, hoverTask, elapsedTask, focusTask,
                copyTask, aiEditTask, downloadTask, previewExpiryTask, meetingSettleTask,
            ].compactMap { $0 }.filter { !$0.isCancelled }
            let liveCanvas = canvas as? LiveNotchCanvas
            let meterLinkRunning = liveCanvas.map { NotchWingMark.hasRunningDisplayLink(in: $0.panel.content.host) }
            return (
                hitTester?.eventMonitorCount ?? 0,
                liveCanvas?.hullLinkRunning == true || meterLinkRunning == true,
                timers.count + deps.notices.scheduledTimerCount
            )
        }
    #endif

    // MARK: Membrane (add-notch-membrane)

    /// The membrane gate's inputs from the snapshot and the environment (M10).
    private var membraneGateInputs: NotchMembrane.GateInputs {
        let fullScreen: NotchMembrane.FullScreen
        switch snapshot.fullScreenPending {
        case .activation?: fullScreen = .pendingAfterActivation
        case .spaceOrScreen?: fullScreen = .pendingAfterSpaceChange
        case nil:
            fullScreen = snapshot.fullScreen ? .fullScreen : snapshot.fullScreenUnconfirmed ? .unknown : .normal
        }
        return NotchMembrane.GateInputs(
            sensorOn: environment.sensorOn && snapshot.metrics != nil, openOnClick: snapshot.settings.openOnClick,
            menuBarAutoHides: snapshot.metrics.map { $0.m < $0.h } ?? false, fullScreen: fullScreen,
            reduceMotion: snapshot.reduceMotion)
    }

    /// Re-evaluates the gate after every frame: a close with a swell drawn clears it, and the approach window is in
    /// exactly while the gate is open and nothing is committed (M1, M10).
    private func syncMembraneGate() {
        let gate = NotchMembrane.gate(membraneGateInputs, wasOpen: membraneGateOpen)
        let wasOpen = membraneGateOpen
        membraneGateOpen = gate.isOpen
        if wasOpen, case .closed(let closing) = gate { dismissMembrane(closing) }
        guard let canvas else { return }
        let active = gate.isOpen && committed == nil
        if !active, holdApproachForFirstFrame { return }
        canvas.approachActive = active
    }

    /// One pointer sample from the approach window, the sensor or (while the swell is drawn) the monitors (M6).
    func membraneSample(_ pointer: NotchPointer) {
        guard membraneGateOpen, committed == nil, !snapshot.locked, let metrics = snapshot.metrics else { return }
        let now = deps.clock()
        let point = CGPoint(x: pointer.location.x - metrics.cx, y: metrics.top - pointer.location.y)
        membraneArmed = true
        membranePoint = point
        membraneSweep.record(point, at: now)
        switch membraneBand.sample(distance: NotchMembrane.distance(point, metrics: metrics)) {
        case .entry?:
            membraneMenu = .unread
        case .exit?:
            cancelMembraneMenuRead()
            membraneMenu = .unread
            if !membraneDrawn { removeMenuTrackingObserver() }
        case nil:
            break
        }
        // A held button blocks the swell until a fresh band entry (M9).
        if pointer.buttons != 0, membraneBand.inBand { membraneMenu = .blocked }
        let sweeping = membraneSweep.isSweep
        // The read and the menu-tracking observer wait until the sweep filter can judge the motion: its first sample,
        // at band entry or after a pause in the band, has no move of its own (M9, review round 5 F2, round 6 F2, F4).
        let reaching =
            membraneBand.inBand && membraneSweep.judgeable && !sweeping
            && NotchMembrane.closeness(point, metrics: metrics) > 0
        if reaching {
            addMenuTrackingObserver()
            if membraneMenu == .unread { readMembraneMenu() }
        }
        let target =
            membraneMenu == .allowed && membraneBand.inBand
            ? NotchMembrane.target(pointer: point, metrics: metrics, sweeping: sweeping)
            : NotchMembrane.zeroShape(
                metrics: metrics, swellX: membraneTarget?.swellX ?? 0)
        retargetMembrane(target, metrics: metrics, at: now)
    }

    /// The approach window's tracking area saw an exit: the hull panel and the sensor sit in front of it, so read
    /// the pointer once and let the distance decide (M6, "Leaving").
    func membraneExited() {
        membraneSample(deps.pointer())
    }

    /// A click inside the drawn swell opens the dial as a click on the housing does (M8).
    private func membraneClick(_ pointer: NotchPointer) {
        click(pointer, region: .target, at: deps.clock())
        scheduleHover(at: deps.clock())
    }

    /// Commits now, or keeps the target for the next hull frame when the last retarget was less than one display
    /// frame ago (M4).
    private func retargetMembrane(_ target: NotchShape, metrics: NotchMetrics, at now: TimeInterval) {
        let zero = target.swell == 0 && target.tilt == 0 && target.e == 0
        if !membraneDrawn {
            // Nothing drawn and nothing to draw: the hull panel stays out.
            guard !zero else { return }
        } else if target == membraneTarget {
            pendingMembraneTarget = nil
            return
        }
        if membraneDrawn, now - lastMembraneRetarget < Self.membraneFrame, canvas?.hullSettled == false {
            pendingMembraneTarget = target
            return
        }
        commitMembrane(target, metrics: metrics, at: now)
    }

    /// One display frame at 120 Hz.
    static let membraneFrame: TimeInterval = 1.0 / 120

    /// A membrane frame's content: no words, the Increase Contrast edge (M11), and the closing body while its fade
    /// runs.
    private func membraneContent(metrics: NotchMetrics) -> NotchContentState {
        var content = NotchContentState(
            metrics: metrics, shape: .rest, increaseContrast: snapshot.increaseContrast,
            lowerEdge: snapshot.increaseContrast, contentShown: false)
        content.membraneOnly = true
        if bodyFade == .rest, let fadingBody { content.body = fadingBody }
        return content
    }

    private func commitMembrane(_ target: NotchShape, metrics: NotchMetrics, at now: TimeInterval) {
        guard let canvas = canvas ?? (environment.notchDraws ? makeCanvas(metrics) : nil) else { return }
        let end = deps.signpost("membraneStep")
        defer { end() }
        // A closing body's settle task ends its fade and leaves the panel to the membrane; any other pending settle
        // task would order the panel out under the swell (M6), so it goes.
        if bodyFade != .rest {
            settleTask?.cancel()
            settleTask = nil
        }
        // Nothing is committed here, so the housing is the sensor's (M1, M7); a retract the pointer did not cause
        // left it out until its settle task, which may be gone now.
        canvas.sensorActive = environment.sensorOn
        pendingMembraneTarget = nil
        lastMembraneRetarget = now
        let content = membraneContent(metrics: metrics)
        membraneDrawn = true
        membraneTarget = target
        membraneCommits += 1
        canvas.commit(content, target: target, spring: .membrane, at: now)
        hitTester?.setShape(target, bands: NotchMembrane.excludedRects(metrics: metrics), metrics: metrics)
    }

    /// Every hull frame: a pending target is applied only while the membrane still owns the notch (M4, review 2
    /// F2); a settled zero shape orders the panel out (M6, review 2 F1).
    private func membraneHullFrame() {
        guard membraneDrawn, committed == nil, let metrics = snapshot.metrics else {
            pendingMembraneTarget = nil
            return
        }
        if let pending = pendingMembraneTarget {
            guard membraneGateOpen, membraneArmed else {
                pendingMembraneTarget = nil
                return
            }
            commitMembrane(pending, metrics: metrics, at: deps.clock())
            return
        }
        guard let target = membraneTarget, target.swell == 0, target.tilt == 0, target.e == 0,
            canvas?.hullSettled != false
        else { return }
        finishMembrane(metrics: metrics)
    }

    /// The zero shape settled: nothing is drawn any more.
    private func finishMembrane(metrics: NotchMetrics) {
        membraneDrawn = false
        membraneTarget = nil
        pendingMembraneTarget = nil
        // The panel leaves now, with any closing body still fading in it.
        settleTask?.cancel()
        settleTask = nil
        bodyFade = nil
        hitTester?.setShape(nil, bands: [], metrics: metrics)
        canvas?.orderOut()
        canvas?.sensorActive = environment.sensorOn && committed == nil
        if !membraneBand.inBand { removeMenuTrackingObserver() }
    }

    /// The target a pointer-caused exit from Aware or the dial lands on, or nil when the membrane has nothing to
    /// draw there (M6, review R5). The exit continues the entry that preceded Aware or the dial.
    private func membraneHandBackTarget(metrics: NotchMetrics) -> NotchShape? {
        guard membraneGateOpen, membraneArmed else {
            removeMenuTrackingObserver()
            return nil
        }
        let pointer = deps.pointer()
        let point = CGPoint(x: pointer.location.x - metrics.cx, y: metrics.top - pointer.location.y)
        membraneBand.resume(distance: NotchMembrane.distance(point, metrics: metrics))
        guard membraneBand.inBand else {
            // The observer stayed through Aware or the dial; the pointer has left the band with the exit.
            removeMenuTrackingObserver()
            return nil
        }
        membranePoint = point
        // The observer comes back with the exit whether or not the answer has arrived: an answer that arrives later
        // draws the swell with no entry edge to add it (M6, M9, review round 6 F1).
        addMenuTrackingObserver()
        // A button held through the exit, such as the click that closed the dial, blocks the swell until a fresh
        // band entry, as it does in a sample (M9, review round 7 F1).
        if pointer.buttons != 0 {
            cancelMembraneMenuRead()
            membraneMenu = .blocked
        }
        if membraneMenu == .unread { readMembraneMenu() }
        guard membraneMenu == .allowed else { return nil }
        let target = NotchMembrane.target(pointer: point, metrics: metrics)
        return target.swell > 0 || target.tilt != 0 ? target : nil
    }

    /// A committed shape takes over from the swell (the hotkey, Aware, a notice): the pending target is dropped, and
    /// a change the pointer did not cause disarms the membrane and removes the menu-tracking observer (M4, M6, M9).
    /// Aware or the dial that the pointer opened keeps an installed observer, so a menu opened beside the housing
    /// while it shows still blocks the swell its pointer-caused exit hands back to (review round 7 F1).
    private func yieldMembrane(byPointer: Bool) {
        pendingMembraneTarget = nil
        membraneDrawn = false
        membraneTarget = nil
        if !byPointer {
            removeMenuTrackingObserver()
            disarmMembrane()
        }
    }

    /// Until the next motion sample nothing can draw a swell, and the next sample in the band is a fresh entry.
    private func disarmMembrane() {
        membraneArmed = false
        membraneBand.reset()
        membraneSweep.reset()
        membraneMenu = .unread
        cancelMembraneMenuRead()
        pendingMembraneTarget = nil
    }

    /// The gate closed with a swell drawn (M10, review R8): clean up the monitors, the observer and the windows, then
    /// relax on the spring or remove at once.
    private func dismissMembrane(_ closing: NotchMembrane.Closing) {
        disarmMembrane()
        removeMenuTrackingObserver()
        guard membraneDrawn, let metrics = snapshot.metrics else { return }
        hitTester?.setShape(nil, bands: [], metrics: metrics)
        canvas?.ignoresMouseEvents = true
        let zero = NotchMembrane.zeroShape(metrics: metrics, swellX: membraneTarget?.swellX ?? 0)
        switch closing {
        case .retract:
            membraneTarget = zero
            canvas?.commit(membraneContent(metrics: metrics), target: zero, spring: .membrane, at: deps.clock())
        case .remove:
            canvas?.commit(membraneContent(metrics: metrics), target: zero, spring: nil, at: deps.clock())
            finishMembrane(metrics: metrics)
        }
    }

    /// `hideAll`: nothing may stay drawn or observed.
    private func clearMembrane() {
        disarmMembrane()
        removeMenuTrackingObserver()
        membraneDrawn = false
        membraneTarget = nil
    }

    /// The one off-main pop-up read per band entry (M9).
    private func readMembraneMenu() {
        membraneMenu = .reading
        membraneMenuGeneration += 1
        let generation = membraneMenuGeneration
        let read = deps.membranePopUpRead
        membraneMenuRead = Task { @MainActor [weak self] in
            let open = await read()
            guard let self, !Task.isCancelled, generation == self.membraneMenuGeneration,
                self.membraneMenu == .reading
            else { return }
            self.membraneMenuRead = nil
            self.membraneMenu = open ? .blocked : .allowed
            guard !open, let point = self.membranePoint, let metrics = self.snapshot.metrics else { return }
            // The answer arrived: draw for the latest sample, with no new motion needed. No drag event reaches Halo
            // before a swell is drawn, so a button pressed during the read is read here (M9, review round 6 F3).
            let location = CGPoint(x: point.x + metrics.cx, y: metrics.top - point.y)
            self.membraneSample(NotchPointer(location: location, buttons: self.deps.pointer().buttons))
        }
    }

    private func cancelMembraneMenuRead() {
        membraneMenuRead?.cancel()
        membraneMenuRead = nil
        membraneMenuGeneration += 1
    }

    private func addMenuTrackingObserver() {
        guard menuTrackingToken == nil else { return }
        menuTrackingToken = deps.menuTracking.add(.deliverImmediately) { [weak self] in self?.menuTrackingBegan() }
    }

    private func removeMenuTrackingObserver() {
        guard let token = menuTrackingToken else { return }
        menuTrackingToken = nil
        deps.menuTracking.remove(token)
    }

    /// Another app's menu began tracking: the swell relaxes at once and waits for a fresh band entry (M9).
    private func menuTrackingBegan() {
        guard let metrics = snapshot.metrics else { return }
        cancelMembraneMenuRead()
        membraneMenu = .blocked
        guard membraneDrawn, committed == nil else { return }
        let zero = NotchMembrane.zeroShape(metrics: metrics, swellX: membraneTarget?.swellX ?? 0)
        commitMembrane(zero, metrics: metrics, at: deps.clock())
    }

    #if DEBUG
        /// The membrane's resources, for the hosted tests.
        var membraneCost: (observer: Bool, readInFlight: Bool, inBand: Bool, armed: Bool) {
            (menuTrackingToken != nil, membraneMenuRead != nil, membraneBand.inBand, membraneArmed)
        }
    #endif

    // MARK: Keyboard (D17)

    /// "Show Halo Controls": opens the dial pinned; pressed again it opens the hub when the shelf is on, else it
    /// closes, and from the hub it closes. A dial the pointer opened is pinned instead; a compact notice expands, as a
    /// click would.
    func showControls() {
        guard environment.notchShowsCapture, !trackingNotchMenu else { return }
        let now = deps.clock()
        guard menuAllowsReveal(at: now, point: deps.pointer().location) else { return }
        if let visible = notchNotice {
            if visible.form == .compact { deps.notices.expand() } else { deps.notices.close() }
            render(cause: .state)
            return
        }
        let inputs = dialInputs(now: deps.date().timeIntervalSinceReferenceDate)
        let phase = hover.phase
        if phase == .rest || phase == .aware || (phase == .open && !hover.pinned) {
            hover.openPinned(at: now)
            openedByClick = true
            pinnedFocus = PinnedFocus(slots: DialCatalog.slots(for: inputs))
        } else if phase == .open, inputs.recentAvailable {
            hover.recentClicked(at: now)
        } else {
            hover.dismiss(at: now)
        }
        render(cause: .state)
    }

    /// A pinned dial's key from the session hot keys or the listen-only key tap: the arrows move the focus ring,
    /// Return runs the focused control, Esc and any other key close the dial.
    func dialKey(_ key: DialKey) {
        guard pinned, case .dial(let dial)? = committedContent?.body else { return }
        let now = deps.clock()
        var focus = pinnedFocus ?? PinnedFocus(slots: dial.slots)
        switch key {
        case .left: focus.move(.left, slots: dial.slots, shelfRows: dial.shelf.count)
        case .right: focus.move(.right, slots: dial.slots, shelfRows: dial.shelf.count)
        case .up: focus.move(.up, slots: dial.slots, shelfRows: dial.shelf.count)
        case .down: focus.move(.down, slots: dial.slots, shelfRows: dial.shelf.count)
        case .close:
            hover.dismiss(at: now)
            render(cause: .state)
            return
        case .activate:
            pinnedFocus = focus
            // Return waits out the same 300 ms as a click after the controls swap under the ring: a Return meant for
            // Stop, pressed as the meeting stops, must not start a dictation (add-notch-meetings D8).
            if let swappedAt = clickGate.swappedAt, now < swappedAt + BodyClickGate.swapDelay { return }
            switch focus.position {
            case .slot(let index)?:
                if dial.slots.indices.contains(index), let slot = dial.slots[index], slot.enabled {
                    perform(slot.action, transcriptSession: dial.transcriptSession)
                    return
                }
            case .shelfRow(let index)?:
                if dial.shelf.indices.contains(index) { deps.openRow(dial.shelf[index].id) }
            case nil:
                break
            }
        }
        pinnedFocus = focus
        render(cause: .state)
    }

    /// Another app became frontmost: a pinned dial unpins and closes (D17), for Macs without the key tap.
    func frontmostChanged() {
        guard hover.pinned else { return }
        hover.dismiss(at: deps.clock())
        render(cause: .state)
    }

    /// Release the dial's keys before it disappears or a notice takes its place. Dismissing the notice does not
    /// reopen the dial or reclaim the keys without fresh intent.
    private func syncPinned(at time: TimeInterval) {
        let displaced = hover.pinned && (!environment.notchShowsCapture || notchNotice != nil)
        if displaced { hover.dismiss(at: time) }
        let now = hover.pinned && (hover.phase == .open || hover.phase == .hub)
        if !now { pinnedFocus = nil }
        if now != pinned {
            pinned = now
            deps.dialPinned(now)
        }
        if displaced { syncConditions() }
    }

    // MARK: Dial actions

    /// A dial control was chosen.
    func perform(_ action: DialAction, transcriptSession: UUID? = nil) {
        guard bodyFade == nil else { return }
        let now = deps.clock()
        switch action {
        case .closeNotice(let presentationID):
            guard let presentationID, environment.notchDraws, notchNotice?.form == .expanded,
                committedContent?.noticePresentationID == presentationID
            else { return }
            deps.notices.closeCard(presentationID: presentationID, surface: .notch)
        case .notice(let notice, let presentationID):
            guard let presentationID, environment.notchDraws, notchNotice?.form == .expanded,
                committedContent?.noticePresentationID == presentationID
            else { return }
            deps.notices.actOnCard(notice, presentationID: presentationID, surface: .notch)
        case .toggleRecent:
            guard
                hover.phase == .hub
                    || (hover.phase == .open
                        && dialInputs(now: deps.date().timeIntervalSinceReferenceDate).recentAvailable)
            else { return }
            let opening = hover.phase == .open
            hover.recentClicked(at: now)
            render(cause: .pointer, openingRecent: opening)
            return
        case .showNoticeFigure(let notice):
            guard environment.notchShowsCapture,
                let content = committedContent, content.contentShown,
                case .dial(let dial) = content.body, dial.statusFigure?.action == action
            else { return }
            if notice.row == .b4 {
                guard !queue.conditions.dictationActive, case .download? = dial.statusFigure else { return }
                deps.notices.post(notice, surface: .notch)
            } else {
                guard queue.statusFigure(at: now) == notice else { return }
                deps.notices.showStatusFigure()
            }
        case .pasteLast, .copyLast, .pasteLastAsSpoken, .copyLastAsSpoken:
            guard let session = transcriptSession ?? snapshot.lastTranscript?.sessionID,
                canUseTranscript(session)
            else { return }
            let accepted = deps.perform(action)
            if action == .copyLast || action == .copyLastAsSpoken {
                if accepted {
                    confirmCopy(session: session, clock: deps.copyClock)
                } else {
                    stopCopyExpiry()
                    copyConfirmation = nil
                }
            }
        case .startMeeting, .stopMeeting, .recordOffer, .pauseMeeting, .resumeMeeting, .openMeeting, .showCaptions,
            .markMoment:
            // A click or Return from a dial drawn before a meeting started or stopped, or before the offered call
            // went away, must not act on what replaced it: Stop must never start a meeting, and nothing records in
            // the 300 ms after the controls swapped (add-notch-meetings D8, D9).
            guard case .dial(let dial)? = committedContent?.body,
                dial.slots.contains(where: { $0?.action == action && $0?.enabled == true })
            else { return }
            if let swappedAt = clickGate.swappedAt, now < swappedAt + BodyClickGate.swapDelay { return }
            let accepted = deps.perform(action)
            // Stop closes the dial, as Start dictation does: the rest dial would put Paste under the pointer while
            // the meeting saves. A Stop with no live meeting to stop (just after a sleep stop) leaves it open.
            if action == .stopMeeting, accepted { hover.dismiss(at: now) }
        case .showMore, .chooseMicrophone:
            // The tool's synchronous AppKit menu tracks in a nested run loop. Keep its anchor alive.
            trackingNotchMenu = true
            defer { trackingNotchMenu = false }
            _ = deps.perform(action)
        default:
            _ = deps.perform(action)
            if case .startDictation = action { hover.dismiss(at: now) }
        }
        render(cause: .pointer)
    }

    /// An accepted Copy Last, including from the status menu, confirms the dial's Copy control (issue #92).
    func noteAcceptedCopy(session: UUID) {
        confirmCopy(session: session, clock: deps.copyClock)
        render()
    }

    /// Copy confirms the accepted session for the shared interval (D12).
    private func confirmCopy(session: UUID, clock: some Clock<Duration>) {
        let deadline = clock.now.advanced(by: DictationsCopy.confirmationDuration)
        stopCopyExpiry()
        copyConfirmation = (
            session, { clock.now < deadline }, { try await clock.sleep(until: deadline, tolerance: nil) }
        )
    }

    private func syncCopyExpiry() {
        guard let copyConfirmation, committedContent?.contentShown == true,
            case .dial(let dial)? = committedContent?.body,
            dial.transcriptSession == copyConfirmation.session,
            dial.slots.contains(where: { $0?.id == .copy && $0?.symbol == "checkmark" })
        else {
            stopCopyExpiry()
            if let copyConfirmation, !copyConfirmation.isUnexpired() { self.copyConfirmation = nil }
            return
        }
        // A deadline that passed during commit still needs to repaint the displayed checkmark.
        guard copyTask == nil else { return }
        copyTask = Task { @MainActor [weak self] in
            try? await copyConfirmation.waitForExpiry()
            guard let self, !Task.isCancelled else { return }
            self.copyTask = nil
            self.copyConfirmation = nil
            self.render()
        }
    }

    private func stopCopyExpiry() {
        copyTask?.cancel()
        copyTask = nil
    }

    /// Undo or Redo AI Edit ran (D13): the dial's meta row says what Paste and Copy now use, for 4 s.
    func confirmAIEdit(session: UUID, undone: Bool) {
        aiEditConfirmation = (session, undone, deps.date().timeIntervalSinceReferenceDate + Self.aiEditConfirmationLife)
        aiEditTask?.cancel()
        aiEditTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.aiEditConfirmationLife))
            guard let self, !Task.isCancelled else { return }
            self.aiEditTask = nil
            self.aiEditConfirmation = nil
            self.render()
        }
        render()
    }

    static let aiEditConfirmationLife: TimeInterval = 4

    /// The meta row's confirmation while it lasts, else nil.
    var aiEditMeta: NotchContentState.Meta? {
        guard let confirmation = aiEditConfirmation,
            snapshot.lastTranscript?.sessionID == confirmation.session,
            deps.date().timeIntervalSinceReferenceDate < confirmation.until
        else { return nil }
        return .aiEdit(undone: confirmation.undone)
    }

    /// The recent dictations cache refreshed (D15). Drawn only when the hub shows; nothing is read here.
    func setShelf(_ rows: [NotchShelfRow]) {
        guard rows != shelfRows else { return }
        if bodyFade != nil { hideAll() }
        shelfRows = rows
        render()
    }

    /// The shelf follows the dictation model's copied rows. A row keeps its checkmark after hover leaves, until
    /// that model's timer drops the id.
    func setShelfCopied(_ ids: Set<String>) {
        guard ids != shelfCopied else { return }
        shelfCopied = ids
        guard hover.phase == .hub else { return }
        render()
    }

    /// The user deleted the last dictation (D14): its words and Paste, Copy and Paste as Spoken leave the dial.
    func lastDictationDeleted(_ session: UUID) {
        if bodyFade != nil { hideAll() }
        deletedSession = session
        if snapshot.lastTranscript?.sessionID == session {
            snapshot.lastTranscript = nil
            snapshot.hallmark = nil
            if copyConfirmation?.session == session {
                stopCopyExpiry()
                copyConfirmation = nil
            }
            aiEditConfirmation = nil
        }
        render()
    }

    /// The global point under a dial slot's left edge, where its menu pops up (D12); nil when no dial shows.
    func anchor(of id: DialControlID) -> CGPoint? {
        guard let content = committedContent, let metrics = snapshot.metrics, case .dial(let dial) = content.body,
            let index = dial.slots.firstIndex(where: { $0?.id == id })
        else { return nil }
        let x = content.column.x + DialCatalog.slotFrame(index).x - content.panelSize.width / 2
        let y = metrics.t + NotchContentState.rowTop + 28 + 4
        return CGPoint(x: metrics.cx + x, y: metrics.top - y)
    }

    // MARK: Rendering

    private enum Cause {
        case state, pointer, hotkey, landing
    }

    private func render(cause: Cause = .state, openingRecent: Bool = false) {
        let now = deps.clock()
        defer {
            syncCopyExpiry()
            scheduleHover(at: now)
            syncToastCue()
            syncMembraneGate()
            onRender?()
        }
        if hover.phase == .hub {
            let inputs = dialInputs(now: deps.date().timeIntervalSinceReferenceDate)
            if !inputs.recentAvailable {
                hover.recentClicked(at: now)
                hoveredRow = nil
                if case .shelfRow? = pinnedFocus?.position {
                    pinnedFocus = PinnedFocus(slots: DialCatalog.slots(for: inputs))
                }
            }
        }
        syncConditions()
        syncPinned(at: now)
        let env = environment
        deps.status?.setPresentingBadge(env.presenting)
        guard env.notchDraws, let metrics = snapshot.metrics else {
            presentingHintOpen = false
            hideAll()
            deps.bar?.setPresentation(env.bar, meetingOnNotch: env.meetingOnNotch)
            syncNoticeHover(inside: false)
            return
        }
        deps.bar?.setPresentation(env.bar, meetingOnNotch: env.meetingOnNotch)
        let canvas = self.canvas ?? makeCanvas(metrics)
        // The settled meeting keeps the housing sensor, the one way back to its dial: this line runs on every render,
        // including one that returns below with nothing to commit (add-notch-meetings D3).
        canvas.sensorActive = env.sensorOn && (committed == nil || committed == .meetingSettled)
        let shape = shapeState(env: env)
        if bodyFade != nil, cause == .hotkey || !env.notchShowsCapture {
            // A new capture or privacy boundary must not inherit a closing body.
            hideAll()
        }
        switch shape {
        case .dial(withText: true), .hub(_, withText: true):
            schedulePreviewExpiry(at: openedByClick ? nil : snapshot.lastTranscript.map(transcriptPreviewDeadline))
        default:
            schedulePreviewExpiry(at: nil)
        }
        if bodyFade == .compact, !shape.isExpanded { return }
        switch shape {
        case .compactCapture, .meetingCapture: break
        default: captureHovered = false
        }
        updatePresentingHint(shape)
        switch shape {
        case .dial, .capturingDial, .hub: break
        default: stopDownloadSampling()
        }
        guard shape != .rest else {
            retractToRest(canvas, metrics: metrics, now: now, cause: cause)
            return
        }
        if !shape.isExpanded, cause != .hotkey, env.notchShowsCapture,
            let outgoing = committedContent, outgoing.shape.isExpanded
        {
            retractToCompact(canvas, from: outgoing, to: shape, now: now, cause: cause)
            return
        }
        let from = committed
        let open = shape.isExpanded && from?.isExpanded != true
        let endSignpost: (@MainActor () -> Void)?
        if openingRecent, case .hub(let rows, _) = shape, rows > 0, from != shape {
            endSignpost = deps.signpost("notchHubOpen")
        } else if open, cause == .pointer, notchNotice == nil {
            endSignpost = deps.signpost("notchOpen")
        } else {
            endSignpost = nil
        }
        var content = contentState(shape: shape, metrics: metrics, now: now)
        content.animatesBodyEntrance = shape.isExpanded
        // A meeting shape that stays while Halo is hidden or shown again still changes what takes the pointer (D6).
        let takesPointer = Self.takesPointer(shape, env: env)
        guard shape != from || content != committedContent || takesPointer != hitTesting else { return }
        // A compact destination is logical during the fade, but its content and hit path are not installed yet.
        let shapeChanged = from != shape || committedContent?.metrics != metrics
        let target = NotchLayout.target(shape, metrics: metrics)
        let spring = shapeChanged ? springFor(from: from ?? .rest, to: shape, cause: cause) : nil

        updateClickGate(from: from, to: shape, content: content, now: now)
        if shapeChanged {
            settleTask?.cancel()
            bodyFade = nil
        }
        canvas.sensorActive = shape == .meetingSettled && env.sensorOn
        yieldMembrane(byPointer: cause == .pointer)
        canvas.commit(content, target: target, spring: spring, at: now)
        if let endSignpost {
            deps.flush()
            endSignpost()
        }
        if open, cause == .pointer { hapticForHoverOpen(shape, now: now) }
        if from != shape {
            let byPointer = cause == .pointer
            hover.shapeChanged(to: gateContent(shape), byPointer: byPointer, at: now)
        }
        committed = shape
        committedContent = content
        deps.gapsPeriodic(Self.isCompact(shape) && takesPointer)
        if shapeChanged || takesPointer != hitTesting {
            let clickShape: NotchShape? =
                switch shape {
                case .compactCapture(hovered: true, let command):
                    NotchLayout.target(.compactCapture(hovered: false, command: command), metrics: metrics)
                case .meetingCapture(hovered: true):
                    NotchLayout.target(.meetingCapture(hovered: false), metrics: metrics)
                default:
                    nil
                }
            if takesPointer {
                hitTester?.setShape(
                    target,
                    bands: NotchLayout.coveredBands(shape, gapL: gapL, gapR: gapR, metrics: metrics),
                    metrics: metrics, clickShape: clickShape)
            } else {
                // The settled dot and a hidden Halo's meeting are click-through: no monitors, no hit path (D3, D6).
                hitTester?.setShape(nil, bands: [], metrics: metrics)
            }
            hitTesting = takesPointer
            if shapeChanged { armSettle(spring) }
        }
        recheckNoticeHover()
        canvas.acceptsBodyClicks = clickGate.accepts(at: now, reveal: reveal(content))
    }

    /// A new toast while the notch draws a shape plays the cue once (add-app-notification-toasts D9). At rest the
    /// notch draws nothing beside the housing, so a toast then has no cue; a toast that only moves between windows
    /// keeps its presentation and does not cue again.
    private func syncToastCue() {
        guard deps.notices.usesToasts else { return }
        let id = queue.visible?.presentationID
        guard id != cuedPresentationID else { return }
        cuedPresentationID = id
        guard id != nil, let canvas, canvas.isShown, let committed, committed != .rest, environment.notchDraws
        else { return }
        canvas.playToastCue(highContrast: snapshot.increaseContrast)
    }

    /// The first dial ever opened shows "Presenting? <chord> hides Halo" as its meta row until it closes, once
    /// ever and only with the chord bound (D8); later opens show the meta row.
    private func updatePresentingHint(_ shape: NotchShapeState) {
        func isDial(_ shape: NotchShapeState?) -> Bool {
            switch shape {
            case .dial?, .capturingDial?, .hub?: true
            default: false
            }
        }
        guard isDial(shape) else {
            presentingHintOpen = false
            return
        }
        if case .hub = shape { return }
        guard !isDial(committed), !snapshot.presentingHintShown, snapshot.presentingChord != nil else { return }
        presentingHintOpen = true
        snapshot.presentingHintShown = true
        deps.presentingHintSeen()
    }

    /// One generic haptic when a hover, not a click, opens the dial while nothing captures and no button is down,
    /// at most once per 0.5 s, only with "Trackpad feedback when the notch opens" on (O12; v1's trackpad haptic).
    private func hapticForHoverOpen(_ shape: NotchShapeState, now: TimeInterval) {
        guard case .dial = shape, !openedByClick, snapshot.settings.trackpadFeedback,
            !Self.capturing(snapshot.state), deps.pointer().buttons == 0
        else { return }
        if let hapticAt, now - hapticAt < 0.5 { return }
        hapticAt = now
        deps.haptic()
    }

    private func makeCanvas(_ metrics: NotchMetrics) -> NotchCanvas {
        let actions = NotchContentActions(
            perform: { [weak self] action in MainActor.assumeIsolated { self?.perform(action) } },
            openRow: { [weak self] id in
                MainActor.assumeIsolated {
                    guard let self, self.bodyFade == nil else { return }
                    self.deps.openRow(id)
                }
            },
            copyRow: { [weak self] id in
                MainActor.assumeIsolated {
                    guard let self, self.canCopyShelfRow(id) else { return }
                    self.deps.copyRow(id) { [weak self] in self?.canCopyShelfRow(id) == true }
                }
            },
            performTranscript: { [weak self] action, session in
                MainActor.assumeIsolated {
                    self?.perform(action, transcriptSession: session)
                }
            })
        let canvas = deps.makeCanvas(metrics, actions)
        self.canvas = canvas
        let tester = NotchHitTester(target: canvas, pointer: deps.pointer, monitors: deps.monitors)
        canvas.observeHullFrames { [weak tester, weak self] in
            tester?.retest()
            self?.membraneHullFrame()
        }
        tester.onEvent = { [weak self] event, region in self?.pointer(event.kind, event.pointer, region: region) }
        hitTester = tester
        Self.logMetrics(metrics)
        return canvas
    }

    private func canCopyShelfRow(_ id: String) -> Bool {
        guard bodyFade == nil, let content = committedContent, content.contentShown,
            case .hub = content.shape, case .dial(let dial) = content.body
        else { return false }
        // Copy is available through accessibility even when the hover button is not shown.
        return dial.shelf.contains { $0.id == id && $0.accessibilityActions.contains("Copy") }
    }

    /// Retracts to the housing and orders the panel out when it settles; at rest only the sensor stays.
    private func retractToRest(_ canvas: NotchCanvas, metrics: NotchMetrics, now: TimeInterval, cause: Cause) {
        // The closed body has no click gate to refresh.
        gateTask?.cancel()
        gateTask = nil
        guard let from = committed else {
            canvas.sensorActive = environment.sensorOn
            return
        }
        // A pointer-caused exit with the pointer in the band hands back to the membrane (M6, M7, review R5).
        let handBack = cause == .pointer ? membraneHandBackTarget(metrics: metrics) : nil
        if cause != .pointer {
            disarmMembrane()
            removeMenuTrackingObserver()
        }
        let spring = handBack != nil ? IslandSpring.detent : springFor(from: from, to: .rest, cause: cause)
        let outgoing = committedContent
        hover.shapeChanged(to: .none, byPointer: cause == .pointer, at: now)
        clickGate.openStarted = nil
        clickGate.closeAt = now
        canvas.acceptsBodyClicks = false
        committed = nil
        committedContent = nil
        deps.gapsPeriodic(false)
        settleTask?.cancel()
        settleTask = nil
        if let handBack {
            // The membrane owns the panel from here: its hit shape, the sensor in front, no settle task (F1). The
            // hand-back has already added the menu-tracking observer back.
            hitTester?.setShape(handBack, bands: NotchMembrane.excludedRects(metrics: metrics), metrics: metrics)
            canvas.sensorActive = environment.sensorOn
            membraneDrawn = true
            membraneTarget = handBack
        } else {
            hitTester?.setShape(nil, bands: [], metrics: metrics)
        }
        hitTesting = false
        let rest = handBack ?? NotchLayout.target(.rest, metrics: metrics)
        let fadeBody = from.isExpanded && cause != .hotkey && environment.notchShowsCapture
        bodyFade = fadeBody ? .rest : nil
        // Ordinary close lets the outgoing fade run for 40 ms before retargeting the hull (D9).
        let lead: TimeInterval = fadeBody ? (snapshot.reduceMotion ? HaloTokens.Motion.reduceMotionFade : 0.04) : 0
        var leaving = outgoing ?? NotchContentState(metrics: metrics, shape: from)
        leaving.reduceMotion = snapshot.reduceMotion
        if cause == .landing, case .compactCapture = from, spring != nil {
            leaving.fadesReadyWings = true
        } else {
            leaving.leading = nil
            leaving.trailing = nil
        }
        leaving.meetingDot = nil
        leaving.accessibilityValue = ""
        leaving.contentShown = false
        if !fadeBody { leaving.body = .none }
        fadingBody = fadeBody ? leaving.body : nil
        if handBack != nil {
            leaving.membraneOnly = true
            leaving.lowerEdge = snapshot.increaseContrast
        }
        if fadeBody {
            canvas.commit(leaving, target: NotchLayout.target(from, metrics: leaving.metrics), spring: nil, at: now)
        } else {
            canvas.commit(leaving, target: rest, spring: spring, at: now)
        }
        let delay = settleDelay(spring)
        let retractAt = ContinuousClock.now + .seconds(lead)
        if handBack != nil, !fadeBody { return }
        let membraneCommitsAtRetract = membraneCommits
        settleTask = Task { @MainActor [weak self] in
            if fadeBody {
                try? await Task.sleep(until: retractAt, clock: .continuous)
                guard let self, !Task.isCancelled, self.committed == nil else { return }
                // With Reduce Motion the old body fades in place, then the panel orders out without a spring. A
                // membrane commit during the lead already retargeted the hull and carries the body (M6).
                if let spring, self.membraneCommits == membraneCommitsAtRetract {
                    canvas.commit(leaving, target: self.membraneTarget ?? rest, spring: spring, at: self.deps.clock())
                }
            }
            if !fadeBody || spring != nil { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled, self.committed == nil else { return }
            self.settleTask = nil
            self.bodyFade = nil
            if self.membraneDrawn {
                // The membrane orders the panel out itself once its swell settles (add-notch-membrane M6, review 2
                // F1); the faded body leaves its frame, on the same target, so the hull keeps its motion.
                if let target = self.membraneTarget, fadeBody {
                    canvas.commit(
                        self.membraneContent(metrics: metrics), target: target, spring: .membrane,
                        at: self.deps.clock())
                }
                return
            }
            canvas.orderOut()
            canvas.sensorActive = self.environment.sensorOn
        }
    }

    /// End input now, keep the outgoing controls mounted for their fade, and retarget the still-moving hull
    /// after the lead. Re-read the compact destination rather than replaying stale capture or notice state.
    private func retractToCompact(
        _ canvas: NotchCanvas, from outgoing: NotchContentState, to shape: NotchShapeState,
        now: TimeInterval, cause: Cause
    ) {
        let metrics = outgoing.metrics
        gateTask?.cancel()
        gateTask = nil
        settleTask?.cancel()
        clickGate = BodyClickGate()
        clickGate.closeAt = now
        canvas.acceptsBodyClicks = false
        hitTester?.setShape(nil, bands: [], metrics: metrics)
        hitTesting = false
        hover.shapeChanged(to: gateContent(shape), byPointer: cause == .pointer, at: now)
        yieldMembrane(byPointer: cause == .pointer)
        committed = shape
        committedContent = nil
        bodyFade = .compact
        deps.gapsPeriodic(false)

        var leaving = outgoing
        leaving.reduceMotion = snapshot.reduceMotion
        leaving.accessibilityValue = ""
        leaving.contentShown = false
        canvas.commit(leaving, target: NotchLayout.target(outgoing.shape, metrics: metrics), spring: nil, at: now)

        let start = ContinuousClock.now
        let fade = leaving.reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.contentOut
        settleTask = Task { @MainActor [weak self] in
            if !leaving.reduceMotion {
                try? await Task.sleep(until: start + .milliseconds(40), clock: .continuous)
                guard let self, !Task.isCancelled else { return }
                let next = self.shapeState(env: self.environment)
                let spring = self.springFor(from: outgoing.shape, to: next, cause: cause)
                canvas.commit(
                    leaving, target: NotchLayout.target(next, metrics: metrics), spring: spring,
                    at: self.deps.clock())
            }
            try? await Task.sleep(until: start + .seconds(fade), clock: .continuous)
            guard let self, !Task.isCancelled else { return }
            self.settleTask = nil
            self.bodyFade = nil
            self.render()
        }
        recheckNoticeHover()
    }

    private func hideAll() {
        clearMembrane()
        stopDownloadSampling()
        stopCopyExpiry()
        schedulePreviewExpiry(at: nil)
        captureHovered = false
        bodyFade = nil
        settleTask?.cancel()
        settleTask = nil
        deps.gapsPeriodic(false)
        canvas?.acceptsBodyClicks = false
        canvas?.ignoresMouseEvents = true
        canvas?.orderOut()
        canvas?.sensorActive = false
        committed = nil
        committedContent = nil
        hitTester?.setShape(nil, bands: [], metrics: snapshot.metrics ?? .thisMac)
        hitTesting = false
    }

    /// How long a shape change takes to settle: the spring's duration with a margin, or Reduce Motion's `wind`
    /// cross-fade, so the panel never orders out under a fade.
    private func settleDelay(_ spring: IslandSpring?) -> TimeInterval {
        if let spring { return spring.duration * 1.2 }
        return snapshot.reduceMotion ? HaloTokens.Motion.wind : 0
    }

    /// The settled shape: the static shadow fades in and the still pointer is re-tested.
    private func armSettle(_ spring: IslandSpring?) {
        let delay = settleDelay(spring)
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.settleTask = nil
            self.canvas?.settle()
            self.hitTester?.retest()
        }
    }

    private func updateClickGate(
        from: NotchShapeState?, to shape: NotchShapeState, content: NotchContentState, now: TimeInterval
    ) {
        if shape.isExpanded, from?.isExpanded != true {
            clickGate = BodyClickGate()
            clickGate.openStarted = now
        } else if shape.isExpanded, let old = committedContent, Self.swapsControls(from: old, to: content) {
            clickGate.swappedAt = now
            canvas?.acceptsBodyClicks = false
        }
        gateTask?.cancel()
        gateTask = nil
        let opens = [
            clickGate.openStarted.map { $0 + BodyClickGate.openDelay },
            clickGate.swappedAt.map { $0 + BodyClickGate.swapDelay },
        ].compactMap { $0 }.filter { $0 > now }
        guard let at = opens.max() else { return }
        gateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(at - now + 0.001))
            guard let self, !Task.isCancelled else { return }
            self.gateTask = nil
            guard let content = self.committedContent else { return }
            self.canvas?.acceptsBodyClicks = self.clickGate.accepts(at: self.deps.clock(), reveal: self.reveal(content))
            self.hitTester?.retest()
        }
    }

    private static func swapsControls(from old: NotchContentState, to new: NotchContentState) -> Bool {
        switch (old.body, new.body) {
        case (.dial(let oldDial), .dial(let newDial)):
            // Compare what each slot does, not its timer, caption, hover state or glyph.
            return oldDial.slots.map { $0?.action } != newDial.slots.map { $0?.action }
        case (.notice(let oldNotice), .notice(let newNotice)):
            return old.noticePresentationID != new.noticePresentationID
                || oldNotice.action?.effect != newNotice.action?.effect
        case (.none, .none):
            return false
        default:
            return true
        }
    }

    private func reveal(_ content: NotchContentState) -> IslandReveal {
        switch content.body {
        case .none: .closed
        case .notice: .notice
        case .dial: .open
        }
    }

    /// A compact wing or Aware: the shapes whose covered bands the periodic gaps read keeps fresh (D6).
    static func isCompact(_ shape: NotchShapeState) -> Bool {
        switch shape {
        case .compactCapture, .compactNotice, .aware, .meeting, .meetingCapture: true
        case .rest, .notice, .dial, .capturingDial, .hub, .meetingSettled: false
        }
    }

    /// Whether the shape takes the pointer through the hit tester: not the settled meeting, whose only pointer is the
    /// housing sensor (D3), and no meeting shape while Halo is hidden, which opens nothing (D6).
    static func takesPointer(_ shape: NotchShapeState, env: NotchEnvironment) -> Bool {
        switch shape {
        case .meetingSettled: false
        case .meeting, .meetingCapture: env.notchShowsCapture
        default: true
        }
    }

    private func gateContent(_ shape: NotchShapeState) -> HoverGate.Content {
        switch shape {
        case .compactNotice: .compactNotice
        case .compactCapture, .aware(notice: true), .meeting, .meetingCapture: .compact
        case .notice: .expandedNotice
        case .rest, .aware, .dial, .capturingDial, .hub, .meetingSettled: .none
        }
    }

    // MARK: Scene

    private var wingsOut: Bool {
        switch machine.capture {
        case .warming, .listening, .paused, .writing, .ready: environment.notchShowsCapture
        case .rest, .hidden: false
        }
    }

    private var notchNotice: NoticeQueue.Shown? {
        guard let visible = legacyVisibleNotice, visible.surface == .notch else { return nil }
        return visible
    }

    private var legacyVisibleNotice: NoticeQueue.Shown? {
        deps.notices.usesToasts ? nil : queue.visible
    }

    private var notchAwareNotice: HaloNotice? {
        deps.notices.usesToasts ? nil : queue.awareNotice
    }

    /// The one shape for this frame (report 17 §3): a notice first, then the hub or dial, the capture wings, Aware.
    private func shapeState(env: NotchEnvironment) -> NotchShapeState {
        if let notice = notchNotice {
            if notice.form == .expanded { return .notice(width: Self.noticeWidth(notice.notice)) }
            return .compactNotice(hovered: hover.acknowledging)
        }
        // Hidden for an hour or until relaunch: the settled meeting, or its full form while the status item, the
        // only other place that says a meeting records, is hidden behind the housing (D2, D6).
        if meeting.isOpen, env.notchDraws, !env.notchShowsCapture {
            return statusItemHidden ? .meeting : .meetingSettled
        }
        guard env.notchShowsCapture else { return .rest }
        switch hover.phase {
        case .hub:
            return .hub(
                rows: fittedShelfRowCount,
                withText: dialText(now: deps.date().timeIntervalSinceReferenceDate) != nil)
        case .open:
            // The meeting's dial is the short one, with the mark, dot and timer in the wings (D1, D8).
            if wingsOut || meeting.isOpen { return .capturingDial }
            return .dial(withText: dialText(now: deps.date().timeIntervalSinceReferenceDate) != nil)
        case .aware, .rest:
            if wingsOut {
                if meeting.isOpen { return .meetingCapture(hovered: captureHovered) }
                return .compactCapture(hovered: captureHovered, command: snapshot.isCommand)
            }
            if meeting.isOpen {
                // The full form for 10 s after a boundary, while the pointer holds the notch aware, and for the whole
                // meeting while the status item is hidden; otherwise the dot (D2).
                if meetingFullUntil != nil || hover.phase == .aware || statusItemHidden { return .meeting }
                return .meetingSettled
            }
            if hover.phase == .aware { return .aware(notice: notchAwareNotice != nil) }
            return .rest
        }
    }

    /// The meeting's mark for the leading wing: the bar's meeting rendition with the louder track's level read live
    /// by the wing (D1). Its time is left at zero so a ticking timer does not redraw the mark.
    static func meetingMark(_ meeting: MeetingPresence, reduceMotion: Bool) -> NotchContentState.Leading? {
        guard let phase = meeting.phase else { return nil }
        let state: MeetingBarState =
            switch phase {
            case .recording: .recording(elapsed: 0, level: FloatingBarMotion.stoppedLevelDBFS)
            case .paused: .paused(elapsed: 0)
            }
        return .live(FloatingBarReducer.meeting(.hidden, state, reduceMotion: reduceMotion))
    }

    static func meetingDot(_ meeting: MeetingPresence) -> NotchContentState.MeetingDot? {
        switch meeting.phase {
        case .recording?: .recording
        case .paused?: .paused
        case nil: nil
        }
    }

    private func contentState(shape: NotchShapeState, metrics: NotchMetrics, now: TimeInterval) -> NotchContentState {
        var state = NotchContentState(
            metrics: metrics, shape: shape, hoveredControl: hovered, hoveredRow: hoveredRow,
            focus: pinnedFocus?.position, increaseContrast: snapshot.increaseContrast,
            reduceMotion: snapshot.reduceMotion, lowerEdge: lowerEdge(shape, metrics: metrics),
            accessibilityValue: accessibilityValue())
        if let shown = notchNotice {
            let notice = shown.notice
            state.leading = .still(badge: notice.role)
            if shown.form == .compact, hover.acknowledging {
                state.trailing = .symbol("chevron.down")
            } else {
                state.trailing = notice.trailing.map(Self.trailing)
            }
            if shown.form == .expanded {
                state.body = .notice(notice)
                state.noticePresentationID = shown.presentationID
            }
            return state
        }
        switch shape {
        case .aware(notice: true):
            if let notice = notchAwareNotice {
                state.leading = .still(badge: notice.role)
                state.trailing = notice.trailing.map(Self.trailing)
            }
        case .compactCapture(let hovered, _), .meetingCapture(let hovered):
            state.leading = .live(wing)
            state.warmingSince = machine.capture == .warming ? elapsedStartedAt : nil
            state.trailing = captureReading()
            state.trailingLifted = hovered && machine.capture != .paused
            state.meetingDot = Self.meetingDot(meeting)
        case .meeting:
            state.leading = Self.meetingMark(meeting, reduceMotion: snapshot.reduceMotion)
            state.trailing = .text(meeting.timerText)
            state.meetingDot = Self.meetingDot(meeting)
        case .meetingSettled:
            state.meetingDot = Self.meetingDot(meeting)
        case .dial, .capturingDial, .hub:
            if wingsOut {
                state.leading = .live(wing)
                state.warmingSince = machine.capture == .warming ? elapsedStartedAt : nil
                state.trailing = captureReading()
            } else if let mark = Self.meetingMark(meeting, reduceMotion: snapshot.reduceMotion) {
                // The meeting's dial shows the mark, dot and timer in the wings (D1).
                state.leading = mark
                state.trailing = .text(meeting.timerText)
            } else {
                state.leading = .still(badge: nil)
            }
            state.meetingDot = Self.meetingDot(meeting)
            state.body = .dial(dial(shape: shape))
        case .rest, .aware, .notice, .compactNotice:
            break
        }
        return state
    }

    static func trailing(_ trailing: HaloNotice.Trailing) -> NotchContentState.Trailing {
        switch trailing {
        case .symbol(let name): .symbol(name)
        case .figure(let text): .text(text)
        }
    }

    /// The capture wing's one reading (report 17 §3.2, S2 to S7).
    private func captureReading() -> NotchContentState.Trailing? {
        let timer = TimerFormat.dictation(Int(machine.elapsed))
        if snapshot.isCommand, [.warming, .listening, .writing].contains(machine.capture),
            machine.destination != .noInput
        {
            return .text(FloatingBarModel.commandLabel)
        }
        switch machine.capture {
        case .warming, .listening:
            switch machine.destination {
            // With more than one language the code says more than the text cursor. A missing field or microphone keeps
            // its own symbol, because it reports a problem (add-writing-styles-and-languages D7).
            case .field:
                if let language = snapshot.language { return .text(language.code) }
                return .symbol("character.cursor.ibeam")
            case .tray: return .symbol("tray.and.arrow.down")
            case .noInput: return .symbol("mic.slash")
            case .timer: return .text(timer)
            case .pending, .unknown, .figure, .empty: return nil
            }
        case .paused, .writing:
            return .text(timer)
        case .ready:
            guard snapshot.settings.showLatency, let latency = latencySeconds() else { return nil }
            return .text(TimerFormat.latency(latency))
        case .rest, .hidden:
            return nil
        }
    }

    private func dial(shape: NotchShapeState) -> NotchContentState.Dial {
        let date = deps.date().timeIntervalSinceReferenceDate
        if downloadSampleAt == nil { sampleDownload() }
        let inputs = dialInputs(now: date)
        let noticeFigure = deps.notices.usesToasts ? nil : queue.statusFigure(at: deps.clock())
        let figure = noticeFigure.map(StatusFigure.notice) ?? download.figure
        // The hub keeps the dial's words and hallmark above the shelf (report 17 S13).
        let showsText: Bool =
            switch shape {
            case .dial(withText: true), .hub: true
            default: false
            }
        let text = showsText ? dialText(now: date) : nil
        var shelf: [NotchShelf.Item] = []
        if case .hub(let rows, _) = shape {
            shelf = NotchShelf.items(
                rows: shelfRows, lastDictationID: lastDictationID, limit: rows,
                showWords: snapshot.settings.showLastDictation, hovered: hoveredRow,
                focused: focusedRowID(limit: rows), copied: shelfCopied)
        }
        let meta: NotchContentState.Meta =
            if case .rest = inputs.layout, let aiEditMeta {
                aiEditMeta
            } else if presentingHintOpen, let chord = snapshot.presentingChord {
                .presentingHint(chord: chord)
            } else {
                .text(metaRow(inputs))
            }
        return NotchContentState.Dial(
            slots: DialCatalog.slots(for: inputs), meta: meta, text: text,
            hallmark: text == nil ? nil : snapshot.hallmark, shelf: shelf, statusFigure: figure,
            transcriptSession: snapshot.lastTranscript?.sessionID)
    }

    /// The shelf row the pinned focus ring is on, by id.
    private func focusedRowID(limit: Int) -> String? {
        guard case .shelfRow(let index)? = pinnedFocus?.position else { return nil }
        let ids = shelfRows.filter { $0.id != lastDictationID }.prefix(max(0, limit)).map(\.id)
        return ids.indices.contains(index) ? ids[index] : nil
    }

    /// The last dictation's id in Dictations, which the shelf leaves out (D15).
    private var lastDictationID: String? {
        snapshot.lastTranscript?.sessionID.map { $0.uuidString.lowercased() }
    }

    /// Cache even an empty reading. Poll only while a transfer is active; an availability edge can restart polling.
    private func sampleDownload() {
        downloadSampleAt = deps.clock()
        download = deps.download()
        if download.figure != nil || download.speechIsDownloading { scheduleDownloadSample() }
    }

    private func scheduleDownloadSample() {
        guard downloadTask == nil, let downloadSampleAt else { return }
        let delay = max(0, downloadSampleAt + 1 - deps.clock())
        downloadTask = dialWake(after: .seconds(delay), clock: deps.dialWakeClock) { host in
            host.downloadTask = nil
            let previous = host.download
            host.sampleDownload()
            if host.download != previous { host.render() }
        }
    }

    private func stopDownloadSampling() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadSampleAt = nil
        download = NotchDownload()
    }

    /// The hull's 1 pt lower edge (D10): Aware in click-only environments or under Increase Contrast, and the
    /// compact hover acknowledgement at the housing line or under Reduce Motion.
    private func lowerEdge(_ shape: NotchShapeState, metrics: NotchMetrics) -> Bool {
        Self.lowerEdge(
            shape, metrics: metrics, clickOnly: snapshot.clickOnly, increaseContrast: snapshot.increaseContrast,
            reduceMotion: snapshot.reduceMotion)
    }

    static func lowerEdge(
        _ shape: NotchShapeState, metrics: NotchMetrics, clickOnly: Bool = false, increaseContrast: Bool,
        reduceMotion: Bool
    ) -> Bool {
        let atHousingLine = metrics.t - metrics.h < 0.5
        switch shape {
        case .aware: return clickOnly || increaseContrast || atHousingLine
        case .compactCapture(hovered: true, _), .compactNotice(hovered: true): return reduceMotion || atHousingLine
        // The meeting's forms carry the edge under Increase Contrast, as Aware does (add-notch-meetings D15).
        case .meeting, .meetingSettled: return increaseContrast
        case .meetingCapture(let hovered): return increaseContrast || (hovered && (reduceMotion || atHousingLine))
        default: return false
        }
    }

    /// The "Halo" group's value (report 17 §6.1): a notice's title; Ready's "Inserted into Slack, 0.38 seconds";
    /// otherwise the meta row in words ("Listening, into Slack", "Dictation paused", "Writing").
    private func accessibilityValue() -> String {
        if let notice = notchNotice?.notice { return notice.accessibilityTitle }
        if machine.capture == .ready {
            guard let app = machine.appName else { return "Inserted" }
            guard let seconds = latencySeconds() else { return "Inserted into \(app)" }
            return IslandCaptureCopy.inserted(app: app, seconds: seconds)
        }
        // With no dictation capturing, the meeting's words: whole minutes, so the value changes once a minute (D15).
        if !wingsOut, let meetingValue = meeting.accessibilityValue { return meetingValue }
        let row = metaRow(dialInputs(now: deps.date().timeIntervalSinceReferenceDate))
            .replacingOccurrences(of: " \u{00B7} ", with: ", ")
        // "Listening, Spanish, into Slack": the code in the wing is not read out. A voice command shows no code.
        guard machine.capture == .listening || machine.capture == .warming, !snapshot.isCommand,
            let language = snapshot.language, row.hasPrefix("Listening")
        else { return row }
        return "Listening, \(language.name)" + row.dropFirst("Listening".count)
    }

    /// The capture layouts' meta row; at rest the catalog's (D14).
    private func metaRow(_ inputs: DialInputs) -> String {
        switch inputs.layout {
        case .rest, .notice:
            return DialCatalog.metaRow(for: inputs)
        case .meeting(let paused):
            return DialCatalog.meetingMetaRow(paused: paused)
        case .capturing(_, let paused):
            if paused { return IslandCaptureCopy.paused }
            if snapshot.isCommand, machine.destination != .noInput { return IslandCaptureCopy.listeningForCommand }
            switch machine.destination {
            case .field: return "Listening \u{00B7} into \(machine.appName ?? NoticeMapping.unknownApp)"
            case .tray:
                return snapshot.expectsToKeepDictations
                    ? "Listening \u{00B7} no text field, saving to Dictations"
                    : "Listening \u{00B7} no text field, copying instead"
            case .noInput: return IslandCaptureCopy.noInput(microphone: snapshot.microphone ?? "the microphone")
            case .pending, .unknown, .timer, .figure, .empty: return "Listening"
            }
        case .writing:
            if machine.gettingReady { return IslandCaptureCopy.gettingReady }
            return snapshot.isCommand ? IslandCaptureCopy.recognizingCommand : IslandCaptureCopy.writing
        }
    }

    /// The last dictation's words in S10: only when they may be pasted, "Show last dictation in the notch" is on,
    /// and within 120 s for a hover; a click or the shortcut always shows them (D14, O13).
    private func dialText(now: TimeInterval) -> String? {
        guard snapshot.settings.showLastDictation, let transcript = snapshot.lastTranscript,
            let last = lastDictation(now: now), last.mayBePasted
        else { return nil }
        let deadline = transcriptPreviewDeadline(for: transcript)
        guard openedByClick || now < deadline.timeIntervalSinceReferenceDate else { return nil }
        return transcript.text
    }

    private func transcriptPreviewDeadline(for transcript: LastTranscript) -> Date {
        transcript.time.addingTimeInterval(DialCatalog.freshWindow)
    }

    /// Redraw a displayed hover preview even if the pointer and the dictation state have not moved.
    private func schedulePreviewExpiry(at deadline: Date?) {
        guard previewExpiry != deadline else { return }
        previewExpiryTask?.cancel()
        previewExpiryTask = nil
        previewExpiry = deadline
        guard let deadline else { return }
        let wake = ContinuousClock.now + .seconds(max(0, deadline.timeIntervalSince(deps.date())))
        previewExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: wake, clock: .continuous)
            guard let self, !Task.isCancelled else { return }
            self.previewExpiryTask = nil
            self.previewExpiry = nil
            self.render()
        }
    }

    private var fittedShelfRowCount: Int {
        guard let metrics = snapshot.metrics else { return 0 }
        let lastID = lastDictationID
        return min(NotchLayout.shelfRows(metrics: metrics), shelfRows.count { $0.id != lastID })
    }

    func dialInputs(now: TimeInterval) -> DialInputs {
        let layout: DialInputs.Layout
        switch machine.capture {
        case .warming, .listening:
            layout = .capturing(pushToTalk: Self.mode(snapshot.state) == .pushToTalk, paused: false)
        case .paused:
            layout = .capturing(pushToTalk: Self.mode(snapshot.state) == .pushToTalk, paused: true)
        case .writing, .ready:
            layout = .writing
        case .rest, .hidden:
            // A meeting's own dial while no dictation captures (add-notch-meetings D8).
            layout = meeting.phase.map { .meeting(paused: $0 == .paused) } ?? .rest
        }
        // Record Meeting at rest, or the offered call while no meeting is open (D9).
        let record =
            snapshot.meetingsAvailable
            ? DialInputs.Record(
                offerAppName: meeting.isOpen ? nil : meeting.offerAppName,
                offerPID: meeting.isOpen ? nil : meeting.offerPID) : nil
        return DialInputs(
            layout: layout, lastDictation: lastDictation(now: now), historyOn: snapshot.historyOn,
            showRecent: snapshot.settings.showRecentDictations,
            shelfRowCount: fittedShelfRowCount, hubOpen: hover.phase == .hub,
            speech: snapshot.speech == .notReady && download.speechIsDownloading ? .downloading : snapshot.speech,
            holdToTalk: snapshot.holdToTalk, frontmostApp: snapshot.frontmostApp,
            microphone: snapshot.microphone,
            copyConfirmed: copyConfirmation.map { $0.session == snapshot.lastTranscript?.sessionID && $0.isUnexpired() }
                ?? false,
            chords: snapshot.chords, now: now, quickAsk: snapshot.quickAsk, record: record,
            captionsOn: meeting.captionsOn)
    }

    /// The last dictation as the dial reads it now (D14), for More's rows.
    var lastDictationInput: LastDictationInput? {
        lastDictation(now: deps.date().timeIntervalSinceReferenceDate)
    }

    /// Buttons, pinned Return and More recheck the displayed session before using the controller's words.
    func canUseTranscript(_ session: UUID) -> Bool {
        snapshot.lastTranscript?.sessionID == session && lastDictationInput?.mayBePasted == true
            && deps.canUseLiveTranscript(session)
    }

    /// The last dictation as the dial may use it (D14): the in-memory outcome decides; a password-field dictation is
    /// never shown or pasted.
    private func lastDictation(now: TimeInterval) -> LastDictationInput? {
        guard let transcript = snapshot.lastTranscript else {
            let status: LastDictationInput.Status
            switch snapshot.lastOutcome {
            case .failed(.transcriptionFailed)?: status = .notTranscribed
            case .failed(.notInserted(.secureField, _))?: status = .passwordField
            default: return nil
            }
            guard let date = snapshot.lastOutcomeDate else { return nil }
            return LastDictationInput(
                status: status, time: Self.time(date), endedAt: date.timeIntervalSinceReferenceDate)
        }
        if snapshot.lastTranscriptDisposition == .pending { return nil }
        if snapshot.lastTranscriptDisposition == .passwordField {
            return LastDictationInput(
                status: .passwordField, time: Self.time(transcript.time),
                endedAt: transcript.time.timeIntervalSinceReferenceDate)
        }
        let date = snapshot.lastOutcomeDate ?? transcript.time
        let status: LastDictationInput.Status
        var destination: String?
        if let deletedSession, transcript.sessionID == deletedSession {
            return LastDictationInput(
                status: .deleted, time: Self.time(date), endedAt: date.timeIntervalSinceReferenceDate)
        }
        // A dictation refused at a password field never becomes the last transcript, so these are the words of the one
        // before it, at its own time (fix-secure-field-history D4).
        if case .failed(.notInserted(.secureField, _))? = snapshot.lastOutcome {
            return LastDictationInput(
                status: .pasteable(prefix: nil), cleanedDiffers: transcript.rawText != transcript.text,
                time: Self.time(transcript.time), endedAt: transcript.time.timeIntervalSinceReferenceDate)
        }
        let saved = snapshot.savedDictationSession == transcript.sessionID
        switch snapshot.lastOutcome {
        case .failed(.transcriptionFailed)?:
            status = .notTranscribed
        case .failed(.copiedInstead(.noTextField, _))?:
            status = .pasteable(prefix: saved ? DialCatalog.Prefix.saved : DialCatalog.Prefix.copied)
        case .failed(.copiedInstead(_, let app))?:
            status = .pasteable(prefix: DialCatalog.Prefix.copied)
            destination = app
        case .failed(.notInserted(_, let app))?:
            status = .pasteable(prefix: DialCatalog.Prefix.notInserted)
            destination = app
        case .cancelled?:
            status = transcript.cancelled ? .pasteable(prefix: DialCatalog.Prefix.cancelled) : .deleted
        default:
            status = .pasteable(prefix: nil)
            destination = machine.appName
        }
        return LastDictationInput(
            status: status, cleanedDiffers: transcript.rawText != transcript.text, destination: destination,
            time: Self.time(date), endedAt: date.timeIntervalSinceReferenceDate)
    }

    /// The spring for one shape change (D9): `unfold` into an expanded view, `retract` for every collapse,
    /// `detent` for Aware and the hover acknowledgement, `land` after Ready, `morph` otherwise; none under Reduce
    /// Motion.
    private func springFor(from: NotchShapeState, to: NotchShapeState, cause: Cause) -> IslandSpring? {
        if snapshot.reduceMotion { return nil }
        if to == .rest {
            if cause == .landing { return IslandSpring(duration: HaloTokens.Motion.land, bounce: 0) }
            if case .aware = from { return .detent }
            return .retract
        }
        if to.isExpanded {
            if !from.isExpanded { return .unfold }
            if case .hub = to { return .unfold }
            return .morph
        }
        if from.isExpanded { return .retract }
        switch (from, to) {
        case (.rest, .aware), (.aware, .aware): return .detent
        case (.compactCapture, .compactCapture), (.compactNotice, .compactNotice): return .detent
        case (.meetingCapture, .meetingCapture): return .detent
        // Ready lands into the meeting's form as it lands to rest (add-notch-meetings D1).
        case (_, .meeting) where cause == .landing, (_, .meetingSettled) where cause == .landing:
            return IslandSpring(duration: HaloTokens.Motion.land, bounce: 0)
        default: return .morph
        }
    }

    // MARK: Helpers

    private func latencySeconds() -> Double? {
        guard snapshot.settings.showLatency else { return nil }
        return lastLatency
    }

    /// The last dictation's key-release-to-paste time, from the hallmark's source.
    var lastLatency: Double?

    static func noticeWidth(_ notice: HaloNotice) -> CGFloat {
        let title = (notice.title as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium)
        ])
        let detail = ((notice.detail ?? "") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
        return NotchLayout.noticeWidth(title: title.width, detail: detail.width)
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func capturing(_ state: DictationState) -> Bool {
        switch state {
        case .listening, .paused: true
        case .idle, .finalizing, .inserted, .failed: false
        }
    }

    private static func active(_ state: DictationState) -> Bool {
        switch state {
        case .listening, .paused, .finalizing: true
        case .idle, .inserted, .failed: false
        }
    }

    private static func mode(_ state: DictationState) -> DictationMode? {
        switch state {
        case .listening(let mode, _), .paused(let mode, _): mode
        case .idle, .finalizing, .inserted, .failed: nil
        }
    }

    /// `notch metrics N= cx= H= M=`, numbers only, at launch and on every metrics change.
    static func logMetrics(_ metrics: NotchMetrics) {
        HaloLog.ui.notice("\(metricsLine(metrics), privacy: .public)")
    }

    static func metricsLine(_ metrics: NotchMetrics, prefix: String = "notch metrics") -> String {
        func number(_ value: CGFloat) -> String { String(format: "%g", Double(value)) }
        return
            "\(prefix) N=\(number(metrics.n)) cx=\(number(metrics.cx)) H=\(number(metrics.h)) M=\(number(metrics.m))"
    }

    /// Whether a level-101 pop-up menu is on screen (the menu guard). A window-list read: never on the hotkey path.
    nonisolated static func popUpMenuOnScreen() -> Bool {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let popup = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return info.contains { ($0[kCGWindowLayer as String] as? Int) == popup }
    }
}

// MARK: - Live canvas

/// `NotchPanel` and its sensor as the renderer's canvas.
@MainActor final class LiveNotchCanvas: NotchCanvas {
    let panel: NotchPanel
    let sensorWindow: NotchSensorWindow
    /// The membrane's approach window (add-notch-membrane M1).
    let approachWindow: NotchApproachWindow
    private var onHullFrame: (() -> Void)?
    private var hullLink: CADisplayLink?
    private var lastHullPath: CGPath?
    private var awaitingHullFrame = false

    #if DEBUG
        var hullLinkRunning: Bool { hullLink != nil }
        /// Every order call on the three level-27 windows (add-notch-membrane M1, review 2 F9).
        private(set) var reorderCalls = 0
    #endif

    private func countReorder() {
        #if DEBUG
            reorderCalls += 1
        #endif
    }

    @MainActor private final class HullFrameTarget: NSObject {
        weak var canvas: LiveNotchCanvas?

        @objc func tick(_ link: CADisplayLink) {
            guard let canvas else {
                link.invalidate()
                return
            }
            canvas.hullFrame()
        }
    }

    init(
        metrics: NotchMetrics, level: @escaping @MainActor () -> Double, actions: NotchContentActions,
        meterActivity: NotchMeterActivity? = nil,
        sensor: (NotchSensorView) -> Void, approach: (NotchApproachView) -> Void = { _ in }
    ) {
        panel = NotchPanel(metrics: metrics, level: level, actions: actions, meterActivity: meterActivity)
        sensorWindow = NotchSensorWindow(metrics: metrics)
        approachWindow = NotchApproachWindow(metrics: metrics)
        sensor(sensorWindow.sensor)
        approach(approachWindow.approach)
    }

    func update(metrics: NotchMetrics) {
        stopHullFrames()
        panel.update(metrics: metrics)
        sensorWindow.update(metrics: metrics)
        approachWindow.update(metrics: metrics)
    }

    func commit(_ content: NotchContentState, target: NotchShape, spring: IslandSpring?, at time: TimeInterval) {
        let hull = panel.content.hull
        let changesPath = target != hull.target || hull.hull.path == nil
        let previousPath = changesPath ? presentedHullPath : nil
        panel.content.show(content, target: target, spring: spring, at: time)
        if !panel.isVisible {
            panel.orderFrontRegardless()
            countReorder()
            // Front to back at level 27: sensor, hull panel, approach window (add-notch-membrane M1). Only the membrane
            // shows the panel with the sensor in, and only here, when the panel goes from hidden to visible.
            if sensorWindow.isVisible {
                sensorWindow.order(.above, relativeTo: panel.windowNumber)
                countReorder()
            }
        }
        guard changesPath else { return }
        if spring != nil {
            // Until Core Animation presents a frame, the model path already points at the destination.
            lastHullPath =
                previousPath
                ?? NotchHullLayer.path(
                    NotchLayout.target(.rest, metrics: content.metrics), metrics: content.metrics,
                    panelSize: hull.panelSize)
            awaitingHullFrame = true
            if hullLink == nil {
                let receiver = HullFrameTarget()
                receiver.canvas = self
                let link = panel.content.displayLink(target: receiver, selector: #selector(HullFrameTarget.tick(_:)))
                link.add(to: .main, forMode: .common)
                hullLink = link
            }
        } else {
            stopHullFrames()
        }
    }

    var presentedHullPath: CGPath? {
        let layer = panel.content.hull.hull
        if hullLink == nil { return layer.path }
        if awaitingHullFrame { return lastHullPath }
        return layer.presentation()?.path ?? lastHullPath
    }

    func observeHullFrames(_ onFrame: @escaping () -> Void) { onHullFrame = onFrame }

    private func hullFrame() {
        let layer = panel.content.hull.hull
        if layer.animation(forKey: "path") == nil {
            stopHullFrames()
        } else if let path = layer.presentation()?.path {
            lastHullPath = path
            awaitingHullFrame = false
        }
        onHullFrame?()
    }

    private func stopHullFrames() {
        hullLink?.invalidate()
        hullLink = nil
        lastHullPath = nil
        awaitingHullFrame = false
    }

    func settle() { panel.content.hull.settle() }
    func playToastCue(highContrast: Bool) { panel.content.hull.playCue(highContrast: highContrast) }
    func orderOut() {
        stopHullFrames()
        panel.orderOut(nil)
        panel.content.clearContent()
    }
    var isShown: Bool { panel.isVisible }

    var sensorActive: Bool {
        get { sensorWindow.isVisible }
        set {
            guard newValue != sensorWindow.isVisible else { return }
            if newValue { sensorWindow.orderFrontRegardless() } else { sensorWindow.orderOut(nil) }
            countReorder()
        }
    }

    /// Ordered behind the hull panel when it shows, otherwise behind the sensor; never `orderFrontRegardless`.
    var approachActive: Bool {
        get { approachWindow.isVisible }
        set {
            guard newValue != approachWindow.isVisible else { return }
            if newValue {
                let anchor =
                    panel.isVisible ? panel.windowNumber : sensorWindow.isVisible ? sensorWindow.windowNumber : 0
                approachWindow.order(.below, relativeTo: anchor)
            } else {
                approachWindow.orderOut(nil)
            }
            countReorder()
        }
    }

    var hullSettled: Bool { panel.content.hull.hull.animation(forKey: "path") == nil }

    var ignoresMouseEvents: Bool {
        get { panel.ignoresMouseEvents }
        set { panel.ignoresMouseEvents = newValue }
    }

    var acceptsBodyClicks: Bool {
        get { panel.content.host.acceptsClicks }
        set { panel.content.host.acceptsClicks = newValue }
    }
}
