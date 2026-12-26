import AVFoundation
import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

/// The dial reads transfer progress and speech availability from one sample of the model store's cached state.
struct NotchDownload: Equatable {
    var figure: StatusFigure?
    var speechIsDownloading = false

    static func speechTransfer(
        _ readiness: [ModelSpec.ID: ModelReadiness], language: DictationLanguage
    ) -> ModelSpec? {
        guard language.isUltraLanguage else { return nil }
        let candidates =
            language == .en ? [ModelRegistry.parakeetUltra, ModelRegistry.parakeetV2] : [ModelRegistry.parakeetUltra]
        return candidates.first { spec in
            if case .downloading = readiness[spec.id] { return true }
            return false
        }
    }

    static func percent(_ readiness: ModelReadiness?) -> Int? {
        guard case .downloading(let done, let total) = readiness, total > 0 else { return nil }
        return Int(100 * Double(min(max(0, done), total)) / Double(total))
    }

    static func sample(_ readiness: [ModelSpec.ID: ModelReadiness], language: DictationLanguage) -> Self {
        let speech = speechTransfer(readiness, language: language)
        func figure(for spec: ModelSpec) -> StatusFigure? {
            percent(readiness[spec.id]).map { StatusFigure.download(modelName: spec.displayName, percent: $0) }
        }
        return Self(
            figure: speech.flatMap(figure(for:)) ?? ModelRegistry.all.lazy.compactMap(figure(for:)).first,
            speechIsDownloading: speech != nil)
    }
}

/// A full-screen observation belongs to one probe in the current app and Space.
struct IslandFullScreenState {
    private var fact: IslandFullScreenFact?
    /// Why the fact was cleared, while its probe is in flight (add-notch-membrane M10, review 2 F3).
    private(set) var pending: IslandFullScreenPending?
    private(set) var generation = 0

    mutating func invalidate(reason: IslandFullScreenPending = .spaceOrScreen) {
        generation += 1
        fact = nil
        pending = reason
    }

    mutating func accept(_ result: IslandFullScreenFact, generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        fact = result
        pending = nil
        return true
    }

    func apply(to snapshot: inout IslandHost.Snapshot) {
        // Do not infer a normal window from a pending or failed read.
        snapshot.fullScreen = fact == .attributeTrue || fact == .attributeMissing(fullWidth: true)
        snapshot.fullScreenUnconfirmed = fact == nil || fact == .timeout
        snapshot.fullScreenPending = fact == nil ? pending : nil
        snapshot.clickOnly = IslandFullScreen.clickOnly(
            fact ?? .timeout, menuBarAutoHides: snapshot.metrics.map { $0.m < $0.h } ?? false)
    }
}

/// Lock, system sleep and display sleep are independent. A wake is not an unlock.
@MainActor final class IslandScreenAvailability {
    private enum Gate: Hashable, Sendable { case lock, systemSleep, displaySleep }

    typealias LockNames = (locked: Notification.Name, unlocked: Notification.Name)

    /// These names are undocumented, so the store edition relies on the two sleep gates (add-macos-testflight D10).
    static var lockNames: LockNames? {
        #if HALO_APP_STORE
            nil
        #else
            (Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"))
        #endif
    }

    /// What the Mac says now, for `recheck()`.
    struct Live {
        var locked: @MainActor () -> Bool = { IslandScreenAvailability.sessionIsLocked() }
        var displayAsleep: @MainActor () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    }

    private var gates: Set<Gate> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let live: Live
    private let changed: @MainActor (Bool) -> Void
    var suppressed: Bool { !gates.isEmpty }

    init(
        workspace: NotificationCenter, session: NotificationCenter, live: Live = Live(),
        lockNames: LockNames? = IslandScreenAvailability.lockNames,
        changed: @escaping @MainActor (Bool) -> Void
    ) {
        self.live = live
        self.changed = changed
        var entries: [(NotificationCenter, Notification.Name, Gate, Bool)] = [
            (workspace, NSWorkspace.willSleepNotification, .systemSleep, true),
            (workspace, NSWorkspace.didWakeNotification, .systemSleep, false),
            (workspace, NSWorkspace.screensDidSleepNotification, .displaySleep, true),
            (workspace, NSWorkspace.screensDidWakeNotification, .displaySleep, false),
        ]
        if let lockNames {
            entries += [
                (session, lockNames.locked, .lock, true),
                (session, lockNames.unlocked, .lock, false),
            ]
        }
        for (center, name, gate, closed) in entries {
            let receive: @MainActor () -> Void = { [weak self] in
                self?.update { if closed { $0.insert(gate) } else { $0.remove(gate) } }
            }
            let token: NSObjectProtocol
            if let distributed = center as? DistributedNotificationCenter {
                // AppKit holds a distributed notification back while Halo is inactive, which it is whenever another
                // app is in front, unless the observer asks for it at once. A held unlock would keep the notch and the
                // bar hidden.
                let receiver = Receiver(receive)
                distributed.addObserver(
                    receiver, selector: #selector(Receiver.received(_:)), name: name, object: nil,
                    suspensionBehavior: .deliverImmediately)
                token = receiver
            } else {
                token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { receive() }
                }
            }
            observers.append((center, token))
        }
    }

    /// A dictation starts, so the person is at the Mac: a gate whose end was missed must not hide the capture. Reads
    /// the Mac only while suppressed, and a screen that is really locked or asleep stays suppressed.
    func recheck() {
        guard suppressed, !live.displayAsleep() else { return }
        let locked = live.locked()
        update {
            $0.subtract([.systemSleep, .displaySleep])
            if !locked { $0.remove(.lock) }
        }
    }

    private func update(_ edit: (inout Set<Gate>) -> Void) {
        let wasSuppressed = suppressed
        edit(&gates)
        if wasSuppressed != suppressed { changed(suppressed) }
    }

    /// The lock key is undocumented, so the store edition leaves it unread, as it does the lock notifications. No
    /// session to read counts as locked.
    private static func sessionIsLocked() -> Bool {
        #if HALO_APP_STORE
            false
        #else
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
            return session["CGSSessionScreenIsLocked"] as? Bool ?? false
        #endif
    }

    private final class Receiver: NSObject {
        private let receive: @MainActor () -> Void

        init(_ receive: @escaping @MainActor () -> Void) { self.receive = receive }

        @objc func received(_ note: Notification) { MainActor.assumeIsolated { receive() } }
    }

    isolated deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }
}

/// Feeds the island renderer from the live App (improve-notch-island D3, D5, D11): the dictation controller and its
/// settings, the screens, the lock, the accessibility display options, the status item's placement and the menu bar
/// gaps. Created with dictation, so a test host never makes one and never orders a panel front.
@MainActor final class IslandLiveLink {
    struct Sources {
        var controller: DictationController
        var settings: DictationSettings
        var bar: FloatingBarController
        var status: StatusItemController?
        var speech: @MainActor () -> SpeechServiceStatus?
        /// History is on and the library is open.
        var keepsDictations: @MainActor () -> Bool
        var shortcuts: ShortcutLookup
        var perform: @MainActor (DialAction) -> Bool
        /// The notices' owner (D16): dictation outcomes go to it from the settled signal.
        var notices: NoticeCenter
        /// A shelf row's body and its Copy (D15).
        var openRow: @MainActor (String) -> Void = { _ in }
        var copyRow: @MainActor (String, @escaping @MainActor () -> Bool) -> Void = { _, _ in }
        /// Cached model-store facts, not a model load or transfer request.
        var readiness: @MainActor () -> [ModelSpec.ID: ModelReadiness] = { [:] }
        /// Consulted only after a transcription failure, never on key-down or during capture.
        var hasRetryAudio: @MainActor (UUID) async -> Bool = { _ in false }
        /// Consulted only for a settled no-field dictation.
        var hasCommittedTranscript: @MainActor (UUID) async -> Bool = { _ in false }
        /// The store edition's paste: what became of its words, and the toast for a failed save nothing reported yet.
        var saveResult: @MainActor (UUID) async -> DictationHistory.SaveResult = { _ in .failed(reported: false) }
        var showNotSaved: @MainActor (UUID) -> Void = { _ in }
        /// Quick Ask's dial control while Ask is available (add-ask); nil leaves its slot empty.
        var quickAsk: @MainActor () -> DialInputs.QuickAsk? = { nil }
        /// The speech model is being prepared again after a macOS update (add-model-self-test D16).
        var gettingReady: @MainActor () -> Bool = { false }
        /// A dictation with no text field also goes into today's note now (add-notes-editor D17).
        var savesToToday: @MainActor () -> Bool = { false }
        var isAppStore = HaloEdition.isAppStore
        var silenceClock: any InsertionClock = SystemInsertionClock()
        var microphoneAllowed: @MainActor () -> Bool = {
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    struct FullScreenSource {
        var workspace = NSWorkspace.shared.notificationCenter
        var read: (@MainActor () async -> IslandFullScreenFact)?
        var live = IslandScreenAvailability.Live()
    }

    /// Supplies one renderer and placement for a fixture without depending on the physical displays.
    struct PresentationSource {
        let host: IslandHost
        let metrics: NotchMetrics
        let surface: HaloSurface
    }

    let host: IslandHost
    let gaps: MenuBarGaps
    private let sources: Sources
    private let fullScreenSource: FullScreenSource
    private let presentationSource: PresentationSource?
    private var applyGate = IslandSettingsApply()
    private var surface: HaloSurface = .floatingBar
    private var availableMetrics: NotchMetrics?
    private let modelIdentifier = IslandLiveLink.modelIdentifier()
    private var screenAvailability: IslandScreenAvailability?
    private var fullScreen = IslandFullScreenState()
    private var statusItemHidden = false
    private var hallmark: NotchContentState.Hallmark?
    private var hallmarkSession: UUID?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var signalsTask: Task<Void, Never>?
    private var failureNoticeTask: Task<Void, Never>?
    private var savedDictationSession: UUID?
    /// The last no-field outcome's notice facts, so a failed Today append can post it again without Today.
    private var noField: (session: UUID, outcome: DictationOutcome, context: NoticeMapping.Context)?
    private var seenPasteboardRejection: UUID?
    private var silenceTask: Task<Void, Never>?
    private var silenceSession: UUID?
    private let meterActivity: NotchMeterActivity?
    private let meterWake = MeterLinkWake()
    private var downloadingIDs: Set<ModelSpec.ID> = []
    private let axReader = AXReader()
    private var fullScreenTask: Task<Void, Never>?
    private var started = false
    /// The meeting coordinator, which the library creates after the notch (add-notch-meetings D4).
    private let meetingSource: MeetingSource
    /// Keeps a meeting's surface between its boundaries (D7).
    private var surfaceHold = MeetingSurfaceHold()
    /// Whether the last `push()` saw a dictation capturing, so its end is a surface boundary (D7).
    private var wasCapturing = false
    #if DEBUG
        /// Counts `push()` runs, so a test can see that a meeting's tick does not run it (D4).
        private(set) var pushCount = 0
    #endif

    /// Holds the meeting coordinator weakly for the canvas's level and meter closures, which exist before it does.
    @MainActor private final class MeetingSource {
        weak var coordinator: MeetingCoordinator?
    }

    init(
        _ sources: Sources, fullScreenSource: FullScreenSource = FullScreenSource(),
        presentationSource: PresentationSource? = nil
    ) {
        self.sources = sources
        self.fullScreenSource = fullScreenSource
        self.presentationSource = presentationSource
        let controller = sources.controller
        let status = sources.status
        let gaps = MenuBarGaps()
        self.gaps = gaps
        weak var hostRef: IslandHost?
        let meetingSource = MeetingSource()
        self.meetingSource = meetingSource
        // A recording meeting's mark keeps its meter awake; a dictation's follows the capture gate (D1).
        let meterActivity = NotchMeterActivity {
            hostRef?.meetingMeterOpen == true || controller.meterReading.gateOpen
        }
        self.meterActivity = meterActivity
        // The meeting's mark fills from the louder meeting track; a dictation's from the dictation (D1, task 1.6).
        let level: @MainActor () -> Double = {
            if hostRef?.meetingMarkDrawn == true, let meetings = meetingSource.coordinator { return meetings.level }
            return controller.level
        }
        var deps = IslandHost.Dependencies(
            makeCanvas: { metrics, actions in
                LiveNotchCanvas(
                    metrics: metrics, level: level, actions: actions, meterActivity: meterActivity,
                    sensor: { sensor in
                        sensor.onEnter = { MainActor.assumeIsolated { hostRef?.reachedSensor() } }
                        sensor.onMove = { MainActor.assumeIsolated { hostRef?.pointer(.moved, .live()) } }
                        sensor.onClick = { MainActor.assumeIsolated { hostRef?.pointer(.leftDown, .live()) } }
                        sensor.onSecondaryClick = { _ in
                            MainActor.assumeIsolated { status?.popUpMenu(at: NSEvent.mouseLocation) }
                        }
                    },
                    approach: { approach in
                        // add-notch-membrane M1, M6: motion is a sample; an exit reads the pointer once.
                        approach.onMove = { MainActor.assumeIsolated { hostRef?.membraneSample(.live()) } }
                        approach.onExit = { MainActor.assumeIsolated { hostRef?.membraneExited() } }
                    })
            }, bar: sources.bar, status: status, notices: sources.notices)
        deps.perform = sources.perform
        deps.canUseLiveTranscript = { session in
            controller.lastTranscript?.sessionID == session && controller.lastTranscriptDisposition == .available
        }
        deps.openRow = sources.openRow
        deps.copyRow = sources.copyRow
        deps.download = { NotchDownload.sample(sources.readiness(), language: sources.settings.mainLanguage) }
        deps.gettingReady = sources.gettingReady
        deps.dialPinned = { pinned in controller.setDialPinned(pinned) }
        let settings = sources.settings
        deps.presentingHintSeen = { settings.presentingHintShown = true }
        deps.secondaryClick = { point in status?.popUpMenu(at: point) }
        deps.gapsPeriodic = { on in gaps.setPeriodic(on) }
        let host = presentationSource?.host ?? IslandHost(deps)
        hostRef = host
        self.host = host
        host.onReachedSensor = { [weak self] in self?.probeFullScreen() }
        controller.onDialKey = { [weak host] key in host?.dialKey(key) }
        gaps.onChange = { [weak host] left, right in host?.setGaps(left: left ?? 0, right: right ?? 0) }
    }

    isolated deinit {
        if started, meterActivity != nil {
            sources.controller.setGateOpenedHook(nil)
            meterWake.stop()
        }
    }

    /// Starts observing. Runs once.
    func start() {
        guard !started else { return }
        started = true
        let controller = sources.controller
        if let meterActivity {
            meterWake.start { [weak meterActivity] in
                DispatchQueue.main.async { meterActivity?.wake() }
            }
            controller.setGateOpenedHook { [meterWake] in meterWake.signal() }
        }
        controller.beforeCapturePaint = { [weak self] in self?.hotkey() }
        sources.notices.selectSurface = { [weak self] in
            self?.currentSurface() == .island ? .notch : .floatingBar
        }
        signalsTask = Task { @MainActor [weak self] in
            for await signal in controller.signals() {
                guard let self else { return }
                if case .settled(let session, let outcome, let milliseconds, let engine, let cleanup) = signal {
                    if outcome == .command || controller.commandIDs.contains(session) {
                        self.commandEnded(outcome)
                        continue
                    }
                    self.hallmarkSession = session
                    self.hallmark = Self.hallmark(
                        engine: engine, milliseconds: milliseconds, cleanupModel: cleanup ?? "rules")
                    let speech: NoticeMapping.Speech =
                        if case .failed(.noSpeechEngine) = outcome { self.noticeSpeech() } else { .serviceFailed }
                    self.failureNoticeTask?.cancel()
                    self.failureNoticeTask = nil
                    let context = self.noticeContext(speech: speech)
                    switch outcome {
                    case .failed(.transcriptionFailed):
                        self.checkFailureAudio(session: session, context: context)
                    case .failed(.copiedInstead(.noTextField, _)):
                        self.checkSavedTranscript(session: session, outcome: outcome, context: context)
                    case .inserted(.unverified) where self.sources.isAppStore:
                        self.checkSavedPaste(session: session, outcome: outcome, context: context)
                    default:
                        self.sources.notices.dictationEnded(outcome, sessionID: session, context: context)
                    }
                }
            }
        }
        observeNotifications()
        refreshFullScreen()
        refreshScreens()
        observe()
    }

    #if DEBUG
        static func deviceFixtureMetrics() -> NotchMetrics? {
            guard ClamshellState.read() != .closed,
                !SurfaceSelector.systemIslandModels.contains(modelIdentifier())
            else { return nil }
            return builtInScreen().flatMap { NotchMetrics.live($0) }
        }
    #endif

    /// The hotkey path (D11): facts already in memory only, then the renderer's first frame.
    private func hotkey() {
        failureNoticeTask?.cancel()
        failureNoticeTask = nil
        let controller = sources.controller
        // A dictation into Halo's own Ask composer draws in the composer, never on the notch (add-ask D13).
        guard controller.presenter == .system else { return }
        let microphoneReady = sources.microphoneAllowed()
        screenAvailability?.recheck()
        surface = currentSurface()
        host.hotkey(
            modelCold: !speechReady, microphoneReady: microphoneReady, appName: controller.hotkeyFocus?.appName,
            surface: surface)
        // Codes only: why a dictation did or did not show at the notch.
        HaloLog.ui.notice(
            "notch hotkey surface=\(self.surface.rawValue, privacy: .public) hide=\(controller.hideState.rawValue, privacy: .public) suppressed=\(self.screenAvailability?.suppressed == true, privacy: .public)"
        )
    }

    /// For the language of the app in front, which is what a dictation started now uses.
    private var speechReady: Bool {
        sources.speech()?.engine(for: sources.settings.language) != nil
    }

    /// A command leaves the last dictation's hallmark and notices alone; a failed one says why (add-voice-commands
    /// D2).
    private func commandEnded(_ outcome: DictationOutcome) {
        guard case .failed(let failure) = outcome else { return }
        let speech: NoticeMapping.Speech = failure == .noSpeechEngine ? noticeSpeech() : .serviceFailed
        sources.notices.commandFailed(failure, context: noticeContext(speech: speech))
    }

    // Keep the settled stream and the hotkey path independent of the journal read.
    private func checkFailureAudio(session: UUID, context: NoticeMapping.Context) {
        let read = sources.hasRetryAudio
        failureNoticeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            var context = context
            context.audioKept = await read(session)
            // A capture, a newer outcome, or committed deletion can supersede this read.
            guard let self, !Task.isCancelled, sources.controller.canFinishRetry(sessionID: session) else { return }
            sources.notices.dictationEnded(.failed(.transcriptionFailed), sessionID: session, context: context)
        }
    }

    private func checkSavedTranscript(session: UUID, outcome: DictationOutcome, context: NoticeMapping.Context) {
        let read = sources.hasCommittedTranscript
        failureNoticeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            var context = context
            context.saved = await read(session)
            guard let self, !Task.isCancelled, sources.controller.lastOutcomeSessionID == session else { return }
            context.savedToToday = sources.savesToToday()
            savedDictationSession = context.saved ? session : nil
            noField = (session, outcome, context)
            push()
            sources.notices.dictationEnded(outcome, sessionID: session, context: context)
        }
    }

    /// The store edition's unconfirmed paste: the first few say where the words are, and later ones stay quiet. A failed
    /// save has its own toast every time instead, even when another dictation has begun (add-macos-testflight D3).
    private func checkSavedPaste(session: UUID, outcome: DictationOutcome, context: NoticeMapping.Context) {
        let sources = sources
        let save = Task {
            let result = await sources.saveResult(session)
            if result == .failed(reported: false) { sources.showNotSaved(session) }
            return result
        }
        failureNoticeTask = Task { [weak self] in
            let result = await save.value
            guard self != nil, !Task.isCancelled, sources.controller.lastOutcomeSessionID == session else { return }
            var context = context
            context.saved = result == .saved
            if result == .saved || result == .off,
                sources.settings.pasteNoticesShown < DictationSettings.pasteNoticeLimit
            {
                context.pasteNoticeDue = true
                sources.settings.pasteNoticesShown += 1
            }
            sources.notices.dictationEnded(outcome, sessionID: session, context: context)
        }
    }

    /// Today's append failed after the no-field notice named Today (add-notes-editor D17): the notice for that
    /// dictation, while it is still the last outcome, is posted again without Today.
    func noFieldDestinationsChanged() {
        guard var last = noField, sources.controller.lastOutcomeSessionID == last.session,
            last.context.savedToToday, !sources.savesToToday()
        else { return }
        last.context.savedToToday = false
        noField = last
        sources.notices.dictationEnded(last.outcome, sessionID: last.session, context: last.context)
    }

    /// A dictation's own rejected write arrives with its settled signal. A rejected Paste Last write, or a Paste Last
    /// refused during a quit that was then cancelled, has no session (`lastOutcomeSessionID` nil), so each new
    /// rejection ID posts the toast again, and with it the announcement.
    private func pasteLastRejection(_ controller: DictationController) {
        let rejection = controller.pasteboardRejectionID
        guard rejection != seenPasteboardRejection else { return }
        seenPasteboardRejection = rejection
        guard rejection != nil, controller.lastOutcomeSessionID == nil,
            case .failed(let failure)? = controller.lastOutcome
        else { return }
        sources.notices.pasteLastRejected(failure, sessionID: controller.lastTranscript?.sessionID)
    }

    // MARK: Observation

    /// The meeting coordinator exists once the library opens (D4): from then on the notch draws meetings.
    func attach(meetings coordinator: MeetingCoordinator) {
        meetingSource.coordinator = coordinator
        // Record Meeting joins the rest dial now (D9): the next snapshot says meetings can start.
        push()
        observeMeeting()
    }

    /// The coordinator's activity, timer, offer and captions switch on their own observation, so the once-a-second tick
    /// never runs `push()` (D4). A change of phase chooses the surface first (D7), then hands the renderer the new
    /// facts.
    private func observeMeeting() {
        guard let coordinator = meetingSource.coordinator else { return }
        let presence = withObservationTracking {
            Self.presence(coordinator)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeMeeting() }
        }
        if presence.phase != host.meeting.phase { push() }
        host.setMeeting(presence)
    }

    /// The meeting as the notch reads it.
    static func presence(_ coordinator: MeetingCoordinator) -> MeetingPresence {
        MeetingPresence(
            phase: phase(coordinator.activity), elapsedSeconds: coordinator.elapsedMilliseconds / 1_000,
            offerAppName: coordinator.offer?.name, offerPID: coordinator.offer?.pid,
            captionsOn: coordinator.showsLiveCaptions)
    }

    /// A meeting being processed after Stop is closed, as on the bar.
    static func phase(_ activity: MeetingActivity) -> MeetingPresence.Phase? {
        switch activity {
        case .recording: .recording
        case .paused: .paused
        case .idle, .processing: nil
        }
    }

    private func observe() {
        withObservationTracking {
            push()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    /// A recorded chord changed (chords are not observable): the dial's captions and the hint read it again.
    func shortcutsChanged() {
        push()
    }

    func speechStatusChanged() {
        push()
    }

    /// The existing readiness observer hands off transfer edges, not byte updates. The open dial samples bytes.
    func downloadReadinessChanged(_ readiness: [ModelSpec.ID: ModelReadiness]) {
        let ids = Set(
            readiness.compactMap { id, state in
                if case .downloading = state { return id }
                return nil
            })
        guard ids != downloadingIDs else { return }
        downloadingIDs = ids
        host.downloadAvailabilityChanged()
    }

    func adoptRetryHallmark(_ result: NoticeCenter.RetryResult) {
        hallmarkSession = result.words.sessionID
        hallmark = result.hallmark
    }

    private func push() {
        #if DEBUG
            pushCount += 1
        #endif
        let controller = sources.controller
        let settings = sources.settings
        pasteLastRejection(controller)
        let capturing: Bool =
            switch controller.state {
            case .listening, .paused, .finalizing: true
            case .idle, .inserted, .failed: false
            }
        let dictationBoundary = capturing != wasCapturing
        wasCapturing = capturing
        applyGate.capturing = capturing
        applyGate.edit(
            IslandSettings(
                showHaloIn: HaloSurfacePreference(rawValue: settings.showHaloIn) ?? .automatic,
                showLatency: settings.showLatency, showLastDictation: settings.showLastDictation,
                openOnClick: settings.notchOpenOn == .click, trackpadFeedback: settings.trackpadFeedback,
                showRecentDictations: settings.showRecentDictations,
                keepNotices: Self.keep(settings.keepNoticesOnScreen),
                attentionNotices: settings.showAttentionNotices, backgroundNotices: settings.showBackgroundNotices))
        if !capturing {
            applyGate.stateBoundary()
            // The surface is chosen at state boundaries only (D3); while a meeting is open, only at its own (D7).
            // Only the activity: `push()` runs under `observe()`'s tracking, and the timer must not wake it (D4).
            let meetingPhase = meetingSource.coordinator.flatMap { Self.phase($0.activity) }
            if surfaceHold.mayChoose(
                phase: meetingPhase,
                preference: HaloSurfacePreference(rawValue: settings.showHaloIn) ?? .automatic,
                available: availableMetrics != nil, dictationBoundary: dictationBoundary)
            {
                surface = currentSurface()
            }
        }
        if case .inserted = controller.state { host.lastLatency = latencySeconds() }
        var snapshot = IslandHost.Snapshot()
        snapshot.state = controller.presenter == .system ? controller.state : .idle
        snapshot.isCommand = controller.isCommand
        snapshot.hide = controller.hideState
        snapshot.surface = surface
        snapshot.metrics = availableMetrics
        snapshot.locked = screenAvailability?.suppressed ?? false
        fullScreen.apply(to: &snapshot)
        snapshot.settings = applyGate.live
        snapshot.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        snapshot.increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        snapshot.lastTranscript = controller.lastTranscript
        snapshot.lastTranscriptDisposition = controller.lastTranscriptDisposition
        snapshot.lastOutcome = controller.lastOutcome
        snapshot.lastOutcomeDate = controller.lastOutcomeDate
        snapshot.focus = controller.hotkeyFocus
        snapshot.language = controller.announcer.language.map { ShownLanguage($0) }
        let keeps = sources.keepsDictations()
        snapshot.historyOn = keeps
        snapshot.expectsToKeepDictations = keeps
        snapshot.savedDictationSession = savedDictationSession
        snapshot.speech = speechReady ? .ready : .notReady
        snapshot.holdToTalk = settings.keyBehavior == .hold
        snapshot.frontmostApp = Self.frontmostAppName()
        let microphone = settings.microphoneName ?? InputDevice.current()?.name
        snapshot.microphone = microphone
        snapshot.quickAsk = sources.quickAsk()
        snapshot.chords = DialInputs.Chords(
            dictationKey: settings.availableInstructionKey(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)?
                .displayName,
            toggleDictation: Self.chord(sources.shortcuts.menuKey(.toggleDictation)),
            pauseDictation: Self.chord(sources.shortcuts.menuKey(.pauseDictation)),
            pasteLast: Self.chord(sources.shortcuts.menuKey(.pasteLastTranscript)),
            copyLast: Self.chord(sources.shortcuts.menuKey(.copyLastTranscript)),
            openDictations: Self.chord(sources.shortcuts.menuKey(.openDictations)),
            recordMeeting: Self.chord(sources.shortcuts.menuKey(.recordMeeting)),
            markMoment: Self.chord(sources.shortcuts.menuKey(.markMoment)))
        snapshot.meetingsAvailable = meetingSource.coordinator != nil
        snapshot.presentingChord = Self.chord(sources.shortcuts.menuKey(.hideWhilePresenting))
        snapshot.presentingHintShown = settings.presentingHintShown
        snapshot.hallmark = snapshot.lastTranscript?.sessionID == hallmarkSession ? hallmark : nil
        host.update(snapshot)
        armSilence(state: snapshot.state, microphone: microphone)
    }

    /// The facts a dictation outcome's notice needs, read when it settles.
    private func noticeContext(speech: NoticeMapping.Speech = .serviceFailed) -> NoticeMapping.Context {
        let microphone = sources.settings.microphoneName ?? InputDevice.current()?.name
        return NoticeMapping.Context(
            microphoneAllowed: sources.microphoneAllowed(),
            device: microphone ?? "The microphone", speech: speech)
    }

    private func noticeSpeech() -> NoticeMapping.Speech {
        let readiness = sources.readiness()
        if let spec = NotchDownload.speechTransfer(readiness, language: sources.settings.language) {
            return .notReady(modelName: spec.displayName, percent: NotchDownload.percent(readiness[spec.id]))
        }
        guard let status = sources.speech() else { return .serviceFailed }
        if status.engines[.ultra] == .loading || status.engines[.ultra] == .notInstalled {
            return .notReady(modelName: SpeechEngineID.ultra.displayName, percent: nil)
        }
        return .serviceFailed
    }

    /// S4: the capture meter qualifies 2.5 s of digital silence. Count only time spent in this listening segment.
    private func armSilence(state: DictationState, microphone: String?) {
        let session: UUID? = if case .listening(_, let id) = state { id } else { nil }
        guard session != silenceSession else { return }
        silenceTask?.cancel()
        silenceTask = nil
        silenceSession = session
        guard let session else { return }
        let name = microphone ?? "the microphone"
        let clock = sources.silenceClock
        let minimumSilence = Duration.seconds(CaptureMeter.digitalSilenceSeconds)
        var earliestCue = clock.now + minimumSilence
        silenceTask = Task { @MainActor [weak self] in
            var reported = false
            while !Task.isCancelled {
                await clock.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                // State changes before the observation callback can cancel this task.
                guard case .listening(_, let current) = self.sources.controller.state, current == session else {
                    earliestCue = clock.now + minimumSilence
                    reported = false
                    continue
                }
                let silent = self.sources.controller.meterReading.digitalSilence
                if silent {
                    // The hub's shared meter can already be silent when a dictation starts or resumes.
                    if !reported, clock.now >= earliestCue {
                        reported = true
                        self.host.silence()
                        self.sources.controller.announcer.noInput(microphone: name)
                    }
                } else if reported {
                    reported = false
                    self.host.silenceCleared()
                }
            }
        }
    }

    // MARK: Screens and environment

    private func observeNotifications() {
        let center = NotificationCenter.default
        let workspace = fullScreenSource.workspace
        screenAvailability = IslandScreenAvailability(
            workspace: workspace, session: DistributedNotificationCenter.default(), live: fullScreenSource.live
        ) { [weak self] suppressed in
            guard let self else { return }
            if suppressed { self.host.setScreenSuppressed(true) }
            self.refreshFullScreen(reason: .spaceOrScreen)
            if !suppressed { self.host.setScreenSuppressed(false) }
        }
        let entries: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
            (workspace, NSWorkspace.screensDidWakeNotification),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (workspace, NSWorkspace.didActivateApplicationNotification),
            (center, NSApplication.didChangeScreenParametersNotification),
            (center, NSWindow.didMoveNotification),
            (center, NSWindow.didResizeNotification),
        ]
        for (source, name) in entries {
            let token = source.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let name = note.name
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { self?.note(name, window: window) }
            }
            observers.append((source, token))
        }
    }

    private func note(_ name: Notification.Name, window: NSWindow?) {
        switch name.rawValue {
        case NSWindow.didMoveNotification.rawValue, NSWindow.didResizeNotification.rawValue:
            guard let window, window === sources.status?.buttonWindow else { return }
            refreshScreens()
        case NSWorkspace.didActivateApplicationNotification.rawValue:
            // An activation in the same Space holds the membrane gate until the probe answers (M10, review 2 F3).
            refreshFullScreen(reason: .activation)
            gaps.refresh(metrics: builtInMetrics())
            host.frontmostChanged()
            return
        case NSWorkspace.activeSpaceDidChangeNotification.rawValue,
            NSApplication.didChangeScreenParametersNotification.rawValue:
            refreshFullScreen()
            refreshScreens()
        default:
            refreshScreens()
        }
        push()
    }

    /// Screen parameters, wake, Space or the status item moved: metrics, placement and gaps.
    private func refreshScreens() {
        let metrics = presentationSource == nil && ClamshellState.read() == .closed ? nil : builtInMetrics()
        availableMetrics = metrics
        let hidden = StatusItemPlacement.isHidden(itemFrame: sources.status?.buttonWindow?.frame, metrics: metrics)
        if hidden != statusItemHidden {
            statusItemHidden = hidden
            StatusItemPlacement.current.hidden = hidden
            sources.notices.statusItemHidden = hidden
        }
        host.setStatusItemHidden(hidden)
        gaps.refresh(metrics: metrics)
    }

    /// The cached fact expires on environment changes, even if the pointer never comes near Halo.
    private func refreshFullScreen(reason: IslandFullScreenPending = .spaceOrScreen) {
        fullScreen.invalidate(reason: reason)
        applyFullScreen()
        probeFullScreen()
    }

    /// Sensor entry can also refresh the fact. Coalesce overlapping reads to the latest environment.
    private func probeFullScreen() {
        guard fullScreenTask == nil, screenAvailability?.suppressed != true else { return }
        fullScreenTask = Task { @MainActor [weak self] in
            while let self, self.screenAvailability?.suppressed != true {
                let generation = self.fullScreen.generation
                let fact = await self.readFullScreen()
                guard self.fullScreen.accept(fact, generation: generation) else { continue }
                self.applyFullScreen()
                break
            }
            self?.fullScreenTask = nil
        }
    }

    private func readFullScreen() async -> IslandFullScreenFact {
        if let read = fullScreenSource.read { return await read() }
        guard let frame = fullScreenReferenceFrame(),
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        else { return .timeout }
        if pid == ProcessInfo.processInfo.processIdentifier {
            // Halo's own window is read from AppKit, never through AX: macOS answers an AX read of Halo's own pid in
            // process on the reader's thread, where AppKit must not run (add-dictation D20).
            return IslandFullScreenProbe.ownFact(
                keyWindowIsFullScreen: NSApp.keyWindow?.styleMask.contains(.fullScreen))
        }
        let outcome = await axReader.read(pid: pid) { IslandFullScreenProbe.fact(pid: pid, screen: frame) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            fullScreenReferenceFrame() == frame, case .value(let fact) = outcome
        else { return .timeout }
        return fact
    }

    private func fullScreenReferenceFrame() -> CGRect? {
        guard let screen = Self.builtInScreen() ?? NSScreen.main,
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        return CGDisplayBounds(number.uint32Value)
    }

    private func applyFullScreen() {
        let old = host.snapshot
        var snapshot = old
        fullScreen.apply(to: &snapshot)
        guard
            snapshot.clickOnly != old.clickOnly || snapshot.fullScreen != old.fullScreen
                || snapshot.fullScreenUnconfirmed != old.fullScreenUnconfirmed
                || snapshot.fullScreenPending != old.fullScreenPending
        else { return }
        host.update(snapshot)
    }

    private func currentSurface() -> HaloSurface {
        if let presentationSource { return presentationSource.surface }
        let preference = HaloSurfacePreference(rawValue: sources.settings.showHaloIn) ?? .automatic
        let selector = SurfaceSelector(
            preference: preference, modelIdentifier: modelIdentifier)
        let builtIn = availableMetrics
        let pointer = builtIn.flatMap { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) ? $0 : nil }
        return selector.surface(pointerMetrics: pointer, builtInMetrics: builtIn, clamshell: false)
    }

    /// Whether this Mac can show the island at all, for Settings' Notch rows (QA F15).
    static func islandAvailable() -> Bool {
        SurfaceSelector.islandAvailable(
            modelIdentifier: modelIdentifier(), builtInMetrics: builtInScreen().flatMap { NotchMetrics.live($0) })
    }

    /// The notched built-in screen, unless it mirrors another display (mirroring goes to the bar, D3).
    private static func builtInScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard NotchMetrics.live(screen) != nil,
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return false }
            let display = CGDirectDisplayID(number.uint32Value)
            return CGDisplayIsBuiltin(display) != 0 && CGDisplayIsInMirrorSet(display) == 0
        }
    }

    private func builtInMetrics() -> NotchMetrics? {
        presentationSource?.metrics ?? Self.builtInScreen().flatMap { NotchMetrics.live($0) }
    }

    // MARK: Helpers

    private func latencySeconds() -> Double? {
        let timing = sources.controller.insertionTiming
        guard let start = timing.keyReleaseHostTime, let end = timing.pasteDispatchHostTime, end > start else {
            return nil
        }
        let milliseconds = MachTimebase.live.milliseconds(from: start, to: end)
        guard milliseconds > 0 else { return nil }
        return Double(milliseconds) / 1_000
    }

    /// "on this Mac · <engine> · <seconds>", with the cleanup model in the help (D5 hallmark, report 17 §3.3).
    static func hallmark(engine: SpeechEngineID?, milliseconds: Int?, cleanupModel: String?)
        -> NotchContentState.Hallmark?
    {
        guard let engine else { return nil }
        var parts = ["on this Mac", engine.displayName]
        if let milliseconds { parts.append(TimerFormat.latency(Double(milliseconds) / 1_000)) }
        let text = parts.joined(separator: " \u{00B7} ")
        guard let cleanupModel else { return NotchContentState.Hallmark(text: text, help: text) }
        let cleanup: String =
            switch cleanupModel {
            case ModelRegistry.s1MiniQ4KM.id: "cleaned up by \(ModelRegistry.s1MiniQ4KM.displayName)"
            default: "cleaned up by \(cleanupModel)"
            }
        return NotchContentState.Hallmark(text: text, help: "\(text) \u{00B7} \(cleanup)")
    }

    private static func frontmostAppName() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return app.localizedName
    }

    /// "Keep notices on screen" as the notice queue takes it.
    static func keep(_ value: KeepNoticesOnScreen) -> NoticeQueue.KeepOnScreen {
        switch value {
        case .standard: .standard
        case .longer: .longer
        case .untilClosed: .untilClosed
        }
    }

    /// A recorded chord as the dial's caption shows it, for example "⌃⇧Space".
    static func chord(_ key: MenuKeyEquivalent?) -> String? {
        guard let key, !key.keyEquivalent.isEmpty else { return nil }
        var text = ""
        if key.modifierMask.contains(.control) { text += "⌃" }
        if key.modifierMask.contains(.option) { text += "⌥" }
        if key.modifierMask.contains(.shift) { text += "⇧" }
        if key.modifierMask.contains(.command) { text += "⌘" }
        return text + (key.keyEquivalent == " " ? "Space" : key.keyEquivalent.uppercased())
    }

    private static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 1 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        let units = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: units, as: UTF8.self)
    }
}
