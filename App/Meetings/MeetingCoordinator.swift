import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation
import Synchronization

/// What a meeting is doing, for the bar, the status menu, the library refresh and, later, always-on (D19).
enum MeetingActivity: Sendable, Equatable {
    case idle
    case recording(String)
    case paused(String)
    case processing(String)

    /// A meeting records or is paused: every surface names Stop, and Option-Cmd-R stops it (add-notch-meetings D8).
    var isOpen: Bool {
        switch self {
        case .recording, .paused: true
        case .idle, .processing: false
        }
    }
}

/// How a meeting was started: the shortcut, the menu or the dial, or Record on an offer.
enum MeetingStartSource: Sendable, Equatable {
    case manual
    case offer(CallCandidate)
}

/// Runs meetings (add-meeting-capture D1, D5, D9 to D15, D19): starts and stops them, the first-use gate, in-person
/// starts, the power assertion and forced sleep, the free-space floor, the record offer, auto-stop and Resume, the
/// calendar link, live captions and bleed gating, the post-meeting pass, the notices and the announcements. Every
/// outside effect goes through `Dependencies`, so tests run it on fakes and a temporary store.
@MainActor @Observable final class MeetingCoordinator {
    struct Dependencies {
        var store: any MeetingStore
        var speech: any MeetingSpeech
        var makeMic: @MainActor () -> any MeetingMicSource
        var makeSystemAudio: @MainActor (SystemAudioTap.Scope) -> any SystemAudioSource
        var probe: any TapProbeRunner
        var calendar: CalendarLink
        var settings: MeetingSettings
        /// The dictation language a meeting starts in (D9).
        var language: @MainActor () -> DictationLanguage
        var power: any PowerAssertion
        var sleep: any SleepNotifier
        /// Free bytes on the store's volume, or nil when unknown.
        var freeBytes: @MainActor () -> Int64?
        var route: @MainActor () -> OutputRoute
        var hideState: @MainActor () -> CaptureHideState
        /// The Hide while presenting chord's name, or nil when none is set.
        var presentingChord: @MainActor () -> String?
        var pasteboard: any PasteboardWriting
        var announcer: MeetingAnnouncer
        var clock: any Clock<Duration>
        var now: @MainActor () -> Date
        var hostNow: @Sendable () -> UInt64
        var timebase: MachTimebase
        /// Whether the current Terms are accepted: nothing records before that, as with dictation.
        var termsAccepted: @MainActor () -> Bool
        /// Whether the speaker model is installed and verified (add-meeting-speakers D11).
        var speakerModelReady: @MainActor () -> Bool
    }

    /// A stopped meeting that Resume can continue for 2 minutes after `availableAt` (D12). The gap stored on
    /// Resume runs from `stoppedAt`, which for a sleep stop is the sleep, not the wake. Each automatic stop has its
    /// own `stopID`, so a toast's Resume and Delete act only on the stop that posted them (#116).
    private struct Resumable {
        let stopID = UUID()
        var id: String
        var stoppedAt: Date
        var availableAt: Date
        var durationMs: Int
        var audioScope: SystemAudioTap.Scope?

        var deadline: Date { availableAt.addingTimeInterval(MeetingCoordinator.resumeSeconds) }
    }

    /// The sleep stop and wake recovery share this recording's finalization state.
    @MainActor private final class SleepStop {
        let recording: Live
        let stoppedAt: Date
        var stopTask: Task<Void, Never>?
        var recovery: Task<Bool, Never>?
        var finalizing = false

        init(recording: Live, stoppedAt: Date) {
            self.recording = recording
            self.stoppedAt = stoppedAt
        }
    }

    /// The meeting being recorded.
    private final class Live {
        let id: String
        let recorder: MeetingRecorder
        let captions: LiveCaptions
        let offsetMs: Int
        let redactionGeneration: Int
        var audioScope: SystemAudioTap.Scope?
        var inPerson: Bool
        var candidate: CallCandidate?
        var calendarEnd: Date?
        var lastSpeech: Date
        var anySpeech = false
        var vadRuns = false
        var candidateGoneSince: Date?
        var route: OutputRoute
        var speakersSince: Int?
        var speakerRanges: [Range<Int>] = []
        var bleed: BleedDetector
        var gateSince: Int?
        var lastDiskCheck: Date
        var othersLostShown = false
        /// Meeting audio turned out not to be allowed, so the Others track holds only silence.
        var othersSilent = false
        var paused = false
        /// Me's live updates since the call's last one, about one a second: many mean that the call's captions could not
        /// open or are stuck.
        var updatesWithoutCall = 0
        /// Keeps the call that the microphone hears out of the captions card's Me row (add-notch-meetings D13). It
        /// holds words only while the card shows.
        var echo = CaptionEchoFilter()
        /// The card shows no words said before this: they are in another language, or were said before the In person
        /// switch changed whose they are.
        var captionsFrom = 0

        init(
            id: String, recorder: MeetingRecorder, captions: LiveCaptions, offsetMs: Int, inPerson: Bool,
            route: OutputRoute, now: Date, redactionGeneration: Int, audioScope: SystemAudioTap.Scope?
        ) {
            self.id = id
            self.recorder = recorder
            self.captions = captions
            self.offsetMs = offsetMs
            self.redactionGeneration = redactionGeneration
            self.audioScope = audioScope
            self.inPerson = inPerson
            self.route = route
            bleed = BleedDetector(route: route)
            lastSpeech = now
            lastDiskCheck = now
        }

        /// Where the recording is now on the meeting timeline.
        var milliseconds: Int { offsetMs + recorder.recordedMilliseconds }

        /// The call's own audio is being recorded.
        var recordsCall: Bool { recorder.othersRecording && !othersSilent }

        /// The call's own audio is recorded and transcribed.
        var captionsCall: Bool { recordsCall && updatesWithoutCall < MeetingCoordinator.callCaptionsLateUpdates }

        /// Whether the sound played through the speakers at some time from `start` to `end`.
        func onSpeakers(from start: Int, to end: Int) -> Bool {
            speakerRanges.contains { $0.lowerBound < end && start < $0.upperBound }
                || speakersSince.map { $0 < end } ?? false
        }
    }

    static let callEndedSeconds: TimeInterval = 10
    static let callCaptionsLateUpdates = 15
    static let calendarGraceSeconds: TimeInterval = 120
    static let quietBeforeCalendarStopSeconds: TimeInterval = 60
    static let silenceSeconds: TimeInterval = 15 * 60
    static let resumeSeconds: TimeInterval = 120
    static let diskCheckSeconds: TimeInterval = 60
    static let sleepAcknowledgeDeadline = Duration.seconds(20)
    static let refuseBelowBytes: Int64 = 1_000_000_000
    static let warnBelowBytes: Int64 = 2_000_000_000

    private(set) var activity: MeetingActivity = .idle
    /// The recording's length on the meeting timeline, for the bar and the status menu timer.
    private(set) var elapsedMilliseconds = 0
    /// The call the status menu offers to record ("Record Zoom call"), while it lasts.
    private(set) var offer: CallCandidate?
    /// Ticks handled, so tests can wait for one.
    private(set) var ticks = 0

    /// Posts a notice, or the summary's or a mark's toast (no notice), through `NoticeCenter.postToast`; false when no
    /// presenter took it.
    @ObservationIgnored var onToast: (@MainActor (MeetingNotice?, NoticeCenter.FeatureToast) -> Bool)?
    /// Withdraws a toast by its key (`NoticeCenter.retireToast`).
    @ObservationIgnored var onRetireToast: (@MainActor (String) -> Void)?
    /// A toast's Delete moved the meeting to Trash: the library registers Undo for the change set (TRASH FIRST).
    @ObservationIgnored var onTrashedMeeting: (@MainActor (String, String) -> Void)?
    /// A start that waits for the Terms: the owner agrees, then starts again.
    @ObservationIgnored var onTermsNeeded: (@MainActor () -> Void)?
    /// Opens the first-use window (D14); its Continue calls `consentContinued()`.
    @ObservationIgnored var onFirstUse: (@MainActor () -> Void)?
    @ObservationIgnored var onOpenMeeting: (@MainActor (String) -> Void)?
    @ObservationIgnored var onOpenSettings: (@MainActor () -> Void)?
    @ObservationIgnored var willCapture: (@MainActor () -> Void)?
    /// The live captions card's words (add-notch-meetings D13), set only while the card shows: each update of a track,
    /// with the words of the call that the microphone picked up left out of Me.
    @ObservationIgnored var onCaption: (@MainActor (MeetingTrack, LiveTranscriptUpdate) -> Void)? {
        didSet { if onCaption == nil { live?.echo.clear() } }
    }
    /// Whether a moment can be marked now: a meeting records and is not paused. Mark Moment's chord is Halo's only then
    /// (add-notch-meetings D14).
    @ObservationIgnored var onCanMark: (@MainActor (Bool) -> Void)?
    /// The recording meeting's language or In person switch changed: the card starts over without the words it has.
    @ObservationIgnored var onCaptionsRestarted: (@MainActor () -> Void)?
    /// A final transcript was written, so its summary can start (add-meeting-notes).
    @ObservationIgnored var onTranscript: (@MainActor (String) -> Void)?
    @ObservationIgnored let postPass: MeetingPostPass

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var live: Live?
    @ObservationIgnored private var starting = false
    /// Set while `stop` saves: a start or resume waits for it, so the save never releases a new recording's power
    /// assertion or overwrites its activity.
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var pendingStart: MeetingStartSource?
    @ObservationIgnored private var resumable: Resumable?
    /// The stop whose toast is up, so only that toast is retired; nil once it closed or was retired.
    @ObservationIgnored private var postedStop: UUID?
    /// The meeting the posted stop toast acts on, so a delete elsewhere retires it.
    @ObservationIgnored private var postedStopMeetingID: String?
    /// The meeting the recovery toast's Open shows, so a delete elsewhere retires it.
    @ObservationIgnored private var recoveredMeetingID: String?
    /// The meeting the summary toast's Open shows, so opening or deleting another one leaves it.
    @ObservationIgnored private var summaryMeetingID: String?
    /// The meeting pages on screen by owner, each with whether its window is key now.
    @ObservationIgnored private var pages: [UUID: (meetingID: String, isKey: @MainActor () -> Bool)] = [:]
    /// Withdraws the Resume offer at its deadline, even while its toast is hovered or queued.
    @ObservationIgnored private var stopExpiry: Task<Void, Never>?
    /// The work the last toast button started (Resume, Delete, Open), so tests can wait for it.
    @ObservationIgnored private(set) var toastWork: Task<Void, Never>?
    @ObservationIgnored private var latestActivity = CallActivity.idle
    @ObservationIgnored private var offered: Set<pid_t> = []
    @ObservationIgnored private var suppressed: Set<pid_t> = []
    @ObservationIgnored private var activeDictations: Set<UUID> = []
    @ObservationIgnored private var pendingOffer: CallCandidate?
    /// The recording a forced sleep stopped, until the wake.
    @ObservationIgnored private var slept: SleepStop?
    @ObservationIgnored private var writes: Task<Void, Never>?

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        postPass = MeetingPostPass(store: dependencies.store, speech: dependencies.speech)
        postPass.onFinished = { [weak self] id, written in
            guard let self else { return }
            if written { self.onTranscript?(id) }
            guard self.activity == .processing(id) else { return }
            self.activity = .idle
        }
    }

    /// Starts listening for forced sleep and wake (D5).
    func activate() {
        dependencies.sleep.start(
            willSleep: { [weak self] acknowledge in
                Task { @MainActor in
                    guard let self else { return acknowledge() }
                    self.systemWillSleep(acknowledge)
                }
            },
            didWake: { [weak self] in
                Task { @MainActor in await self?.systemDidWake() }
            })
    }

    /// The app is quitting: the assertion goes; an open journal is recovered at the next launch.
    func applicationWillTerminate() {
        onCanMark?(false)
        dependencies.power.release()
        dependencies.sleep.stop()
    }

    /// The meeting being recorded or paused.
    var currentMeetingID: String? { live?.id }

    /// Show live captions while recording (add-notch-meetings D13), for the dial, the status menu and the card.
    var showsLiveCaptions: Bool {
        get { dependencies.settings.showLiveCaptions }
        set { dependencies.settings.showLiveCaptions = newValue }
    }

    /// The call plays through the speakers and Halo does not record or transcribe it, so nothing can tell the person's
    /// words from the call's and the captions card shows none (add-notch-meetings D13).
    var captionsNeedCallAudio: Bool {
        guard let live else { return false }
        return !live.inPerson && live.speakersSince != nil && !live.captionsCall
    }

    /// The louder track's smoothed level for the bar.
    var level: Double { live?.recorder.level ?? MicrophoneCapture.floor }

    // MARK: Commands

    /// Starts a meeting. The first start opens the first-use window instead and waits for its Continue (D14).
    func start(source: MeetingStartSource) async {
        guard live == nil, !starting, !stopping, pendingStart == nil else { return }
        guard dependencies.termsAccepted() else {
            onTermsNeeded?()
            return
        }
        guard dependencies.settings.consentShown else {
            pendingStart = source
            onFirstUse?()
            return
        }
        await begin(source, firstUse: false)
    }

    /// The first-use window's Continue: consent is given and the meeting starts at once with the Me track.
    func consentContinued() async {
        dependencies.settings.consentShown = true
        guard let source = pendingStart else { return }
        pendingStart = nil
        await begin(source, firstUse: true)
    }

    /// The first-use window closed without Continue: nothing records.
    func firstUseCancelled() {
        pendingStart = nil
    }

    /// The first-use window's probe read non-zero samples: the Others track joins the meeting already recording.
    func othersGranted() {
        dependencies.settings.lastProbe = .granted
        guard let live, !live.inPerson, !live.recorder.othersRecording, let scope = live.audioScope else { return }
        live.recorder.startOthers(dependencies.makeSystemAudio(scope))
        guard !live.paused else { return }  // The recorder starts the new track on Resume.
        let id = live.id
        let result: OthersCaptured = live.recorder.othersRecording ? .yes : .no
        write { store in try await store.setOthersCaptured(id: id, result) }
        HaloLog.app.notice("meeting others=\(result.rawValue, privacy: .public)")
    }

    /// Calendar was allowed in the first-use window while a meeting records (D14): the event in progress names the
    /// meeting if it still has the default title, and its end drives auto-stop.
    func calendarGranted() async {
        guard let live, live.calendarEnd == nil, let link = dependencies.calendar.linkAtStart() else { return }
        live.calendarEnd = link.end
        let id = live.id
        write { store in
            try await store.linkMeetingCalendar(
                id: id, title: link.title, seriesKey: link.seriesKey, occurrenceDate: link.occurrenceDate)
        }
    }

    /// Not Now on the Meeting audio row: this meeting records the Me track only.
    func othersSkipped() {
        guard let live, !live.recorder.othersRecording else { return }
        let id = live.id
        write { store in try await store.setOthersCaptured(id: id, .no) }
        HaloLog.app.notice("meeting others=no")
    }

    func pause() async {
        guard let live, !live.paused else { return }
        live.recorder.pause()
        live.paused = true
        onCanMark?(false)
        dependencies.power.release()
        activity = .paused(live.id)
        dependencies.announcer.announce(.paused)
        HaloLog.app.notice("meeting state=paused")
        let id = live.id
        write { store in
            try await store.setMeetingState(id: id, .paused, endedAt: nil, durationMs: nil, autoStopReason: nil)
        }
    }

    /// Resumes the paused meeting (the bar, the status menu and the dial). A stopped meeting resumes only through its
    /// own stop's toast or its page (`resume(meetingID:)`).
    func resume() async {
        guard let live, live.paused else { return }
        willCapture?()
        do {
            try live.recorder.resume()
        } catch {
            HaloLog.app.notice("meeting resume failed reason=microphone")
            notify(.microphoneUnavailable)
            return
        }
        live.paused = false
        onCanMark?(true)
        live.lastSpeech = dependencies.now()
        dependencies.power.create()
        activity = .recording(live.id)
        dependencies.announcer.announce(.started)
        HaloLog.app.notice("meeting state=recording")
        let id = live.id
        let recordsCall = live.recordsCall
        write { store in
            try await store.setMeetingState(id: id, .recording, endedAt: nil, durationMs: nil, autoStopReason: nil)
            if recordsCall { try await store.setOthersCaptured(id: id, .yes) }
        }
    }

    /// Stops and saves the meeting, then queues its final pass. An automatic stop offers Resume for 2 minutes.
    func stop(reason: MeetingStopReason) async {
        await stop(reason: reason, sleep: nil)
    }

    private func stop(reason: MeetingStopReason, sleep: SleepStop?) async {
        guard let live else { return }
        self.live = nil
        onCanMark?(false)
        stopping = true
        defer { stopping = false }
        let id = live.id
        await live.recorder.stop()
        HaloLog.app.notice("meeting skew count=\(live.recorder.skewCount, privacy: .public)")
        // A hung speech service never holds the save: the last captions get the same bounded wait as the recorder's.
        let captions = live.captions
        let tails = await withDeadline(.seconds(5)) { await captions.finishAll() } ?? [:]
        for (track, segments) in tails { store(segments, of: track, in: live) }
        let end = live.milliseconds
        close(live, at: end)
        dependencies.power.release()
        elapsedMilliseconds = end
        if sleep == nil { activity = .processing(id) }
        await writes?.value
        if let sleep {
            // The wake path owns finalization only after it actually recovered this meeting.
            if let recovery = sleep.recovery, await recovery.value { return }
            sleep.finalizing = true
            activity = .processing(id)
        }
        // A sleep stop keeps the time of the sleep, however late the save finishes.
        let now = sleep?.stoppedAt ?? dependencies.now()
        do {
            try await dependencies.store.setMeetingState(
                id: id, .processing, endedAt: now, durationMs: end,
                autoStopReason: reason == .owner ? nil : reason.rawValue)
        } catch {
            if sleep != nil { return }  // Wake can still recover a row that did not finish saving.
        }
        HaloLog.app.notice("meeting state=processing")
        if reason != .owner {
            HaloLog.app.notice("meeting autostop reason=\(reason.rawValue, privacy: .public)")
            // Resume would hit the same full disk or failing journal.
            let next =
                reason == .diskFull || reason == .saveFailed
                ? nil
                : Resumable(id: id, stoppedAt: now, availableAt: now, durationMs: end, audioScope: live.audioScope)
            // The sleep notice waits for the wake.
            if reason != .sleep {
                publishStop(.stopped(reason, nobodySpoke: !live.anySpeech), meetingID: id, resumable: next)
            } else {
                resumable = next
            }
        }
        postPass.enqueue(id)
    }

    /// Reruns the final pass on the kept audio, in `language` when given (Retry, Redo Final Transcript, D11).
    func redoFinalTranscript(
        meetingID id: String, language: DictationLanguage? = nil, comparesVoices: Bool = false
    ) async {
        guard live?.id != id else { return }
        do {
            try await dependencies.store.prepareFinalTranscript(
                id: id, language: language?.rawValue, comparesVoices: comparesVoices)
        } catch {
            return
        }
        // Another meeting recording or paused keeps its activity, so the bar and the menu keep showing it.
        if live == nil { activity = .processing(id) }
        postPass.enqueue(id)
    }

    /// Queues the final pass of every meeting out of Trash that still waits for one (`processing` or `interrupted`).
    /// Moving a meeting to Trash cancels its pass, so Restore, or an Undo or Redo that brings it back, calls this.
    func queueWaitingPasses() async {
        let waiting = (try? await dependencies.store.meetingIDs(in: [.processing, .interrupted])) ?? []
        for id in waiting where id != live?.id { postPass.enqueue(id) }
    }

    /// The meeting header's language menu (D9): a recording meeting reopens both live sessions at the next second.
    func setLanguage(_ language: DictationLanguage, meetingID id: String) async {
        try? await dependencies.store.setMeetingLanguage(id: id, language: language.rawValue)
        guard let live, live.id == id else { return }
        await live.captions.reopen(in: language)
        restartCaptions(live)
    }

    /// The captions card forgets its words, and those said until now that are still being transcribed never reach it.
    private func restartCaptions(_ live: Live) {
        live.captionsFrom = live.offsetMs + live.recorder.timelineMilliseconds
        live.echo.clear()
        onCaptionsRestarted?()
    }

    /// The meeting header's In person switch (D1): journaled; while recording, on stops the tap and off starts it.
    /// Returns the journal's change set id, or nil when nothing changed.
    @discardableResult
    func setInPerson(_ inPerson: Bool, meetingID id: String) async -> String? {
        let change = try? await dependencies.store.setInPerson(id: id, inPerson, at: dependencies.now())
        guard let live, live.id == id, live.inPerson != inPerson else { return change }
        live.inPerson = inPerson
        if inPerson {
            live.recorder.stopOthers()
        } else {
            if live.audioScope == nil, let candidate = identifiedCallCandidate, let bundleID = candidate.appID {
                live.audioScope = .callApp(bundleID: bundleID)
            }
            if dependencies.settings.lastProbe == .granted, let scope = live.audioScope {
                live.recorder.startOthers(dependencies.makeSystemAudio(scope))
                if live.recorder.othersRecording {
                    write { store in try await store.setOthersCaptured(id: id, .yes) }
                }
            }
        }
        restartCaptions(live)
        return change
    }

    /// Until when Resume can continue meeting `id` after an automatic stop (D12), or nil when it cannot.
    func resumeDeadline(for id: String) -> Date? {
        guard live == nil, let resumable, resumable.id == id else { return nil }
        return resumable.deadline
    }

    /// The meeting page's Resume: its own paused meeting, or its own automatic stop within 2 minutes, never another
    /// meeting's.
    func resume(meetingID id: String) async {
        if let live {
            guard live.id == id else { return }
            return await resume()
        }
        guard let stopped = resumable, stopped.id == id, claimResume(stopped) else { return }
        await resumeStopped(stopped)
    }

    /// An answer to the call that is offered now. Every other notice's buttons carry their own meeting or stop.
    func perform(_ action: MeetingNoticeAction) async {
        switch action {
        case .record:
            guard let offer, !offer.byCalendar || dependencies.settings.calendarCallDetectionEnabled else { return }
            await start(source: .offer(offer))
        case .notNow:
            declineOffer()
        case .resume, .delete, .open, .openSettings, .copyMessage:
            break  // Toast actions (#116).
        }
    }

    /// "Record Zoom call" on the dial, in the status menu or on the offer's toast (add-notch-meetings D9, D10):
    /// records only while that app, and that process when one is named, is still the call offered, so a click for Zoom
    /// never records the Teams call that replaced it. The check and `perform(.record)`'s read of `offer` run with no
    /// suspension between them.
    func recordOffer(pid: pid_t?, appName: String) async {
        guard let offer, offer.name == appName, pid.map({ $0 == offer.pid }) ?? true else { return }
        await perform(.record)
    }

    /// Launch recovery's toast (D6): "Recovered 1 meeting." with Open, which opens `newestID`.
    func showRecovered(count: Int, newestID: String) {
        recoveredMeetingID = newestID
        notify(.recovered(count: count)) { [weak self] action in
            guard action == .open, let self else { return false }
            return self.open(newestID)
        }
    }

    // MARK: Inputs

    /// The call detector's latest activity (D12): offers, in-person starts and the call-ended stop read it.
    func callActivityChanged(_ activity: CallActivity) {
        latestActivity = activity
        let running = Set(activity.input.map(\.pid))
        suppressed.formIntersection(running)
        offered.formIntersection(running)
        let candidates = activity.candidates.filter {
            !$0.byCalendar || dependencies.settings.calendarCallDetectionEnabled
        }
        if let offer, !candidates.contains(where: { $0.pid == offer.pid }) { clearOffer() }
        guard live == nil, !starting, dependencies.settings.askWhenCallStarts else {
            clearOffer()
            return
        }
        guard offer == nil,
            let candidate = candidates.first(where: {
                !suppressed.contains($0.pid) && !offered.contains($0.pid)
            })
        else { return }
        offered.insert(candidate.pid)
        offer = candidate
        presentOffer(candidate)
    }

    /// The dictation controller's signals: a dictation mutes the Me track (D2), and an offer waits for it (D12).
    func dictationSignal(_ signal: DictationSignal) {
        live?.recorder.dictation(signal)
        switch signal {
        case .keyDown(let id, _):
            activeDictations.insert(id)
        case .settled(let id, _, _, _, _):
            guard activeDictations.remove(id) != nil, activeDictations.isEmpty else { return }
            guard let waiting = pendingOffer else { return }
            pendingOffer = nil
            if offer?.pid == waiting.pid, live == nil { presentOffer(waiting) }
        }
    }

    /// The default output changed (D10): speaker spans, taint and the bleed gate follow the route.
    func routeChanged(_ route: OutputRoute) {
        guard let live, route != live.route else { return }
        let now = live.offsetMs + live.recorder.timelineMilliseconds
        close(live, at: now)
        if live.bleed.routeChanged(to: route) {
            let captions = live.captions
            Task { await captions.setGate(false) }
        }
        live.route = route
        live.speakersSince = route == .speakers ? now : nil
        HaloLog.app.notice("meeting route=\(route.rawValue, privacy: .public)")
    }

    // MARK: Starting

    private var identifiedCallCandidate: CallCandidate? {
        let candidates = latestActivity.candidates.filter {
            !$0.byCalendar || dependencies.settings.calendarCallDetectionEnabled
        }
        guard let candidate = candidates.first, let bundleID = candidate.appID,
            candidates.allSatisfy({ $0.appID == bundleID })
        else { return nil }
        return candidate
    }

    private func begin(_ source: MeetingStartSource, firstUse: Bool) async {
        guard live == nil, !starting, !stopping else { return }
        starting = true
        defer { starting = false }
        let free = dependencies.freeBytes()
        if let free, free < Self.refuseBelowBytes {
            notify(.diskTooLow)
            return
        }
        let inPerson = source == .manual && latestActivity.input.isEmpty
        let candidate: CallCandidate? =
            switch source {
            case .offer(let offered): offered
            case .manual: inPerson ? nil : identifiedCallCandidate
            }
        let audioScope: SystemAudioTap.Scope? =
            dependencies.settings.captureAllAppAudio ? .allApps : candidate?.appID.map { .callApp(bundleID: $0) }
        let permit = dependencies.calendar.hasAccess ? (try? await dependencies.store.meetingCalendarPermit()) : nil
        let link = dependencies.calendar.linkAtStart(permit: permit)
        let language = dependencies.language()
        let now = dependencies.now()
        // Fixed at the start, so the consent notice and the pass agree (D11).
        let comparesVoices = dependencies.settings.separateSpeakers && dependencies.speakerModelReady()
        let id: String
        do {
            id = try await dependencies.store.createMeeting(
                createdAt: now, title: link?.title, sourceApp: candidate?.name, inPerson: inPerson,
                language: language.rawValue, calendarSeriesKey: link?.seriesKey, occurrenceDate: link?.occurrenceDate,
                calendarProof: link?.proof, comparesVoices: comparesVoices)
        } catch {
            HaloLog.app.notice("meeting state=notStarted")
            return
        }
        clearOffer()
        pendingOffer = nil
        guard
            let live = launch(
                id: id, offsetMs: 0, inPerson: inPerson, language: language, startedAt: now,
                audioScope: audioScope, redactionGeneration: 0)
        else {
            // Nothing was recorded: the new row goes at once, so no empty meeting is left in the library.
            try? await dependencies.store.setMeetingState(
                id: id, .processing, endedAt: now, durationMs: 0, autoStopReason: nil)
            try? await dependencies.store.deleteMeetingNow(id: id)
            return
        }
        live.candidate = candidate
        live.calendarEnd = link?.end
        let waitsForPermission = firstUse && !inPerson && audioScope != nil && dependencies.settings.lastProbe == nil
        let captured: OthersCaptured = live.recordsCall ? .yes : (waitsForPermission ? .unknown : .no)
        write { store in try await store.setOthersCaptured(id: id, captured) }
        await writes?.value
        guard self.live === live else { return }
        HaloLog.app.notice("meeting others=\(captured.rawValue, privacy: .public)")
        if let free, free < Self.warnBelowBytes { notify(.diskLow(freeBytes: free)) }
        if !firstUse, dependencies.settings.consentReminder {
            notify(.consentReminder(tellsSpeakersApart: comparesVoices))
        }
        if !inPerson, !dependencies.settings.presentingHintShown {
            dependencies.settings.presentingHintShown = true
            notify(.presentingHint(chord: dependencies.presentingChord()))
        }
    }

    /// Continues a meeting stopped automatically in the last 2 minutes: new recordings after the stopped time,
    /// which is stored as a `paused` span (D12).
    /// `claimResume(stopped)` must have succeeded.
    private func resumeStopped(_ stopped: Resumable) async {
        defer { starting = false }
        let now = dependencies.now()
        let store = dependencies.store
        guard let record = try? await store.meeting(id: stopped.id), record.trashedAt == nil else { return }
        let gap = max(0, Int((now.timeIntervalSince(stopped.stoppedAt) * 1_000).rounded()))
        let offset = stopped.durationMs + gap
        let generation: Int
        do {
            // The state and the gap commit together, so a failure leaves the meeting stopped with its final pass.
            generation = try await store.resumeMeeting(id: stopped.id, gapStartMs: stopped.durationMs, gapEndMs: offset)
        } catch {
            return
        }
        postPass.cancel(stopped.id)
        let language = record.language.flatMap(DictationLanguage.init(rawValue:)) ?? dependencies.language()
        // Changing the preference can restrict an existing recording but cannot broaden it on Resume.
        let audioScope =
            stopped.audioScope == .allApps && !dependencies.settings.captureAllAppAudio
            ? nil : stopped.audioScope
        if let live = launch(
            id: stopped.id, offsetMs: offset, inPerson: record.inPerson, language: language, startedAt: now,
            audioScope: audioScope, redactionGeneration: generation)
        {
            let id = live.id
            if live.recordsCall { write { try await $0.setOthersCaptured(id: id, .yes) } }
            return
        }
        // The microphone could not start: the meeting keeps what it had and gets its final pass.
        try? await store.setMeetingState(
            id: stopped.id, .processing, endedAt: now, durationMs: stopped.durationMs, autoStopReason: nil)
        postPass.enqueue(stopped.id)
    }

    /// Starts the recorder and its live captions for a meeting row already `recording`.
    private func launch(
        id: String, offsetMs: Int, inPerson: Bool, language: DictationLanguage, startedAt: Date,
        audioScope: SystemAudioTap.Scope?, redactionGeneration: Int
    ) -> Live? {
        let tapAllowed = !inPerson && dependencies.settings.lastProbe == .granted
        let store = dependencies.store
        let captions = LiveCaptions(speech: dependencies.speech, language: language)
        let settings = dependencies.settings
        let sink = MeetingJournalSink(
            store: store, meetingID: id, offsetMs: offsetMs, createdAt: startedAt,
            audioExpiresAt: MeetingTrack.allCases.reduce(into: [:]) { windows, track in
                windows[track] = settings.audioRetention(for: track).seconds.map { startedAt.addingTimeInterval($0) }
            })
        let recorder = MeetingRecorder(
            MeetingRecorder.Dependencies(
                mic: dependencies.makeMic(), sink: sink, captioner: captions, probe: dependencies.probe,
                timebase: dependencies.timebase, now: dependencies.hostNow,
                candidateRunsOutput: { [weak self] in self?.candidateRunsOutput ?? false }),
            system: tapAllowed ? audioScope.map(dependencies.makeSystemAudio) : nil)
        // Never two recordings at once; the start and resume guards keep this from happening.
        if live == nil { willCapture?() }
        if live != nil || (try? recorder.start(mutingDictations: activeDictations)) == nil {
            HaloLog.app.notice("meeting state=notStarted")
            notify(.microphoneUnavailable)
            return nil
        }
        let route = dependencies.route()
        let live = Live(
            id: id, recorder: recorder, captions: captions, offsetMs: offsetMs, inPerson: inPerson, route: route,
            now: startedAt, redactionGeneration: redactionGeneration, audioScope: audioScope)
        live.speakersSince = route == .speakers ? offsetMs : nil
        recorder.onEvent = { [weak self, weak live] event in
            guard let self, let live else { return }
            self.handle(event, of: live)
        }
        self.live = live
        // A recording runs again: the last stop's toast and Resume go, as the bar's stop notice did.
        resumable = nil
        retireStop()
        dependencies.power.create()
        elapsedMilliseconds = offsetMs
        activity = .recording(id)
        onCanMark?(true)
        dependencies.announcer.announce(.started)
        HaloLog.app.notice("meeting state=recording")
        HaloLog.app.notice("meeting route=\(route.rawValue, privacy: .public)")
        startTicking(live)
        return live
    }

    // MARK: Time

    /// One loop per recording: a resumed meeting has a new `Live`, so the stopped recording's loop ends.
    private func startTicking(_ recording: Live) {
        let clock = dependencies.clock
        Task { [weak self, weak recording] in
            while true {
                do {
                    try await clock.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self, let recording, self.live === recording else { return }
                await self.tick()
            }
        }
    }

    private func tick() async {
        defer { ticks += 1 }
        guard let live, !live.paused else { return }
        let lag = UInt64(
            5e8 * Double(max(dependencies.timebase.denom, 1)) / Double(max(dependencies.timebase.numer, 1)))
        live.recorder.process(through: dependencies.hostNow() &- lag)
        elapsedMilliseconds = live.milliseconds
        if let reason = autoStopReason(live, at: dependencies.now()) { await stop(reason: reason) }
    }

    /// The first auto-stop rule that holds (D12), or nil.
    private func autoStopReason(_ live: Live, at now: Date) -> MeetingStopReason? {
        if let candidate = live.candidate {
            if latestActivity.input.contains(where: { $0.pid == candidate.pid }) {
                live.candidateGoneSince = nil
            } else {
                let gone = live.candidateGoneSince ?? now
                live.candidateGoneSince = gone
                if now.timeIntervalSince(gone) >= Self.callEndedSeconds { return .callEnded }
            }
        }
        let quiet = now.timeIntervalSince(live.lastSpeech)
        if let end = live.calendarEnd, now.timeIntervalSince(end) >= Self.calendarGraceSeconds,
            quiet >= Self.quietBeforeCalendarStopSeconds
        {
            return .calendarEnded
        }
        if dependencies.settings.autoStopSilence, live.vadRuns, quiet >= Self.silenceSeconds { return .silence }
        if now.timeIntervalSince(live.lastDiskCheck) >= Self.diskCheckSeconds {
            live.lastDiskCheck = now
            if let free = dependencies.freeBytes(), free < Self.refuseBelowBytes { return .diskFull }
        }
        return nil
    }

    private var candidateRunsOutput: Bool {
        let candidates = Set(latestActivity.candidates.map(\.pid))
        return latestActivity.inputAndOutput.contains { candidates.contains($0.pid) }
    }

    // MARK: Recorder events

    private func handle(_ event: MeetingRecorderEvent, of live: Live) {
        switch event {
        case .captions(let track, let update):
            if !update.speech.isEmpty { live.vadRuns = true }
            if update.speech.contains(true) {
                live.lastSpeech = dependencies.now()
                live.anySpeech = true
            }
            live.updatesWithoutCall = track == .others ? 0 : live.updatesWithoutCall + 1
            showCaptions(store(update.confirmed, of: track, in: live), update, of: track, in: live)
        case .gap(let gap):
            guard let reason = MeetingSpanReason(rawValue: gap.reason.rawValue) else { return }
            let span = MeetingSpan(
                track: gap.track, startMs: live.offsetMs + gap.startMs, endMs: live.offsetMs + gap.endMs,
                reason: reason)
            let id = live.id
            write { store in try await store.addSpan(meetingID: id, span) }
        case .othersMissing(let samples):
            live.echo.callMissing(
                live.offsetMs + samples.lowerBound / 16..<live.offsetMs + (samples.upperBound + 15) / 16)
        case .othersUnavailable:
            guard !live.othersLostShown else { return }
            live.othersLostShown = true
            notify(.othersUnavailable)
        case .othersSilent:
            live.othersSilent = true
            dependencies.settings.lastProbe = .notGranted
            HaloLog.app.notice("meeting probe=notGranted")
            HaloLog.app.notice("meeting others=no")
            let id = live.id
            write { store in try await store.setOthersCaptured(id: id, .no) }
            notify(.othersSilent)
        case .journalFailed:
            // Audio is no longer saved: stop and keep what was written, with the reason on the bar.
            HaloLog.app.notice("meeting journal failed reason=audio")
            Task { [weak self, weak live] in
                guard let self, let live, self.live === live else { return }
                await self.stop(reason: .saveFailed)
            }
        }
    }

    /// Stores confirmed live captions (recorder timeline) on the meeting timeline and runs bleed detection (D10).
    /// Returns the ones the captions card may show, and whether each may hold the call that the microphone heard: all
    /// but Me's that are known to repeat it (add-notch-meetings D13).
    @discardableResult
    private func store(
        _ segments: [LiveTranscriptSegment], of track: MeetingTrack, in live: Live
    ) -> [(segment: LiveTranscriptSegment, onSpeakers: Bool)] {
        guard !segments.isEmpty else { return [] }
        let placed = segments.map { segment in
            LiveTranscriptSegment(
                startMilliseconds: live.offsetMs + segment.startMilliseconds,
                endMilliseconds: live.offsetMs + segment.endMilliseconds, text: segment.text, gated: segment.gated)
        }
        let id = live.id
        // Captions can confirm after the route changes. Use the audio interval, not the current route.
        let generation = live.redactionGeneration
        let drafts = placed.map { segment in
            MeetingSegmentDraft(
                startMs: segment.startMilliseconds, endMs: segment.endMilliseconds, text: segment.text,
                gated: segment.gated,
                capturedOnSpeakers: live.onSpeakers(from: segment.startMilliseconds, to: segment.endMilliseconds))
        }
        write { store in
            try await store.insertLiveSegments(
                meetingID: id, track: track, segments: drafts, onSpeakers: false, redactionGeneration: generation)
        }
        guard !live.inPerson else { return placed.map { ($0, false) } }
        var shown: [(segment: LiveTranscriptSegment, onSpeakers: Bool)] = []
        for segment in placed {
            let onSpeakers = live.onSpeakers(from: segment.startMilliseconds, to: segment.endMilliseconds)
            switch track {
            case .others:
                live.othersSilent = false
                live.bleed.addOthers(segment)
                shown.append((segment, onSpeakers))
            case .me:
                let verdict = live.bleed.addMe(segment)
                if !verdict.bleed { shown.append((segment, onSpeakers)) }
                guard verdict.turnGateOn else { continue }
                live.gateSince = segment.startMilliseconds
                let captions = live.captions
                Task { await captions.setGate(true) }
                HaloLog.app.notice("meeting bleed gate=on")
            }
        }
        return shown
    }

    /// Hands one update to the captions card, with times on the meeting's timeline (add-notch-meetings D13). Me's
    /// confirmed words come out of `CaptionEchoFilter`, which waits for the call's own words to compare them with.
    private func showCaptions(
        _ confirmed: [(segment: LiveTranscriptSegment, onSpeakers: Bool)], _ update: LiveTranscriptUpdate,
        of track: MeetingTrack, in live: Live
    ) {
        // The recorder's last updates come while Stop saves: they are stored, but the card is on its way out.
        guard let onCaption, self.live === live else { return }
        let confirmed = confirmed.filter { $0.segment.startMilliseconds >= live.captionsFrom }
        var update = update
        update.transcribed =
            live.offsetMs + update.transcribed.lowerBound..<live.offsetMs + update.transcribed.upperBound
        update.volatileStartMilliseconds = update.volatileStartMilliseconds.map { live.offsetMs + $0 }
        // The tentative words were said after this.
        let tentativeFrom = update.transcribed.upperBound
        var hidesTentative = tentativeFrom < live.captionsFrom
        switch track {
        case .others:
            live.echo.callTranscribed(update.transcribed)
            update.confirmed = confirmed.map(\.segment)
        case .me:
            for line in confirmed { live.echo.add(line.segment, onSpeakers: line.onSpeakers) }
            update.confirmed = live.echo.take(checkedBy: live.bleed, callRecording: live.recordsCall)
            // Nothing checks Me's tentative words, so none show that the call may have spoken.
            if !live.inPerson, live.onSpeakers(from: tentativeFrom, to: .max) { hidesTentative = true }
        }
        if hidesTentative { update.volatile = "" }
        onCaption(track, update)
    }

    /// Ends the open speakers and bleed-gate spans at `end`.
    private func close(_ live: Live, at end: Int) {
        let id = live.id
        if let since = live.speakersSince, end > since {
            live.speakerRanges.append(since..<end)
            let span = MeetingSpan(track: nil, startMs: since, endMs: end, reason: .speakers)
            write { store in try await store.addSpan(meetingID: id, span) }
        }
        live.speakersSince = nil
        if let since = live.gateSince, end > since {
            let span = MeetingSpan(track: .me, startMs: since, endMs: end, reason: .bleedGate)
            write { store in try await store.addSpan(meetingID: id, span) }
        }
        live.gateSince = nil
    }

    /// Store writes in order, so the stop's state and the final pass never pass a caption or span still queued.
    private func write(_ operation: @escaping @Sendable (any MeetingStore) async throws -> Void) {
        let store = dependencies.store
        let previous = writes
        writes = Task {
            await previous?.value
            do {
                try await operation(store)
            } catch {
                HaloLog.app.notice("meeting journal failed reason=write")
            }
        }
    }

    // MARK: Offers and notices

    private func presentOffer(_ candidate: CallCandidate) {
        if !activeDictations.isEmpty {
            pendingOffer = candidate
            return
        }
        // While presenting, only the status menu offers it (D12).
        guard dependencies.hideState() != .hiddenWhilePresenting else { return }
        // The buttons refuse unless this call is still the one offered, so a click for Zoom never records or silences
        // the Teams call that replaced it. Record starts in a task, as the stop toast's Resume does, and checks the
        // call again there (add-notch-meetings D10).
        notify(.offer(appName: candidate.name)) { [weak self] action in
            guard let self, let offer, offer.pid == candidate.pid, offer.name == candidate.name else { return false }
            switch action {
            case .record:
                toastWork = Task { await self.recordOffer(pid: candidate.pid, appName: candidate.name) }
            case .notNow:
                declineOffer()
            default:
                return false
            }
            return true
        }
    }

    /// Not now: this process is not offered again until it stops using the microphone.
    private func declineOffer() {
        if let offer { suppressed.insert(offer.pid) }
        clearOffer()
    }

    /// The offer goes, and its toast with it: the call ended, a meeting started, or Not now was chosen (D10).
    /// `retireToast` is a no-op when the toast already closed or was never posted.
    private func clearOffer() {
        guard offer != nil else { return }
        offer = nil
        onRetireToast?(MeetingToasts.offerKey)
    }

    /// Shows `notice` on exactly one surface (#116, add-notch-meetings D10): a toast, which the notice center
    /// announces once. `perform` runs the toast's buttons; by default the ones that need no meeting (Open Settings,
    /// Copy Message). Internal so tests can route every notice.
    func notify(_ notice: MeetingNotice, perform: (@MainActor (MeetingNoticeAction) -> Bool)? = nil) {
        let perform = perform ?? { [weak self] action in self?.standardAction(action, for: notice) ?? false }
        _ = onToast?(notice, MeetingToasts.toast(for: notice, perform: perform))
    }

    private func standardAction(_ action: MeetingNoticeAction, for notice: MeetingNotice) -> Bool {
        switch action {
        case .openSettings:
            onOpenSettings?()
            return true
        case .copyMessage:
            let speakers = if case .consentReminder(true) = notice { true } else { false }
            let message = MeetingNotice.consentMessage(tellsSpeakersApart: speakers)
            guard dependencies.pasteboard.copyPlain(message) else { return false }
            dependencies.announcer.announceCopied()
            return true
        case .record, .notNow, .resume, .delete, .open:
            return false
        }
    }

    // MARK: Stop toasts (#116)

    /// Posts an automatic stop's toast. Its Resume and Delete belong to `next` (nil for a stop without Resume), and
    /// its Open to `meetingID`; a newer stop replaces it. The toast shows for `MeetingToasts.stopLife` like any other
    /// notice, so it never holds a later toast back; if it is still up or queued at the Resume deadline, it goes then.
    private func publishStop(_ notice: MeetingNotice, meetingID: String, resumable next: Resumable?) {
        retireStop()
        resumable = next
        let stopID = next?.stopID ?? UUID()
        postedStop = stopID
        postedStopMeetingID = meetingID
        notify(notice) { [weak self] action in
            guard let self else { return false }
            switch action {
            case .resume: return next.map(self.resumeFromToast) ?? false
            case .delete: return next.map(self.deleteFromToast) ?? false
            case .open: return self.open(meetingID)
            default: return false
            }
        }
        guard let next else { return }
        let clock = dependencies.clock
        let remaining = next.deadline.timeIntervalSince(dependencies.now())
        stopExpiry = Task { [weak self] in
            do {
                try await clock.sleep(for: .milliseconds(Int(max(0, remaining) * 1_000)))
            } catch {
                return
            }
            self?.expire(next)
        }
    }

    /// Retires the posted stop toast, if it is still `stopID`'s (any stop's when nil), and its expiry.
    private func retireStop(_ stopID: UUID? = nil) {
        guard let posted = postedStop, stopID == nil || posted == stopID else { return }
        postedStop = nil
        postedStopMeetingID = nil
        stopExpiry?.cancel()
        stopExpiry = nil
        onRetireToast?(MeetingToasts.stopKey)
    }

    /// The Resume offer passed its deadline: Resume and Delete go with the toast.
    private func expire(_ stopped: Resumable) {
        guard resumable?.stopID == stopped.stopID else { return }
        resumable = nil
        retireStop(stopped.stopID)
    }

    /// Whether `stopped` can still act: it is the current stop, before its deadline, with no recording running,
    /// starting or saving. A stop past its deadline is withdrawn after the refusal returns, so the center still holds
    /// the toast it retires.
    private func isCurrent(_ stopped: Resumable) -> Bool {
        guard live == nil, !starting, !stopping, resumable?.stopID == stopped.stopID else { return false }
        guard dependencies.now() <= stopped.deadline else {
            Task { [weak self] in self?.expire(stopped) }
            return false
        }
        return true
    }

    /// Claims Resume before any await, so a second click or a start cannot race it.
    private func claimResume(_ stopped: Resumable) -> Bool {
        guard isCurrent(stopped) else { return false }
        starting = true
        resumable = nil
        retireStop(stopped.stopID)
        return true
    }

    private func resumeFromToast(_ stopped: Resumable) -> Bool {
        guard claimResume(stopped) else { return false }
        toastWork = Task { await resumeStopped(stopped) }
        return true
    }

    /// Delete on a stop's toast: that meeting goes to Trash through the journal, and the library offers Undo.
    private func deleteFromToast(_ stopped: Resumable) -> Bool {
        guard isCurrent(stopped) else { return false }
        resumable = nil
        retireStop(stopped.stopID)
        let id = stopped.id
        let store = dependencies.store
        let now = dependencies.now()
        toastWork = Task {
            let changeSet: String
            do {
                changeSet = try await store.trashMeeting(id: id, at: now)
            } catch {
                // A refused trash keeps the meeting and its final pass.
                HaloLog.app.notice("meeting journal failed reason=trash")
                return
            }
            postPass.cancel(id)
            meetingTrashed(id)
            onTrashedMeeting?(id, changeSet)
        }
        return true
    }

    /// Meeting `id` went to Trash (Delete Meeting… on its page, or a toast's Delete). Its stop, recovery and summary
    /// toasts go, with the stop's Resume, so no button acts on a meeting in Trash. Delete Now, Empty Trash and the
    /// purge erase only meetings already in Trash, so this covers every way a meeting leaves the library.
    func meetingTrashed(_ id: String) {
        if resumable?.id == id { resumable = nil }
        if postedStopMeetingID == id { retireStop() }
        if recoveredMeetingID == id {
            recoveredMeetingID = nil
            onRetireToast?(MeetingToasts.recoveredKey)
        }
        meetingSeen(id)
    }

    // MARK: Mark Moment (add-notch-meetings D14)

    /// Stores the time of the press on the meeting's timeline and confirms it with a toast that offers Undo. Nothing
    /// happens while no meeting records, while it is paused, or within 2 s of another mark (a double press).
    func markMoment() {
        guard let live, !live.paused else { return }
        let id = live.id
        // The press itself, not the last second already saved.
        let at = live.offsetMs + live.recorder.timelineMilliseconds
        let store = dependencies.store
        let now = dependencies.now()
        // In line with the other writes: after the state a Start or Resume just wrote, because the store marks only a
        // recording meeting, and before a Stop that follows at once.
        let previous = writes
        let work = Task { [weak self] in
            await previous?.value
            do {
                guard let mark = try await store.addMeetingMark(meetingID: id, atMs: at, at: now) else { return }
                HaloLog.app.notice("meeting mark ok=1")
                _ = self?.onToast?(nil, MeetingToasts.momentMarked { [weak self] in self?.unmark(mark) ?? false })
            } catch {
                HaloLog.app.notice("meeting journal failed reason=mark")
            }
        }
        writes = work
        toastWork = work
    }

    private func unmark(_ mark: MeetingMark) -> Bool {
        let store = dependencies.store
        toastWork = Task { try? await store.removeMeetingMark(id: mark.id) }
        return true
    }

    // MARK: Summary ready (add-notch-meetings D11)

    /// A summary Halo started by itself is stored: one toast with Open, unless the person is looking at that meeting.
    /// A newer one replaces it.
    func summaryWritten(_ id: String) {
        guard !pages.values.contains(where: { $0.meetingID == id && $0.isKey() }) else { return }
        summaryMeetingID = id
        _ = onToast?(nil, MeetingToasts.summaryReady { [weak self] in self?.open(id) ?? false })
    }

    /// Meeting `id` was opened, is on screen in the key window, or went to Trash: its summary toast goes.
    func meetingSeen(_ id: String) {
        guard summaryMeetingID == id else { return }
        summaryMeetingID = nil
        onRetireToast?(MeetingToasts.summaryKey)
    }

    /// A page of meeting `id` is on screen until `pageHidden(owner:)`; `isKey` says whether its window is key now.
    func pageShown(_ id: String, owner: UUID, isKey: @escaping @MainActor () -> Bool) {
        pages[owner] = (id, isKey)
        pageMayBeKey(owner: owner)
    }

    /// Some window became key; it may be this page's.
    func pageMayBeKey(owner: UUID) {
        guard let page = pages[owner], page.isKey() else { return }
        meetingSeen(page.meetingID)
    }

    func pageHidden(owner: UUID) { pages[owner] = nil }

    /// Open on a stop, recovery or summary toast: meeting `id`, unless it is gone or in Trash. A library that cannot be read
    /// still opens the page, which shows its own state.
    private func open(_ id: String) -> Bool {
        let store = dependencies.store
        toastWork = Task {
            do {
                guard let record = try await store.meeting(id: id), record.trashedAt == nil else { return }
            } catch {}
            onOpenMeeting?(id)
        }
        return true
    }

    // MARK: Sleep

    private func systemWillSleep(_ acknowledge: @escaping @Sendable () -> Void) {
        guard let live else { return acknowledge() }
        let sleep = SleepStop(recording: live, stoppedAt: dependencies.now())
        slept = sleep
        // The system waits up to 30 s for the acknowledgement: it goes after the save, or at the deadline.
        let once = AcknowledgeOnce(acknowledge)
        let clock = dependencies.clock
        let deadline = Task {
            try? await clock.sleep(for: Self.sleepAcknowledgeDeadline)
            once.fire()
        }
        sleep.stopTask = Task {
            if self.live === live { await self.stop(reason: .sleep, sleep: sleep) }
            once.fire()
            deadline.cancel()
        }
    }

    private func systemDidWake() async {
        // A Resume offer that ran out while the Mac slept goes now, whatever the clock's timer does.
        if let resumable, dependencies.now() > resumable.deadline { expire(resumable) }
        guard let slept else { return }
        self.slept = nil
        let id = slept.recording.id
        let store = dependencies.store
        let now = dependencies.now()
        let initial = try? await store.meeting(id: id)
        var recovered = false
        // The save was cut off by the sleep: recover the journals as a crash would, unless the stop is finishing.
        if !slept.finalizing, let initial, initial.trashedAt == nil,
            initial.state == .recording || initial.state == .paused
        {
            let recovery = Task { (try? await store.recoverMeeting(id: id)) == true }
            slept.recovery = recovery
            recovered = await recovery.value
        }
        if !recovered {
            await slept.stopTask?.value
            // The stop finished but its state write failed: the row is still journaling, so recover it now.
            if slept.finalizing, let remaining = try? await store.meeting(id: id), remaining.trashedAt == nil,
                remaining.state == .recording || remaining.state == .paused
            {
                recovered = (try? await store.recoverMeeting(id: id)) == true
            }
        }
        if recovered {
            if live == nil, !starting { activity = .processing(id) }
            postPass.enqueue(id)
        }
        guard let record = try? await store.meeting(id: id), live == nil, !starting, record.trashedAt == nil,
            record.state != .recording, record.state != .paused,
            recovered || record.autoStopReason == MeetingStopReason.sleep.rawValue
        else { return }
        publishStop(
            .stopped(.sleep, nobodySpoke: false), meetingID: id,
            resumable: Resumable(
                id: id, stoppedAt: min(slept.stoppedAt, now), availableAt: now,
                durationMs: record.durationMs ?? 0, audioScope: slept.recording.audioScope))
    }
}

/// Calls a sleep acknowledgement once, whichever of the save and the deadline comes first.
private final class AcknowledgeOnce: Sendable {
    private let done = Mutex(false)
    private let acknowledge: @Sendable () -> Void

    init(_ acknowledge: @escaping @Sendable () -> Void) {
        self.acknowledge = acknowledge
    }

    func fire() {
        guard
            !done.withLock({ done in
                defer { done = true }
                return done
            })
        else { return }
        acknowledge()
    }
}
