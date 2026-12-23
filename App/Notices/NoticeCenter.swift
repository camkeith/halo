import AppKit
import CoreGraphics
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import QuartzCore

/// The floating bar as `NoticeCenter` drives it: the presentation the bar draws, or nil.
@MainActor protocol NoticeBarSink: AnyObject {
    func setNotice(_ notice: NoticeQueue.Shown?)
}

/// The one visible toast, drawn in the current Halo window or in the nonactivating panel.
@MainActor protocol NoticeToastSink: AnyObject {
    func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter)
}

/// Halo's one notice center (improve-notch-island D16). It owns the `NoticeQueue`, feeds it through `NoticeMapping`
/// from dictation outcomes, health, model readiness, launch recovery and the store opening, and hands the visible
/// notice to the surface it was posted for: the notch renderer reads `queue`, the floating bar gets `setNotice`. It
/// keeps the status item's 120 s notice line, runs the one-shot notice timer and the return-from-idle poll, shows
/// the one-time tip, and is the only App poster of notice announcements besides `DictationsModel`'s retry.
@MainActor final class NoticeCenter {
    struct RetryResult {
        let words: LastTranscript
        var hallmark: NotchContentState.Hallmark? = nil

        init(words: LastTranscript) {
            self.words = words
        }

        init(committed record: DictationRecord, session: UUID) {
            words = LastTranscript(
                text: record.shownText, rawText: record.rawText, language: DictationsModel.language(record.language),
                time: Date(), cancelled: false, sessionID: session)
            hallmark = IslandLiveLink.hallmark(
                engine: record.engine.flatMap(SpeechEngineID.init), milliseconds: record.decodeMilliseconds,
                cleanupModel: record.cleanupModel)
        }
    }

    /// What a notice's action does (task 9.2). Live: `AppDelegate`; tests pass fakes.
    struct Effects {
        /// Privacy & Security at a pane; System Settings comes forward.
        var openPane: @MainActor (SystemSettingsPane) -> Void = { _ in }
        /// macOS asks for the microphone; nothing comes forward but its question.
        var allowMicrophone: @MainActor () -> Void = {}
        /// Settings › Models; activates Halo.
        var openModels: @MainActor () -> Void = {}
        /// Dictations, on that dictation when given; activates Halo.
        var openDictations: @MainActor (String?) -> Void = { _ in }
        /// Today's note (add-notes-editor D17); activates Halo.
        var openToday: @MainActor () -> Void = {}
        var openMainWindow: @MainActor () -> Void = {}
        var restartSpeech: @MainActor () -> Void = {}
        var downloadModel: @MainActor (ModelSpec.ID) -> Void = { _ in }
        var quitAndReopen: @MainActor () -> Void = {}
        /// The microphone menu (D12) at the pointer.
        var chooseMicrophone: @MainActor () -> Void = {}
        var pasteLast: @MainActor (UUID) -> Void = { _ in }
        var showHalo: @MainActor () -> Void = {}
        /// D10's in-place history retry of a dictation; the new last transcript on success, nil on failure. Never
        /// activates Halo.
        var retry: @MainActor (UUID) async -> RetryResult? = { _ in nil }
        /// Consult the controller directly: the renderer's capture and outcome feeds can lag.
        var canFinishRetry: @MainActor (UUID) -> Bool = { _ in false }
        /// True only when the retried words became the last transcript.
        var adopt: @MainActor (RetryResult) -> Bool = { _ in false }
        /// The frontmost app's name for D13's "Paste into <app>".
        var frontmostApp: @MainActor () -> String? = { nil }
    }

    struct Dependencies {
        var clock: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
        var announce: @MainActor (HaloNotice.Announcement) -> Void = NoticeCenter.postAnnouncement
        /// Seconds since the user's last input, sampled at notice deadlines and by the 1 Hz return poll
        /// only while `NoticeQueue.needsIdlePolling`.
        var idleSeconds: @MainActor () -> TimeInterval = NoticeCenter.liveIdleSeconds
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var defaults: UserDefaults = .standard
        /// Keys whose fact a visible Halo window already shows (onboarding's ledger, Settings › Models, Dictations).
        var shownByHaloWindow: @MainActor () -> Set<String> = { [] }
        /// The bound Show Halo Controls chord for T1; nil keeps the tip back until one is bound.
        var tipChord: @MainActor () -> String? = { nil }
        /// At action time the coordinator may already have moved on from the observed readiness snapshot.
        var liveModelReadiness: (@MainActor (ModelSpec.ID) -> ModelReadiness?)?
        /// macOS never asked about the microphone, so B1 asks: the pane it opens otherwise does not list Halo yet.
        var microphoneNeverAsked: @MainActor () -> Bool = { false }
        var effects = Effects()
    }

    /// T1 was shown once (D16).
    static let tipShownKey = DictationSettings.Key.tipShown
    /// `kCGAnyInputEventType` is a C macro Swift does not import; `~0` is the same value.
    static let anyInputEventType = CGEventType(rawValue: ~0)!

    private(set) var queue: NoticeQueue
    /// The notch renderer redraws after a change the center made on its own (a post, a timer, the bar's action).
    var onChange: (@MainActor () -> Void)?
    /// A new notice samples the current preference and pointer, independently of the last capture.
    var selectSurface: (@MainActor () -> NoticeQueue.Surface)?
    weak var bar: (any NoticeBarSink)?
    weak var toast: (any NoticeToastSink)?
    var usesToasts: Bool { toast != nil }
    weak var status: (any NotchStatusSink)?
    /// Halo's status item is parked behind the housing (D7 (4)).
    var statusItemHidden = false {
        didSet { if oldValue != statusItemHidden { syncStatusLine() } }
    }

    private var deps: Dependencies
    private var noticeTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    #if DEBUG
        var scheduledTimerCount: Int { [noticeTask, idleTask].compactMap { $0 }.count }
    #endif
    private var barNotice: NoticeQueue.Shown?
    private var personal: (id: UUID, payload: PersonalNotice)?
    /// Live feature toasts by their queue key (`postToast`).
    private var features: [String: (id: UUID, toast: FeatureToast)] = [:]
    /// The newest settled dictation, and the one whose transcription failed (D10's Retry and Open).
    private(set) var latestSession: UUID?
    private var savedSession: UUID?
    private var failedSession: UUID?
    private var retriesInFlight: Set<UUID> = []
    private var recoveredID: String?
    private var eligibleHealth: NoticeMapping.Health?
    private var readiness: [ModelSpec.ID: ModelReadiness] = [:]
    /// Models seen downloading this session: only their ready posts M2 or M6.
    private var downloaded: Set<ModelSpec.ID> = []

    init(_ deps: Dependencies = Dependencies()) {
        self.deps = deps
        queue = NoticeQueue(tipShown: deps.defaults.bool(forKey: Self.tipShownKey))
    }

    // MARK: Inputs

    /// Posts one notice. `redraw` false when the notch renderer posts from inside its own frame and draws next.
    func post(_ notice: HaloNotice, redraw: Bool = true, surface: NoticeQueue.Surface? = nil) {
        refreshWindows()
        var notice = notice
        if notice.row == .b1, deps.microphoneNeverAsked() { notice.action = NoticeCatalog.allowMicrophone }
        queue.post(notice, at: deps.clock(), surface: surface ?? selectSurface?())
        if redraw { changed() } else { sync() }
    }

    /// The queue gets an opaque token. The private copy and closure live only while the toast can show.
    func postPersonal(_ notice: PersonalNotice) {
        guard usesToasts else { return }
        let id = UUID()
        personal = (id, notice)
        let confirmation: Bool
        if case .teachHaloConfirm = notice.notice { confirmation = true } else { confirmation = false }
        post(NoticeCatalog.personal(id: id, confirmation: confirmation, actionable: notice.action != nil))
    }

    func personalNotice(for notice: HaloNotice) -> PersonalNotice? {
        guard let personal, notice.personalID == personal.id, let shown = queue.visible,
            liveCard(presentationID: shown.presentationID, surface: shown.surface)?.notice == notice
        else { return nil }
        return personal.payload
    }

    // MARK: Feature toasts (the presenter API for Ask, meetings and later features)

    /// A toast another feature posts. The feature owns its words and actions; the center owns the queue position,
    /// timing, the one announcement, Hide While Presenting and capture suppression, and one-shot dispatch from the
    /// live toast only. The words follow the notice rule: predefined copy and counts, never transcript text, a
    /// file path, clipboard contents or a raw error.
    struct FeatureToast {
        struct Action {
            var title: String
            /// The VoiceOver hint, for example "Move this meeting to Trash."
            var hint: String?
            /// Runs from the live toast only. Return false when the target is gone or no longer eligible: the
            /// toast stays and nothing is consumed. Return true and the toast closes; the action never runs again.
            var perform: @MainActor () -> Bool

            init(_ title: String, hint: String? = nil, perform: @escaping @MainActor () -> Bool) {
                self.title = title
                self.hint = hint
                self.perform = perform
            }
        }

        /// Coalescing identity within the feature, for example "ask.answer.<thread id>": a newer toast with the
        /// same key replaces the older one and retires its actions.
        var key: String
        var title: String
        var detail: String?
        /// P1 to P3; P0 is reserved for the dictation hotkey.
        var tier: HaloNotice.Tier = .p1
        var role: HaloNotice.Role = .info
        /// Seconds at the Standard "Keep notices on screen" setting; nil keeps the catalog lifetime for the tier.
        var life: TimeInterval?
        var primary: Action?
        /// Shown only beside a primary action.
        var secondary: Action?
    }

    /// Posts a feature toast. False when this app has no toast presenter (a test host without one).
    @discardableResult func postToast(_ toast: FeatureToast) -> Bool {
        guard usesToasts else { return false }
        let id = UUID()
        var toast = toast
        if toast.primary == nil { toast.secondary = nil }
        let notice = NoticeCatalog.feature(
            id: id, key: toast.key, title: toast.title, detail: toast.detail, tier: toast.tier, role: toast.role,
            actionVerb: toast.primary?.title, life: toast.life)
        features[notice.key] = (id, toast)
        post(notice)
        return true
    }

    /// The feature's condition no longer holds (the meeting was deleted, the answer was read): its toast and
    /// actions go, visible or queued.
    func retireToast(key: String) {
        let key = NoticeCatalog.featureKeyPrefix + key
        guard features.removeValue(forKey: key) != nil else { return }
        resolve(key: key)
    }

    /// The live feature toast behind a rendered notice, or nil once it was replaced, closed or expired.
    func featureToast(for notice: HaloNotice) -> FeatureToast? {
        guard let id = notice.featureID, let entry = features[notice.key], entry.id == id,
            let shown = queue.visible,
            liveCard(presentationID: shown.presentationID, surface: shown.surface)?.notice == notice
        else { return nil }
        return entry.toast
    }

    /// A rendered feature button. The action runs once; a refused action leaves the toast as it was.
    func actOnFeature(
        _ notice: HaloNotice, secondary: Bool, presentationID: UUID, surface: NoticeQueue.Surface
    ) {
        guard liveCard(presentationID: presentationID, surface: surface)?.notice == notice,
            let id = notice.featureID, let entry = features[notice.key], entry.id == id,
            let action = secondary ? entry.toast.secondary : entry.toast.primary
        else { return }
        // Claim before running, so a re-entrant click cannot run it twice.
        features[notice.key] = nil
        guard action.perform() else {
            if features[notice.key] == nil { features[notice.key] = entry }
            return
        }
        // The action may have posted a replacement under the same key; only this toast closes.
        if queue.visible?.presentationID == presentationID {
            queue.close(at: deps.clock())
        }
        changed()
    }

    /// The notice's condition no longer holds.
    func resolve(key: String) {
        queue.resolve(key: key, at: deps.clock())
        changed()
    }

    /// A dictation settled: its outcome's row, if any (D1 to D12, B1, B2, B4, B5).
    func dictationEnded(_ outcome: DictationOutcome, sessionID: UUID, context: NoticeMapping.Context) {
        latestSession = sessionID
        savedSession = context.saved ? sessionID : nil
        failedSession = outcome == .failed(.transcriptionFailed) && context.audioKept ? sessionID : nil
        queue.retireDictationActions(except: sessionID, at: deps.clock())
        guard var notice = NoticeMapping.notice(for: outcome, context: context) else {
            changed()
            return
        }
        notice.sourceSessionID = sessionID
        post(notice)
    }

    /// A voice command failed before it had words: the dictation row for that failure, with the last dictation's own
    /// notice actions left as they are (add-voice-commands D2).
    func commandFailed(_ failure: DictationFailure, context: NoticeMapping.Context) {
        post(NoticeMapping.notice(for: failure, context: context))
    }

    /// Paste Last's write was rejected. No session settled, so the session state stays; the same row posts again for
    /// each attempt, which renews the toast and repeats its announcement.
    func pasteLastRejected(_ failure: DictationFailure, sessionID: UUID?) {
        var notice = NoticeMapping.notice(for: failure)
        notice.sourceSessionID = sessionID
        post(notice)
    }

    /// Withdraw every notice and retry tied to a deleted dictation.
    func dictationsDeleted(_ sessions: Set<UUID>) {
        guard !sessions.isEmpty else { return }
        if let latestSession, sessions.contains(latestSession) { self.latestSession = nil }
        if let savedSession, sessions.contains(savedSession) { self.savedSession = nil }
        if let failedSession, sessions.contains(failedSession) { self.failedSession = nil }
        if let recoveredID, let session = UUID(uuidString: recoveredID), sessions.contains(session) {
            self.recoveredID = nil
        }
        queue.retireDictationActions(for: sessions, at: deps.clock())
        changed()
    }

    /// A dictation ended in Ready on the notch: T1, once ever (D16).
    func readyOnNotch(redraw: Bool = true) {
        guard !queue.tipShown, let chord = deps.tipChord() else { return }
        post(NoticeCatalog.t1(chord: chord), redraw: redraw, surface: .notch)
    }

    /// H1 to H4 for newly eligible problems, including unchanged problems after setup completes.
    func health(_ new: NoticeMapping.Health, needsAttention: Bool) {
        let eligible = needsAttention ? new : nil
        let diff = NoticeMapping.health(from: eligibleHealth, to: eligible)
        eligibleHealth = eligible
        apply(diff)
    }

    /// M2 to M6 from a readiness change.
    func readiness(_ new: [ModelSpec.ID: ModelReadiness]) {
        for (id, state) in new {
            switch state {
            case .downloading, .verifying: downloaded.insert(id)
            case .missing, .queued, .paused, .ready, .failed: break
            }
        }
        var diff = NoticeMapping.readiness(
            from: readiness, to: new, downloaded: downloaded,
            name: { id in ModelRegistry.all.first { $0.id == id }?.displayName ?? id })
        readiness = new
        for index in diff.posts.indices {
            switch diff.posts[index].row {
            case .m3, .m4, .m5: diff.posts[index].modelFailureID = UUID()
            default: break
            }
        }
        apply(diff)
    }

    /// Launch recovery finished (L1); its Open selects the newest recovered dictation.
    func recovered(count: Int, newestID: String) {
        recoveredID = newestID
        var notice = NoticeCatalog.l1(count: count)
        notice.sourceSessionID = UUID(uuidString: newestID)
        post(notice)
    }

    /// The library opened (H5 resolves) or could not open (H5).
    func storeOpened(_ opened: Bool) {
        if opened { resolve(key: NoticeCatalog.h5().key) } else { post(NoticeCatalog.h5()) }
    }

    /// The Mac woke: the same P2 key may show once more.
    func wake() {
        queue.wake()
    }

    private func apply(_ diff: NoticeMapping.Diff) {
        guard !diff.posts.isEmpty || !diff.resolved.isEmpty else { return }
        let now = deps.clock()
        var conditions = queue.conditions
        conditions.shownByHaloWindow = deps.shownByHaloWindow()
        let superseded = diff.posts.filter {
            $0.modelFailureID != nil && conditions.shownByHaloWindow.contains($0.key)
        }.map(\.key)
        queue.resolve(keys: Set(diff.resolved + superseded), conditions: conditions, at: now)
        let surface = diff.posts.isEmpty ? nil : selectSurface?()
        for notice in diff.posts { queue.post(notice, at: now, surface: surface) }
        changed()
    }

    // MARK: The notch renderer's calls (it redraws itself)

    /// The renderer's conditions; the Halo window suppression is the center's.
    func apply(_ conditions: NoticeQueue.Conditions) {
        var conditions = conditions
        conditions.shownByHaloWindow = deps.shownByHaloWindow()
        queue.update(conditions, at: deps.clock())
        sync()
    }

    /// The dictation key went down: a visible notice retracts in the same frame.
    func hotkeyDown() {
        queue.hotkeyDown(at: deps.clock())
        sync()
    }

    func setHovering(_ hovering: Bool) {
        queue.setHovering(hovering, at: deps.clock())
        sync()
    }

    func setToastInteraction(_ interacting: Bool, presentationID: UUID) {
        guard let surface = queue.visible?.surface,
            liveCard(presentationID: presentationID, surface: surface) != nil
        else { return }
        setHovering(interacting)
    }

    func setFloatingHover(_ hovering: Bool, for notice: HaloNotice) {
        guard let shown = queue.visible, shown.surface == .floatingBar, shown.notice == notice else { return }
        setHovering(hovering)
    }

    func expand() {
        queue.expand(at: deps.clock())
        sync()
    }

    /// The status figure was clicked: its notice shows in place (D12).
    func showStatusFigure() {
        queue.showStatusFigure(at: deps.clock())
        sync()
    }

    func close() {
        queue.close(at: deps.clock())
        sync()
    }

    /// An announcement that is not a notice's: Hide While Presenting turning on (D8).
    func announce(_ text: String) {
        deps.announce(.init(text: text, priority: .medium))
    }

    // MARK: Actions (task 9.2)

    func closeCard(presentationID: UUID, surface: NoticeQueue.Surface) {
        guard liveCard(presentationID: presentationID, surface: surface) != nil else { return }
        close()
    }

    /// A rendered button belongs to one live presentation on one surface, not to the durable menu home.
    func actOnCard(_ notice: HaloNotice, presentationID: UUID, surface: NoticeQueue.Surface) {
        guard liveCard(presentationID: presentationID, surface: surface)?.notice == notice else { return }
        if notice.featureID != nil {
            actOnFeature(notice, secondary: false, presentationID: presentationID, surface: surface)
            return
        }
        if notice.row == .personal {
            guard let action = personalNotice(for: notice)?.action else { return }
            personal = nil
            queue.close(at: deps.clock())
            changed()
            action()
            return
        }
        act(on: notice)
    }

    private func liveCard(presentationID: UUID, surface: NoticeQueue.Surface) -> NoticeQueue.Shown? {
        guard let shown = queue.visible, shown.surface == surface, shown.presentationID == presentationID,
            shown.deadline.map({ deps.clock() < $0 }) ?? true
        else { return nil }
        return shown
    }

    /// The user chose the notice's action: it closes, then its effect runs.
    func act(on notice: HaloNotice) {
        guard notice.featureID == nil else { return }
        switch notice.row {
        case .personal: return
        case .m3, .m4, .m5:
            actOnModelFailure(notice)
            return
        default: break
        }
        if queue.visible?.notice == notice {
            queue.close(at: deps.clock())
            changed()
        }
        guard let action = notice.action else { return }
        switch action.effect {
        case .openPrivacy: deps.effects.openPane(Self.pane(for: notice.row))
        case .allowMicrophone: deps.effects.allowMicrophone()
        case .openModels: deps.effects.openModels()
        case .chooseMicrophone: deps.effects.chooseMicrophone()
        case .restartSpeech: deps.effects.restartSpeech()
        case .pasteLast:
            guard let session = notice.sourceSessionID, session == latestSession else { return }
            deps.effects.pasteLast(session)
        case .openLastDictation:
            guard let session = notice.sourceSessionID, session == latestSession else { return }
            deps.effects.openDictations(DictationHistory.key(session))
        case .openDictations: deps.effects.openDictations(nil)
        case .openToday: deps.effects.openToday()
        case .openRecovered:
            if let recoveredID { deps.effects.openDictations(recoveredID) }
        case .retryTranscription:
            guard let session = notice.sourceSessionID else { return }
            Task { await self.retry(session: session) }
        case .showHalo: deps.effects.showHalo()
        case .quitAndReopen: deps.effects.quitAndReopen()
        case .downloadModel, .personal, .feature:
            break  // These actions are handled only by their live presentation.
        }
    }

    private func actOnModelFailure(_ notice: HaloNotice) {
        let prefix = NoticeCatalog.modelKey("")
        guard notice.modelFailureID != nil, queue.visible?.notice == notice,
            notice.key.hasPrefix(prefix), let action = notice.action
        else { return }
        let id = String(notice.key.dropFirst(prefix.count))
        guard case .failed? = readiness[id] else { return }
        if let read = deps.liveModelReadiness, read(id) != readiness[id] { return }

        queue.close(at: deps.clock())
        switch action.effect {
        case .downloadModel: deps.effects.downloadModel(id)
        case .openModels: deps.effects.openModels()
        default: break
        }
        changed()
    }

    /// D10's Retry: the history pass in place. Success posts D13 with Paste; failure posts D10's `retried` form,
    /// whose action opens the dictation in Dictations. Once the controller no longer owns this failure, the
    /// history pass can still keep its result but must not publish another notice.
    func retry(session: UUID) async {
        guard session == failedSession, session == latestSession, deps.effects.canFinishRetry(session) else { return }
        guard retriesInFlight.insert(session).inserted else { return }
        defer { retriesInFlight.remove(session) }
        let result = await deps.effects.retry(session)
        guard session == failedSession, session == latestSession, deps.effects.canFinishRetry(session) else { return }
        guard let result else {
            var notice = NoticeCatalog.d10(retried: true)
            notice.sourceSessionID = session
            post(notice)
            return
        }
        guard result.words.sessionID == session, deps.effects.adopt(result) else { return }
        failedSession = nil
        var notice = NoticeCatalog.d13(app: deps.effects.frontmostApp() ?? "the current app")
        notice.sourceSessionID = session
        post(notice)
    }

    /// The Privacy & Security pane each Open Privacy & Security row needs.
    static func pane(for row: HaloNotice.Row) -> SystemSettingsPane {
        switch row {
        case .d4, .d5, .h3: .typing
        case .h2: .inputMonitoring
        default: .microphone
        }
    }

    /// Where a notice homed in the menu line or Halo Needs Attention goes while the status item is hidden (D7 (4)).
    func homeFallback(for notice: HaloNotice) -> StatusItemPlacement.Fallback? {
        StatusItemPlacement.fallback(for: notice, statusItemHidden: statusItemHidden)
    }

    /// More can carry a copied menu item. Revalidate the exact notice and its lifetime at dispatch.
    func actOnMenuLine(_ notice: HaloNotice, openHome: Bool) {
        guard !usesToasts, queue.menuLine(at: deps.clock()) == notice else { return }
        if openHome {
            switch homeFallback(for: notice) {
            case .dictations:
                let id = notice.sourceSessionID.flatMap { $0 == savedSession ? DictationHistory.key($0) : nil }
                deps.effects.openDictations(id)
            case .mainWindow: deps.effects.openMainWindow()
            case nil: break
            }
        } else {
            act(on: notice)
        }
    }

    // MARK: Output

    private func refreshWindows() {
        var conditions = queue.conditions
        let shown = deps.shownByHaloWindow()
        guard conditions.shownByHaloWindow != shown else { return }
        conditions.shownByHaloWindow = shown
        queue.update(conditions, at: deps.clock())
    }

    /// A change the renderer did not make: sync, then the notch redraws.
    private func changed() {
        sync()
        onChange?()
    }

    /// Hands the state out: announcements once each, the bar's notice, the menu line, the tip flag and the timers.
    private func sync() {
        let announcements = queue.takeAnnouncements()
        if let personal, !queue.containsPersonalNotice(personal.id) { self.personal = nil }
        features = features.filter { queue.containsFeatureNotice($0.value.id) }
        toast?.setNotice(queue.visible, center: self)
        for announcement in announcements { deps.announce(announcement) }
        let forBar = usesToasts ? nil : queue.visible.flatMap { $0.surface == .floatingBar ? $0 : nil }
        if forBar?.presentationID != barNotice?.presentationID || forBar?.notice != barNotice?.notice {
            barNotice = forBar
            bar?.setNotice(forBar)
        }
        syncStatusLine()
        if queue.tipShown, !deps.defaults.bool(forKey: Self.tipShownKey) {
            deps.defaults.set(true, forKey: Self.tipShownKey)
        }
        armTimer()
        armIdlePoll()
    }

    private func syncStatusLine() {
        status?.setNoticeLine(usesToasts ? nil : queue.menuLine(at: deps.clock()), center: self)
    }

    private func armTimer() {
        noticeTask?.cancel()
        noticeTask = nil
        guard let deadline = queue.nextDeadline else { return }
        noticeTask = Task { @MainActor [weak self, clock = deps.clock, sleep = deps.sleep] in
            guard !Task.isCancelled else { return }
            let remaining = deadline - clock()
            if remaining > 0 { try? await sleep(.seconds(remaining)) }
            guard let self, !Task.isCancelled else { return }
            let now = clock()
            let idleSeconds = self.queue.needsIdlePolling ? self.deps.idleSeconds() : 0
            self.queue.tick(at: now, idleSeconds: idleSeconds)
            self.changed()
        }
    }

    /// Once a second, only while a P2 shown during idle waits for the user's return.
    private func armIdlePoll() {
        guard queue.needsIdlePolling else {
            idleTask?.cancel()
            idleTask = nil
            return
        }
        guard idleTask == nil else { return }
        idleTask = Task { @MainActor [weak self, sleep = deps.sleep] in
            while !Task.isCancelled {
                try? await sleep(.seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.queue.tick(at: self.deps.clock(), idleSeconds: self.deps.idleSeconds())
                guard self.queue.needsIdlePolling else {
                    self.idleTask = nil
                    self.changed()
                    return
                }
                self.changed()
            }
        }
    }

    // MARK: Live

    static func liveIdleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInputEventType)
    }

    static func postAnnouncement(_ announcement: HaloNotice.Announcement) {
        let priority: NSAccessibilityPriorityLevel = announcement.priority == .high ? .high : .medium
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: announcement.text, .priority: priority.rawValue])
    }
}
