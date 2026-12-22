import AppKit
import HaloCore
import HaloPlatform
import Observation
import Synchronization

/// Where a person turned Always-on on, off, paused or resumed it (add-always-on D5). There is no case for Ask, the
/// agent, Command Mode, App Intents or a launch argument, because none of them may.
enum AlwaysOnStart: String, Sendable, CaseIterable {
    case menu, bar, shortcut, settings, notch

    fileprivate var logSource: AlwaysOnLogLine.Source {
        switch self {
        case .menu: .menu
        case .bar: .bar
        case .shortcut: .shortcut
        case .settings: .settings
        case .notch: .notch
        }
    }
}

/// What plays sound of Halo's own that the microphone would pick up (D6.8). `calibration` is the person's own take
/// for Teach Halo Your Words, which is no conversation either.
enum AlwaysOnOwnSound: Sendable, CaseIterable {
    case dictationPlayer, meetingPlayer, readAloud, calibration
}

/// The recorder as the controller uses it: `AlwaysOnRecorder` in the app, a fake in tests.
nonisolated protocol AlwaysOnRecording: Sendable {
    var events: AsyncStream<AlwaysOnRecorderEvent> { get }
    func start() async throws
    func stop(at hostTime: UInt64, signalsDelivered: Bool) async
    func dictation(_ signal: DictationSignal, at hostTime: UInt64) async
    func ownSound(playing: Bool, at hostTime: UInt64) async
}

extension AlwaysOnRecorder: AlwaysOnRecording {}

/// Always-on's Recording, Paused and Off, and its demand on the microphone (add-always-on D4 to D6, tasks 5.1 and
/// 5.12).
///
/// Only `turnOn(from:)` starts it, after the owner agreed to the current consent text (D5). `restore()` and the end
/// of an automatic reason can only return to a state the owner already chose.
///
/// Leaving Recording drops the demand on the main actor before anything else, so Off and Pause stop the input
/// within one audio cycle, and a wake into the lock screen finds no demand to restart (N7). Then one serial path
/// carries every start, stop, dictation signal and own-sound signal in the order the controller saw them, each with
/// its instant: one recorder runs at a time, none gets a signal before its `start()` returned, and a stop can state
/// that every earlier signal arrived (D6.6). Signals that find no running recorder go to `AlwaysOnRewrites`, which
/// zeroes what an earlier one wrote (D6.8).
@MainActor @Observable final class AlwaysOnController {
    struct Dependencies {
        var settings: AlwaysOnSettings
        var environment: AlwaysOnEnvironment
        /// The open library, nil while it is closed.
        var library: @MainActor () -> (any AlwaysOnLibrary)?
        /// The current Terms are accepted. Nothing records before that, as with dictation and meetings.
        var termsAccepted: @MainActor () -> Bool
        var askForTerms: @MainActor () -> Void
        /// Whether an engine serves the language Always-on would record in (D7).
        var speechReady: @MainActor () -> Bool
        /// Makes a recorder over the `.standing` client, the voice detector and `rewrites`.
        var makeRecorder: @MainActor (any AlwaysOnLibrary) -> any AlwaysOnRecording
        /// Removes the `.standing` client's demand. The recorder removes it again when it stops.
        var dropDemand: @MainActor () -> Void
        /// The late zeroing every recorder shares (D6.8).
        var rewrites: AlwaysOnRewrites
        /// Opens the consent sheet. Only its Turn On button calls the closure.
        var showConsent: @MainActor (@escaping @MainActor () -> Void) -> Void
        /// Posts a toast; false when nothing will show it.
        var toast: @MainActor (NoticeCenter.FeatureToast) -> Bool
        var retireToast: @MainActor (String) -> Void
        /// Says a change of state that has no toast to VoiceOver (D10).
        var announce: @MainActor (String) -> Void
        var now: @MainActor () -> Date = { Date() }
        var hostNow: @MainActor () -> UInt64 = { mach_absolute_time() }
        var log: @MainActor (String) -> Void = { HaloLog.app.notice("\($0, privacy: .public)") }
        /// The wait before speech recognition is tried again; tests pass one they end themselves.
        var speechRetry: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(30)) }
        /// The one bound on everything quit waits for (D6.8, Quit).
        var quitBound: Duration = .seconds(2)
    }

    private struct Run {
        let id: Int
        let recorder: any AlwaysOnRecording
    }

    private(set) var state: AlwaysOnState = .off

    @ObservationIgnored private let deps: Dependencies
    /// The automatic reasons that hold now. `AlwaysOnEnvironment` owns `environmentReasons`, the controller the rest.
    @ObservationIgnored private var automatic: Set<PauseReason> = []
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Reasons whose toast was posted and that have not truly ended since, so a failed retry stays quiet.
    @ObservationIgnored private var spoken: Set<PauseReason> = []
    @ObservationIgnored private var toastIsPause = false

    /// The recorder the state wants, and the one that runs. Only the serial path reads or writes `live`.
    @ObservationIgnored private var wanted: Run?
    @ObservationIgnored private var live: Run?
    @ObservationIgnored private var runs = 0
    /// Closed conversations are being deleted: no recorder may open a new one.
    @ObservationIgnored private var holds = 0
    @ObservationIgnored private var quitting = false
    /// The end of the serial path.
    @ObservationIgnored private var tail: Task<Void, Never>?
    /// Key-downs the serial path delivered whose dictation has not settled, for a recorder that starts meanwhile.
    @ObservationIgnored private var unsettled: [(id: UUID, signal: DictationSignal, at: UInt64)] = []
    @ObservationIgnored private var ownSounds: Set<AlwaysOnOwnSound> = []
    @ObservationIgnored private var callRuns = false
    @ObservationIgnored private var headphones = false

    private static let environmentReasons: Set<PauseReason> = [
        .locked, .displayAsleep, .asleep, .sessionInactive, .lidClosed, .secureInput, .bluetoothMicrophone,
        .microphoneUnavailable, .diskLow, .batteryLow,
    ]

    init(_ dependencies: Dependencies) { deps = dependencies }

    isolated deinit {
        watching?.cancel()
        retry?.cancel()
    }

    // MARK: Launch

    /// The state at launch, once the library opened (D4). On after a clean exit comes back with the owner's pause;
    /// On after an exit that was not clean waits for Resume, whatever Always-on was doing. New Terms leave it stored
    /// and Off until they are accepted, which calls this again; a new consent text does until the owner turns it on
    /// and agrees (D5).
    func restore() {
        let settings = deps.settings
        guard settings.isOn, !state.isOn, deps.termsAccepted(), !settings.needsConsent else { return }
        startWatching()
        let restored = AlwaysOnState.restored(
            isOn: true, ownerPaused: settings.ownerPaused, ranCleanly: settings.ranCleanly, automatic: automatic,
            offered: true)
        // From here an exit is clean only through `markCleanExit()`, a pause included.
        settings.markRunning()
        let unclean = restored.reasons.contains(.restartNeedsResume)
        enter(
            restored, source: .launch,
            toast: unclean
                ? AlwaysOnToasts.afterUnexpectedQuit { [weak self] in
                    guard let self, state.reasons.contains(.restartNeedsResume) else { return false }
                    resume(from: .bar)
                    return true
                } : nil)
    }

    // MARK: The owner's actions

    /// The only way Always-on starts (D5). Without consent to the current text it opens the sheet and starts nothing.
    func turnOn(from source: AlwaysOnStart) {
        guard !state.isOn else { return }
        guard deps.termsAccepted() else { return deps.askForTerms() }
        guard !deps.settings.needsConsent else {
            return deps.showConsent { [weak self] in
                guard let self else { return }
                deps.settings.recordConsent(at: deps.now())
                turnOn(from: source)
            }
        }
        startWatching()
        deps.settings.setOwnerPaused(false)
        deps.settings.markRunning()
        enter(.turnedOn(automatic: automatic), source: source.logSource, turnedOn: true)
    }

    func turnOff(from source: AlwaysOnStart) {
        guard state.isOn else { return }
        enter(.off, source: source.logSource, toast: AlwaysOnToasts.off)
        deps.settings.markOff()
        deps.environment.stop()
        // Read again at the next turn-on, so Off and On is one new try for each of them.
        automatic.subtract(Self.environmentReasons.union([.speechUnavailable, .libraryUnavailable]))
        spoken = []
    }

    /// The Turn Always-on On or Off shortcut and the switch.
    func toggle(from source: AlwaysOnStart) {
        if state.isOn { turnOff(from: source) } else { turnOn(from: source) }
    }

    func pause(from source: AlwaysOnStart) {
        guard state.isOn, !state.hasOwnerReason else { return }
        deps.settings.setOwnerPaused(true)
        enter(state.pausedByOwner(), source: source.logSource, toast: AlwaysOnToasts.paused)
    }

    /// Resume lifts the owner's pause and the wait after an unexpected quit, the only way either ends. It never
    /// turns Always-on on.
    func resume(from source: AlwaysOnStart) {
        guard state.hasOwnerReason else { return }
        deps.settings.setOwnerPaused(false)
        enter(state.resumedByOwner(), source: source.logSource)
    }

    /// The Pause or Resume Always-on shortcut. While Off it does nothing. While something else pauses Always-on it
    /// adds the owner's pause, which then outlives that reason. After an unexpected quit only a click resumes (D4).
    func togglePause(from source: AlwaysOnStart) {
        guard state.isOn, !state.reasons.contains(.restartNeedsResume) else { return }
        if state.hasOwnerReason { resume(from: source) } else { pause(from: source) }
    }

    // MARK: Automatic reasons

    /// `MeetingCoordinator.activity`: a meeting pauses Always-on while it records or is paused (D4).
    func meetingActivityChanged(_ activity: MeetingActivity) {
        switch activity {
        case .recording, .paused: set(.meeting, true)
        case .idle, .processing: set(.meeting, false)
        }
    }

    /// The one loop over `CallDetector.activities` passes each activity here too: a call that plays through the
    /// speakers pauses Always-on (D4).
    func callActivityChanged(_ activity: CallActivity) {
        callRuns = !activity.inputAndOutput.isEmpty
        headphones = activity.headphones
        set(.callOnSpeakers, callRuns && !headphones)
    }

    /// `CallActivity.headphones` changes only with the process list, so the output route is told here as well.
    func outputRouteChanged(headphones: Bool) {
        self.headphones = headphones
        set(.callOnSpeakers, callRuns && !headphones)
    }

    func libraryChanged(open: Bool) { set(.libraryUnavailable, !open) }

    /// A model's readiness, the speech service's status or the dictation language changed: tried again at once, or
    /// paused when nothing serves the language any more (D4).
    func speechReadinessChanged() {
        guard state.isOn else { return }
        if deps.speechReady() {
            set(.speechUnavailable, false)
        } else if state.isRecording {
            // `enter` finds what is missing and waits before it says so.
            enter(.recording, source: .automatic)
        }
    }

    /// Halo's own microphone picker changed. The standing reader follows it at once, and the environment would not
    /// see a Bluetooth choice until macOS next reports a device change (N8).
    func microphoneSelectionChanged() { report(.devicesChanged) }

    /// The hub lost the input. It dropped every demand and restarts nothing by itself.
    func microphoneLost() { report(.microphoneLost) }

    /// `NSWorkspace.willSleepNotification`, called as it is posted: the environment's own stream reaches the main
    /// actor a turn later.
    func systemWillSleep() { report(.asleep(true)) }

    // MARK: Signals

    /// A dictation's key-down or settle, at the instant it is given here.
    func dictationSignal(_ signal: DictationSignal) {
        let instant = deps.hostNow()
        enqueue { [self] in
            switch signal {
            case .keyDown(let id, _): unsettled.append((id, signal, instant))
            case .settled(let id, _, _, _, _): unsettled.removeAll { $0.id == id }
            }
            if let live {
                await live.recorder.dictation(signal, at: instant)
            } else {
                deps.rewrites.dictation(signal, at: instant)
            }
        }
    }

    /// One of Halo's own sounds started or stopped on the speakers. Overlapping sounds are one, from the first
    /// start to the last stop (D6.10).
    func ownSound(_ sound: AlwaysOnOwnSound, playing: Bool) {
        let instant = deps.hostNow()
        let before = !ownSounds.isEmpty
        if playing { ownSounds.insert(sound) } else { ownSounds.remove(sound) }
        let after = !ownSounds.isEmpty
        guard before != after else { return }
        enqueue { [self] in
            if let live {
                await live.recorder.ownSound(playing: after, at: instant)
            } else {
                deps.rewrites.ownSound(playing: after, at: instant)
            }
        }
    }

    // MARK: Deleting

    /// Runs `work` with no conversation open, for Delete All, Erase Immediately and Forget: the journal refuses to
    /// delete one that is recording (D9). Always-on then goes on with a new one.
    func withConversationsClosed<Value>(_ work: () async throws -> Value) async rethrows -> Value {
        holds += 1
        stopRecorder()
        await tail?.value
        defer {
            holds -= 1
            if state.isRecording { startRecorder() }
        }
        return try await work()
    }

    // MARK: Quit

    /// Asks to quit, last in line, since nothing after it can refuse (D6.8, Quit). Writes the clean exit, stops the
    /// recorder and waits for the store and the late zeros, all within `quitBound`.
    func terminate(reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        markCleanExit()
        // Nothing was recorded since launch, so nothing can be waiting.
        guard runs > 0 else { return .terminateNow }
        stopRecorder()
        let path = tail
        let rewrites = deps.rewrites
        let bound = deps.quitBound
        Task {
            let deadline = ContinuousClock.now + bound
            let stopped = await Self.ends(path, within: bound)
            var drained = false
            if stopped { drained = await rewrites.drain(timeout: max(.zero, deadline - .now)) }
            if !drained { deps.log(AlwaysOnLogLine.drainTimedOut) }
            reply()
        }
        return .terminateLater
    }

    /// The app is going away without waiting: what is sealed is on disk, and recovery ends the conversation at the
    /// next launch (D4).
    func applicationWillTerminate() {
        markCleanExit()
        deps.dropDemand()
    }

    /// Writes that Always-on ended with Halo and may go on at the next launch. Not while it waits for Resume after an
    /// unexpected quit, which quitting does not answer, and not while a stored On was never restored: that launch
    /// still has to read how the run before it ended (D4).
    private func markCleanExit() {
        guard state.isOn, !state.reasons.contains(.restartNeedsResume) else { return }
        deps.settings.markCleanExit()
    }

    /// True when `path` ended within `limit`. A task group would wait for it whatever the time.
    private static func ends(_ path: Task<Void, Never>?, within limit: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let timer = Task {
                try? await Task.sleep(for: limit)
                once.resume(false)
            }
            Task {
                await path?.value
                timer.cancel()
                once.resume(true)
            }
        }
    }

    // MARK: State

    private func set(_ reason: PauseReason, _ active: Bool, source: AlwaysOnLogLine.Source = .automatic) {
        guard active ? automatic.insert(reason).inserted : automatic.remove(reason) != nil else { return }
        automaticChanged(began: active ? [reason] : [], ended: active ? [] : [reason], source: source)
    }

    /// Gives the environment an event Halo knows first, and takes its answer at once.
    private func report(_ event: AlwaysOnEnvironment.Event) {
        deps.environment.handle(event)
        environmentChanged()
    }

    /// Takes every environment reason together, so a wake into the lock screen goes from asleep to locked with no
    /// moment of recording between.
    private func environmentChanged() {
        let before = automatic.intersection(Self.environmentReasons)
        let now = deps.environment.reasons
        guard now != before else { return }
        automatic.subtract(before)
        automatic.formUnion(now)
        automaticChanged(began: now.subtracting(before), ended: before.subtracting(now), source: .automatic)
    }

    private func automaticChanged(
        began: Set<PauseReason>, ended: Set<PauseReason>, source: AlwaysOnLogLine.Source
    ) {
        // These two end for good. A microphone or speech recognition may only be tried again (`spoken`).
        spoken.subtract(ended.intersection([.diskLow, .libraryUnavailable]))
        guard state.isOn else { return }
        let owner = state.reasons.filter(\.isOwnerReason)
        let speaks = began.filter { AlwaysOnToasts.speakingReasons.contains($0) && !spoken.contains($0) }.min()
        // While the owner paused it, nothing else that stops it needs an answer.
        let toast = owner.isEmpty ? speaks.map(AlwaysOnToasts.reason) : nil
        if toast != nil, let speaks { spoken.insert(speaks) }
        enter(.on(owner.union(automatic)), source: source, toast: toast)
    }

    /// Moves to `next`, or to a pause when the library or speech recognition is missing for recording. Starts or
    /// stops the recorder first, then logs, then says it: as a toast, or to VoiceOver when no toast shows.
    private func enter(
        _ next: AlwaysOnState, source: AlwaysOnLogLine.Source, toast: NoticeCenter.FeatureToast? = nil,
        turnedOn: Bool = false
    ) {
        var next = next
        var toast = toast
        if next.isRecording, let missing = missingPart() {
            automatic.insert(missing)
            next = next.setting(missing, active: true)
            // Speech recognition may only be loading, so `retrySpeech()` says it later.
            if missing == .libraryUnavailable, spoken.insert(missing).inserted {
                toast = toast ?? AlwaysOnToasts.reason(missing)
            }
        }
        let before = state
        state = next
        if next.isRecording { startRecorder() } else { stopRecorder() }
        retrySpeech()
        guard next != before else { return }
        deps.log(AlwaysOnLogLine.state(next, source: source))
        if turnedOn { spoken.formUnion(next.reasons.intersection(AlwaysOnToasts.speakingReasons)) }
        if let toast = turnedOn ? AlwaysOnToasts.on(next) : toast, post(toast) { return }
        if toastIsPause, next.isRecording || (before.hasOwnerReason && !next.hasOwnerReason) {
            toastIsPause = false
            deps.retireToast(AlwaysOnToasts.key)
        }
        let words = AlwaysOnToasts.spoken(next)
        if words != AlwaysOnToasts.spoken(before) { deps.announce(words) }
    }

    /// Posts `toast` for the state just entered. A later Recording retires it if it said that Always-on is paused.
    private func post(_ toast: NoticeCenter.FeatureToast) -> Bool {
        guard deps.toast(toast) else { return false }
        toastIsPause = state.words != nil
        return true
    }

    /// What recording needs and does not have. Read before every start, so nothing is recorded that could not be
    /// stored or transcribed (D7).
    private func missingPart() -> PauseReason? {
        if deps.library() == nil { return .libraryUnavailable }
        return deps.speechReady() ? nil : .speechUnavailable
    }

    /// Tries speech recognition again every 30 s while it is the reason (D4). A launch waits for its models without
    /// a word; the first try that still finds nothing posts the toast.
    private func retrySpeech() {
        guard state.isOn, automatic.contains(.speechUnavailable) else {
            retry?.cancel()
            retry = nil
            return
        }
        guard retry == nil else { return }
        let wait = deps.speechRetry
        retry = Task { [weak self] in
            while true {
                do { try await wait() } catch { return }
                guard let self, !Task.isCancelled else { return }
                if deps.speechReady() {
                    retry = nil
                    return set(.speechUnavailable, false)
                }
                if !state.hasOwnerReason, spoken.insert(.speechUnavailable).inserted {
                    _ = post(AlwaysOnToasts.reason(.speechUnavailable))
                }
            }
        }
    }

    // MARK: The environment

    private func startWatching() {
        deps.environment.start()
        automatic.subtract(Self.environmentReasons)
        automatic.formUnion(deps.environment.reasons)
        guard watching == nil else { return }
        // One loop for the controller's life: a cancelled loop would finish the environment's one stream, and the
        // next turn-on would never hear of a lock.
        let changes = deps.environment.changes
        watching = Task { [weak self] in
            for await _ in changes { self?.environmentChanged() }
        }
    }

    // MARK: The recorder

    private func startRecorder() {
        guard wanted == nil, holds == 0, !quitting, let library = deps.library() else { return }
        runs += 1
        let run = Run(id: runs, recorder: deps.makeRecorder(library))
        wanted = run
        Task { [weak self] in
            for await event in run.recorder.events { self?.handle(event, from: run) }
        }
        enqueue { [self] in
            // Off or Pause came first: the microphone never opens.
            guard wanted?.id == run.id else { return }
            do {
                try await run.recorder.start()
            } catch {
                // Ends its event stream, so nothing holds a recorder that never ran.
                await run.recorder.stop(at: deps.hostNow(), signalsDelivered: true)
                guard wanted?.id == run.id else { return }
                wanted = nil
                deps.log(AlwaysOnLogLine.failed(.start))
                // The environment ends this at the next device change, wake or activation.
                return report(.microphoneLost)
            }
            live = run
            spoken.remove(.microphoneUnavailable)
            for entry in unsettled { await run.recorder.dictation(entry.signal, at: entry.at) }
        }
    }

    private func stopRecorder() {
        guard let run = wanted else { return }
        wanted = nil
        let instant = deps.hostNow()
        deps.dropDemand()
        enqueue { [self] in
            await run.recorder.stop(at: instant, signalsDelivered: true)
            if live?.id == run.id { live = nil }
        }
    }

    private func handle(_ event: AlwaysOnRecorderEvent, from run: Run) {
        switch event {
        case .pieceEnded(let seconds):
            deps.log(AlwaysOnLogLine.piece(seconds: seconds))
            // The voice detector answered, so a later failure is news again.
            spoken.remove(.speechUnavailable)
        case .conversationEnded(let seconds):
            deps.log(AlwaysOnLogLine.conversation(seconds: seconds))
        case .speechUnavailable:
            deps.log(AlwaysOnLogLine.failed(.speech))
            stopped(run, because: .speechUnavailable)
        case .journalFailed:
            deps.log(AlwaysOnLogLine.failed(.journal))
            stopped(run, because: .libraryUnavailable)
        }
    }

    /// The recorder ended itself. The path still waits for its last writes before another starts.
    private func stopped(_ run: Run, because reason: PauseReason) {
        guard wanted?.id == run.id else { return }
        stopRecorder()
        set(reason, true, source: .recorder)
    }

    #if DEBUG
        /// Returns once the serial path did everything asked of it so far. Tests only.
        func settle() async { await tail?.value }
    #endif

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let before = tail
        tail = Task {
            await before?.value
            await work()
        }
    }
}

/// Resumes a continuation once, from whichever side comes first.
private nonisolated final class ResumeOnce: Sendable {
    private let continuation: Mutex<CheckedContinuation<Bool, Never>?>

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = Mutex(continuation) }

    func resume(_ value: Bool) {
        continuation.withLock { held in
            defer { held = nil }
            return held
        }?.resume(returning: value)
    }
}
