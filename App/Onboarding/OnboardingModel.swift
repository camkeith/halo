import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Observation

@MainActor protocol OnboardingMicrophoneCapture: MicrophoneCapturing {
    var inputSample: CaptureInputSample? { get }
}

extension CaptureClient: OnboardingMicrophoneCapture {}

/// The onboarding flow's live state (design.md D5, D8, D10, D12): which step shows, the permission requests, live
/// grant detection with the injected delays, the microphone proof, the model downloads and the ledger with each
/// model's check on this Mac (add-model-self-test D1, D8), Try it, skips and progress. Everything that touches the
/// system is injected, so tests drive it with fakes. The view state comes from the pure `makeState`.
@MainActor @Observable final class OnboardingModel {
    private(set) var step: OnboardingStep
    private var skipped: Set<OnboardingStep>
    private var requestingMicrophone = false
    private var stale = false
    private var microphoneCheck: MicrophoneCheck.Result = .listening
    private var captureHasNoDevice = false
    /// The capture failed to start for a reason other than a missing device (the engine did not start).
    private var captureFailed = false
    private var level = MicrophoneCapture.floor
    /// The Microphone step's level verdict (onboarding-live-mark D6); nil before one exists.
    private var levelVerdict: LevelVerdict?
    /// `onboarding.downloadConsent`, kept here so the ledger re-renders when it changes.
    private var consent: Bool
    /// Models the user removed. They read as not downloaded until a download starts them again.
    private var removedModels: Set<ModelSpec.ID> = []
    /// One rate meter per downloading model (D8).
    private var meters: [ModelSpec.ID: DownloadMeter] = [:]
    /// The local transcription test (D10); created at the end of `init` because it reads the model.
    @ObservationIgnored private(set) var tryIt: TryItSession!
    /// The Any app step (add-dictation D12); created at the end of `init` because it reads the model.
    @ObservationIgnored private(set) var anywhere: AnywhereStep!
    /// The input devices for the Microphone step's picker, read on each check (add-dictation D12).
    private var environment: InputEnvironment

    /// Runs when the user presses Open Halo on Complete, after `onboarding.completed` is stored.
    @ObservationIgnored var onComplete: () -> Void = {}

    @ObservationIgnored private let progress: OnboardingProgress
    @ObservationIgnored private let monitor: HealthMonitor
    @ObservationIgnored private let effects: OnboardingEffects
    @ObservationIgnored private let guide: GuidePresenter
    @ObservationIgnored private let makeCapture: () -> any OnboardingMicrophoneCapture
    @ObservationIgnored private let installs: OnboardingInstalls
    @ObservationIgnored private let choice: DownloadChoice
    /// Bumped when a check changes so the plate re-reads the selection.
    private var selectionTick = 0
    private var installer: any ModelInstalling { installs.installer }
    /// The app's one model checker: each model's check, the speech status poll and the route around a failed
    /// engine (add-model-self-test D1, D9).
    @ObservationIgnored private let selfTests: ModelSelfTests
    /// Reports Try it's busy changes to the checks, which wait while it records or transcribes (D7).
    @ObservationIgnored private var tryItBusyChanges: AsyncStream<Bool>.Continuation?
    @ObservationIgnored private var tryItWasBusy = false
    @ObservationIgnored private let dictation: OnboardingDictation
    @ObservationIgnored private let practiceNote: PracticeNote
    /// Try it stores it as the dictation language on entry when none is stored (add-dictation D12).
    @ObservationIgnored private let defaultLanguage: DictationLanguage
    @ObservationIgnored private let appName: String
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let advanceDelay: Duration
    @ObservationIgnored private let staleDelay: Duration
    /// How often the meter samples the capture's level.
    @ObservationIgnored private let meterInterval: Duration

    /// Time since the window first opened, for the step log (D12); nil until then.
    @ObservationIgnored private var elapsed: (() -> Duration)?
    /// `MicrophoneCheck` and `DownloadMeter` measure in continuous instants; this base plus `uptime` keeps them on
    /// the injected clock.
    @ObservationIgnored private let instantBase = ContinuousClock.now
    @ObservationIgnored private let uptime: () -> Duration
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var liveToken: HealthMonitor.LiveToken?
    @ObservationIgnored private var granted = false
    /// Halo opened the typing or Input Monitoring pane on this step and has not come back yet (D5).
    @ObservationIgnored private var awaitingReturn = false
    /// The typing prompt runs once per process (D5).
    @ObservationIgnored private var typingRequested = false
    @ObservationIgnored private var capture: (any OnboardingMicrophoneCapture)?
    @ObservationIgnored private var proofGeneration: UInt64?
    @ObservationIgnored private var check = MicrophoneCheck()
    @ObservationIgnored private var tracker = MicrophoneLevelTracker()
    /// True while Too loud holds the Microphone step's automatic advance after "Heard you" (onboarding-live-mark D6).
    @ObservationIgnored private var advanceHeld = false
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    @ObservationIgnored private var staleTask: Task<Void, Never>?
    @ObservationIgnored private var engineReadyLogged = false
    /// Reads the speech status while Try it or Any app waits for its engine to load (add-model-self-test D1).
    @ObservationIgnored private var statusPoll: Task<Void, Never>?
    @ObservationIgnored private let statusInterval: Duration
    @ObservationIgnored private var activationObservers: [any NSObjectProtocol] = []
    /// The Any app panel is up (add-dictation D12); a pane's guide replaces it.
    @ObservationIgnored private var anywherePanel: AnywherePanelContent?
    /// Ends an earlier panel watch when the step is entered again.
    @ObservationIgnored private var panelWatch = 0

    /// `monitor` holds the probes and the 500 ms poll interval, so onboarding, Diagnostics and the status item share
    /// one report (D11). The step starts at the saved one, moved forward when the flow no longer has it.
    init(
        progress: OnboardingProgress,
        monitor: HealthMonitor,
        effects: OnboardingEffects,
        guide: GuidePresenter,
        makeCapture: @escaping () -> any OnboardingMicrophoneCapture,
        installs: OnboardingInstalls,
        selfTests: ModelSelfTests,
        transcriber: DictationTranscriber,
        dictation: OnboardingDictation,
        practiceNote: PracticeNote,
        defaultLanguage: DictationLanguage = TryItSession.defaultLanguage(for: .current),
        appName: String = FileManager.default.displayName(atPath: Bundle.main.bundlePath),
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        now: @escaping @MainActor () -> Date = Date.init,
        clock: any Clock<Duration> = ContinuousClock(),
        advanceDelay: Duration = .milliseconds(600),
        staleDelay: Duration = .seconds(3),
        meterInterval: Duration = .milliseconds(33),
        statusInterval: Duration = .seconds(1),
        memoryBytes: UInt64? = HardwareMemory.bytes,
        choice: DownloadChoice? = nil
    ) {
        self.progress = progress
        self.monitor = monitor
        self.effects = effects
        self.guide = guide
        self.makeCapture = makeCapture
        self.installs = installs
        self.choice = choice ?? DownloadChoice(progress: progress, memoryBytes: memoryBytes)
        self.selfTests = selfTests
        self.dictation = dictation
        self.practiceNote = practiceNote
        self.defaultLanguage = defaultLanguage
        environment = dictation.environment()
        self.appName = appName
        self.clock = clock
        self.advanceDelay = advanceDelay
        self.staleDelay = staleDelay
        self.meterInterval = meterInterval
        self.statusInterval = statusInterval
        uptime = clock.stopwatch()
        skipped = progress.skipped
        consent = progress.downloadConsent
        removedModels = progress.removedModels
        step = .welcome
        step = resolve(progress.step ?? .welcome)
        tryIt = TryItSession(
            capture: { [weak self] in self?.capture }, transcriber: transcriber,
            conditions: { [weak self] in
                self?.tryItConditions
                    ?? TryItConditions(
                        microphone: .notDetermined, status: nil,
                        wait: .loading(engine: ModelRegistry.parakeetUltra.displayName))
            },
            settings: dictation.settings,
            cleanup: TryItCleanup(
                settings: dictation.cleanupSettings, cleaner: dictation.cleaner, lowPower: dictation.lowPower),
            preferredEngine: { [weak selfTests, settings = dictation.settings] in
                selfTests?.preferredEngine(pin: settings.speechPin) ?? settings.speechPin
            },
            clock: clock)
        anywhere = AnywhereStep(
            source: dictation.source, clock: clock, now: now, ownPID: ownPID,
            hotkeyReady: { [weak monitor] in monitor?.report.hotkeyReady ?? false })
        watchReport()
        watchReadiness()
        watchChecks()
        let (busyChanges, busyContinuation) = AsyncStream.makeStream(of: Bool.self)
        tryItBusyChanges = busyContinuation
        selfTests.bindTryIt(
            QuietGate(isHeld: { [weak self] in self?.tryIt.isBusy ?? false }, heldChanges: busyChanges))
        watchTryItBusy()
        let center = NotificationCenter.default
        activationObservers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.applicationDidBecomeActive() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.applicationDidResignActive() }
            },
        ]
    }

    isolated deinit {
        for observer in activationObservers { NotificationCenter.default.removeObserver(observer) }
        for task in [meterTask, eventsTask, advanceTask, staleTask, statusPoll] { task?.cancel() }
        tryItBusyChanges?.finish()
        capture?.stop()
    }

    // MARK: View

    var inputs: OnboardingInputs {
        OnboardingInputs(
            step: step, report: monitor.report, skipped: skipped, appName: appName,
            requestingMicrophone: requestingMicrophone, stale: stale, microphoneCheck: microphoneCheck,
            captureHasNoDevice: captureHasNoDevice, captureFailed: captureFailed, level: level,
            levelVerdict: levelVerdict, tryPhase: tryIt.phase, language: tryIt.language, fastestTest: tryIt.fastest,
            anywherePhase: anywhere.phase, anywhereWait: anywhereWait, anywhereResult: anywhere.result,
            dictationKey: dictation.settings.key, environment: environment, microphone: dictation.settings.microphone,
            microphoneName: dictation.settings.microphoneName, ledger: ledger, routedAround: routedAround,
            modelDownloadsOffline: installs.isOffline,
            recommendedIDs: choice.recommended, memoryKnown: choice.memoryKnown, animateTurn: true)
    }

    /// Why no engine serves the dictation language for the Any app step; nil when one does.
    private var anywhereWait: WaitReason? {
        let conditions = tryItConditions
        return conditions.status?.canServe(dictation.settings.language) == true ? nil : conditions.wait
    }

    /// The plate's ledger, one row per model first run offers (not the word boosting model, add-personalization D6),
    /// with its check (add-model-self-test D8).
    private var ledger: [LedgerRow] {
        _ = selectionTick
        let pin = dictation.settings.speechPin
        return DownloadChoice.firstRunModels.map { spec in
            LedgerRow.make(
                spec: spec, readiness: installer.readiness[spec.id], consent: consented(spec.id),
                meter: meters[spec.id], check: selfTests.checks[spec.id],
                route: selfTests.route(for: spec.id, pin: pin),
                checked: choice.contains(spec.id), withheld: removedModels.contains(spec.id))
        }
    }

    /// The engine dictation uses in place of each failed speech model it routes around, for Complete (D8).
    private var routedAround: [String: String] {
        let pin = dictation.settings.speechPin
        var names: [String: String] = [:]
        for spec in ModelRegistry.all {
            if let name = selfTests.route(for: spec.id, pin: pin).routedName { names[spec.id] = name }
        }
        return names
    }

    /// The engine Try it records with and waits on (add-model-self-test D9): the preferred engine (the pin, or the
    /// engine routed around a failed check) when it can run on this Mac, else the routing table's order over the
    /// models on this Mac or on their way: Parakeet Ultra for its languages, Parakeet TDT v2 for English, then Apple
    /// Speech when it has the language. So a Mac with only Parakeet TDT v2, or with no download and Apple's
    /// English, waits on that engine; with none of them, Parakeet Ultra's download is what Try it offers.
    private var routedEngine: SpeechEngineID {
        let language = step == .anywhere ? dictation.settings.language : tryIt.language
        let ultra = ModelRegistry.parakeetUltra.id
        let v2 = ModelRegistry.parakeetV2.id
        switch selfTests.preferredEngine(pin: dictation.settings.speechPin) {
        case .parakeetV2? where language == .en && arriving(v2): return .parakeetV2
        case .appleSpeech?: return .appleSpeech
        case .ultra? where language.isUltraLanguage && arriving(ultra): return .ultra
        default: break
        }
        if language.isUltraLanguage, arriving(ultra) { return .ultra }
        if language == .en, arriving(v2) { return .parakeetV2 }
        if selfTests.speechStatus?.appleLanguages.contains(language) == true { return .appleSpeech }
        return language.isUltraLanguage ? .ultra : .appleSpeech
    }

    /// Whether a model is on this Mac or on its way: installing, queued, failed to install, chosen for the
    /// download the user agreed to, or known to the speech service.
    private func arriving(_ id: ModelSpec.ID) -> Bool {
        let engine: SpeechEngineID = id == ModelRegistry.parakeetV2.id ? .parakeetV2 : .ultra
        if let state = selfTests.speechStatus?.engines[engine], state != .notInstalled { return true }
        switch installer.readiness[id] {
        case .ready?, .downloading?, .verifying?, .queued?, .paused?, .failed?: return true
        case .missing?, nil: return consented(id) && choice.contains(id)
        }
    }

    /// What Try it needs to record: the Microphone, an engine for the language, and the routed engine's reason to
    /// wait. Apple Speech is no download; it is checked only as a fallback, so an unchecked Apple Speech serves.
    private var tryItConditions: TryItConditions {
        let engine = routedEngine
        let id = ModelSelfTests.modelID(for: engine)
        let check = selfTests.checks[id]
        let wait: WaitReason
        let checked: Bool
        if engine == .appleSpeech {
            wait = WaitReason.from(engine: engine.displayName, check: check)
            checked = check == nil || check?.isPassed == true
        } else {
            wait = WaitReason.from(
                readiness: installer.readiness[id], consent: consented(id), engine: engine.displayName, check: check)
            checked = check?.isPassed == true
        }
        return TryItConditions(
            microphone: monitor.report.microphone, status: selfTests.speechStatus, wait: wait, engineChecked: checked)
    }

    var state: OnboardingViewState { Self.makeState(inputs) }

    var actions: OnboardingActions {
        OnboardingActions(
            primary: { [weak self] in self?.primary() },
            secondary: { [weak self] in self?.secondary() },
            notNow: { [weak self] in self?.notNow() },
            keepChosenApps: { [weak self] in self?.advance() },
            quitAndReopen: { [weak self] in self?.effects.quitAndReopen() },
            openKeyboardSettings: { [weak self] in self?.openWithGuide(.keyboard) },
            openSoundSettings: { [weak self] in self?.effects.openPane(.sound) },
            controlDown: { [weak self] in self?.tryIt.controlDown() },
            controlUp: { [weak self] in self?.tryIt.controlUp() },
            toggleRecording: { [weak self] in self?.tryIt.toggle() },
            cancelRecording: { [weak self] in self?.tryIt.cancel() },
            tryAgain: { [weak self] in self?.tryAgain() },
            retryModel: { [weak self] in self?.retryModel($0) },
            checkModelAgain: { [weak self] in self?.selfTests.checkAgain($0) },
            useFallback: { [weak self] in self?.selfTests.useFallback(for: $0) },
            removeModel: { [weak self] in self?.removeModel($0) },
            downloadModels: { [weak self] in self?.downloadModels() },
            toggleModel: { [weak self] id in self?.toggleModel(id) },
            setLanguage: { [weak self] code in
                guard let self, let language = DictationLanguage(rawValue: code) else { return }
                tryIt.language = language
                pollSpeechStatus()
            },
            setMicrophone: { [weak self] uid in self?.setMicrophone(uid) },
            openTerms: { [weak self] in self?.effects.openLegal("terms") },
            openPrivacy: { [weak self] in self?.effects.openLegal("privacy") },
            // The plate's live mark reads the step's capture each frame; Try it records from it too
            // (onboarding-live-mark D9).
            level: { [weak self] in self?.capture?.level ?? MicrophoneCapture.floor }
        )
    }

    // MARK: Window

    /// Settings › General, Run Setup Again. Models and dictation settings are left as they are.
    func restartAtWelcome() {
        progress.completed = false
        progress.skipped = []
        skipped = []
        step = .welcome
        progress.step = .welcome
    }

    /// The window is showing: the first time, the saved step is entered and logged; later, its live checks and
    /// the microphone resume.
    func windowDidShow() {
        guard !visible else { return }
        visible = true
        if elapsed == nil {
            elapsed = clock.stopwatch()
            refreshSpeechStatus()
            enter(step)
        } else {
            startStep()
        }
    }

    /// The window closed, was minimized or Halo was hidden: the microphone, polling and guide stop; the step stays
    /// stored (D12). `windowDidShow` resumes them.
    func windowDidClose() {
        guard visible else { return }
        visible = false
        stopStep()
        guide.close()
    }

    /// The window closed (not only minimized or hidden): the practice note goes too (add-dictation D12).
    func windowWillClose() {
        practiceNote.remove()
        windowDidClose()
    }

    /// Download in the ledger after Download Later (or on Try it), and Settings' Download Models. Stores consent
    /// and installs the checked models. A removed model that is still checked comes back (D8).
    func downloadModels() {
        let ids = choice.installOrder
        guard installs.download(ids) else { return }
        consent = true
        removedModels.subtract(ids)
    }

    private func toggleModel(_ id: String) {
        choice.toggle(id)
        selectionTick += 1
    }

    /// Confirmed removal of a downloaded model. The files go and the row returns to not downloaded, including
    /// while those files are still ready; the checks forget the model once its files are gone (D6).
    private func removeModel(_ id: ModelSpec.ID) {
        removedModels.insert(id)
        installs.skip(id)
        Task { await installer.remove(id) }
    }

    /// Consent for `id`, unless the user removed it and has not asked for it again.
    private func consented(_ id: ModelSpec.ID) -> Bool {
        consent && !installs.isPaused && !removedModels.contains(id)
    }

    /// Try Again on a ledger row after a store failure: the install again (D8). A failed check has Check Again.
    private func retryModel(_ id: ModelSpec.ID) {
        guard case .failed = installer.readiness[id], installs.retry(id) else { return }
        removedModels.remove(id)
    }

    /// Try it's Try Again and Check Again: checks the routed engine again when it failed its check, installs it
    /// again when its download failed, else returns to ready (D10, add-model-self-test D9).
    private func tryAgain() {
        let phase: TryPhase
        if step == .anywhere {
            guard case .waitingForModel(let reason) = state.anywherePhase else { return anywhere.tryAgain() }
            phase = .waitingForModel(reason)
        } else {
            phase = tryIt.phase
        }
        switch phase {
        case .waitingForModel(.engineFailed): selfTests.checkAgain(ModelSelfTests.modelID(for: routedEngine))
        case .waitingForModel(.downloadFailed): retryModel(ModelSelfTests.modelID(for: routedEngine))
        default: tryIt.reset()
        }
    }

    // MARK: Models and the engine (D8)

    private func watchReadiness() {
        readinessChanged()
        withObservationTracking {
            _ = installer.readiness
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchReadiness() }
        }
    }

    /// Feeds each download's meter.
    private func readinessChanged() {
        let readiness = installer.readiness
        let now = instant()
        for spec in DownloadChoice.firstRunModels {
            if case .downloading(let completed, _) = readiness[spec.id] {
                meters[spec.id, default: DownloadMeter()].record(completedBytes: completed, at: now)
            } else if meters[spec.id] != nil {
                meters[spec.id] = nil
            }
        }
    }

    /// Logs once when the engine Try it routes to passes its check (the engine poll lives in `ModelSelfTests`).
    /// The observation ends after the line.
    private func watchChecks() {
        withObservationTracking {
            checksChanged()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchChecks() }
        }
    }

    private func checksChanged() {
        guard !engineReadyLogged, selfTests.checks[ModelSelfTests.modelID(for: routedEngine)]?.isPassed == true
        else { return }
        engineReadyLogged = true
        let seconds = elapsed.map { Self.seconds($0()) } ?? 0
        HaloLog.app.notice("onboarding engine=ready at_s=\(String(format: "%.1f", seconds), privacy: .public)")
    }

    /// Tells the checks each time Try it starts or stops recording or transcribing (D7).
    private func watchTryItBusy() {
        let busy = withObservationTracking {
            tryIt.isBusy
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchTryItBusy() }
        }
        guard busy != tryItWasBusy else { return }
        tryItWasBusy = busy
        tryItBusyChanges?.yield(busy)
    }

    /// One status read for Try it's languages; it starts no load (add-model-self-test D1).
    private func refreshSpeechStatus() {
        selfTests.refreshStatus()
    }

    /// Reads the status now and, while Try it or Any app shows and its engine cannot take the language yet, once a
    /// second, so an engine that finishes loading after a relaunch is seen without leaving the step. It starts no
    /// load, stops at a failed engine (its check says so), and stops when the step ends.
    private func pollSpeechStatus() {
        statusPoll?.cancel()
        statusPoll = Task { [weak self, clock, statusInterval] in
            while await self?.readStatusAndWait() == true {
                try? await clock.sleep(for: statusInterval)
            }
        }
    }

    private func readStatusAndWait() async -> Bool {
        await selfTests.readStatus()
        guard !Task.isCancelled, step == .tryIt || step == .anywhere else { return false }
        guard let status = selfTests.speechStatus else { return true }
        let engine = routedEngine
        if case .failed = status.engines[engine] { return false }
        let language = step == .anywhere ? dictation.settings.language : tryIt.language
        return !SpeechServiceStatus.canServe(
            engine, language: language, ultra: status.engines[.ultra] ?? .notInstalled,
            v2: status.engines[.parakeetV2] ?? .notInstalled, appleLanguages: Set(status.appleLanguages))
    }

    // MARK: Steps

    private var flow: [OnboardingStep] {
        let report = monitor.report
        return OnboardingFlow.steps(regime: report.regime, scope: report.scope, skipped: skipped)
    }

    /// `step` when the flow has it, else the next step the flow has in the canonical order.
    private func resolve(_ step: OnboardingStep) -> OnboardingStep {
        let flow = flow
        if flow.contains(step) { return step }
        let order = OnboardingStep.allCases
        let index = order.firstIndex(of: step) ?? 0
        return flow.first { order.firstIndex(of: $0) ?? 0 > index } ?? .complete
    }

    private func advance() {
        let flow = flow
        if let index = flow.firstIndex(of: step), flow.indices.contains(index + 1) {
            go(to: flow[index + 1])
        } else {
            let next = resolve(step)
            go(to: next == step ? .complete : next)
        }
    }

    /// Stops the microphone and the step's checks before the step changes (D10), then enters the next one.
    /// Leaving Any app deletes its practice note (add-dictation D12).
    private func go(to next: OnboardingStep) {
        if step == .anywhere { practiceNote.remove() }
        stopStep()
        enter(next)
    }

    private func enter(_ next: OnboardingStep) {
        step = next
        stale = false
        requestingMicrophone = false
        awaitingReturn = false
        microphoneCheck = .listening
        progress.step = next
        let seconds = elapsed.map { Self.seconds($0()) } ?? 0
        HaloLog.app.notice(
            "onboarding step=\(next.rawValue, privacy: .public) at_s=\(String(format: "%.1f", seconds), privacy: .public)"
        )
        startStep()
    }

    /// The live checks for a step that shows a permission, the microphone for a granted Microphone step, and the
    /// advance for a step that is already granted.
    private func startStep() {
        guard visible else { return }
        switch step {
        case .microphone, .typing, .hotkey, .tryIt, .anywhere:
            if liveToken == nil { liveToken = monitor.beginLive() }
            monitor.refresh()
        case .welcome, .complete:
            break
        }
        granted = isGranted(step)
        // Try it's own test owns Fn while it shows, so global dictation waits (add-dictation D12).
        dictation.setSuspended(step == .tryIt)
        if step == .tryIt {
            if !dictation.settings.hasStoredLanguage { dictation.settings.language = defaultLanguage }
            tryIt.installKeyMonitor()
            pollSpeechStatus()
        }
        if step == .anywhere {
            anywhere.enter(active: effects.isActive())
            pollSpeechStatus()
            watchAnywherePanel()
        }
        guard granted else { return }
        switch step {
        case .microphone, .tryIt: startCapture()
        case .typing, .hotkey: scheduleAdvance()
        default: break
        }
    }

    private func stopStep() {
        advanceTask?.cancel()
        advanceTask = nil
        statusPoll?.cancel()
        statusPoll = nil
        staleTask?.cancel()
        staleTask = nil
        stopCapture()
        tryIt.removeKeyMonitor()
        dictation.setSuspended(false)
        anywhere.leave()
        panelWatch += 1
        hideAnywherePanel()
        liveToken?.end()
        liveToken = nil
    }

    private func isGranted(_ step: OnboardingStep) -> Bool {
        let report = monitor.report
        return switch step {
        case .microphone, .tryIt: report.microphone == .granted
        case .typing: report.scope == .full
        case .hotkey: report.hotkeyReady
        case .welcome, .anywhere, .complete: false
        }
    }

    /// Whether the step's check still reads off, for Quit and Reopen. Choose Apps is an answer, not a stale check.
    private func stillOff(_ step: OnboardingStep) -> Bool {
        let report = monitor.report
        return switch step {
        case .typing: report.scope == .notGranted
        case .hotkey: !report.hotkeyReady
        default: false
        }
    }

    private func scheduleAdvance() {
        advanceTask?.cancel()
        let from = step
        advanceTask = Task { [weak self, clock, advanceDelay] in
            try? await clock.sleep(for: advanceDelay)
            guard !Task.isCancelled, let self, step == from else { return }
            if from == .microphone, !microphoneProofIsCurrent() { return }
            advance()
        }
    }

    // MARK: Live detection (D5)

    /// Runs `reportChanged` on every check, not only when an answer changes, so a capture that failed while the
    /// device stayed the same is retried on the next poll (D10).
    private func watchReport() {
        withObservationTracking {
            _ = monitor.report
            _ = monitor.checkedAt
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.reportChanged()
                self?.watchReport()
            }
        }
    }

    private func reportChanged() {
        guard visible else { return }
        let devices = dictation.environment()
        if devices != environment { environment = devices }
        let report = monitor.report
        if report.microphone != .notDetermined { requestingMicrophone = false }
        let now = isGranted(step)
        defer { granted = now }
        if now && !granted {
            // The granted state stamps in the view; Halo asks to come forward and the guide says Allowed.
            stale = false
            effects.activate()
            guide.markAllowed()
            switch step {
            case .microphone, .tryIt: startCapture()
            case .typing, .hotkey: scheduleAdvance()
            default: break
            }
        } else if !now && granted, step == .microphone || step == .tryIt {
            // The Microphone was turned off while the step shows: the capture stops with it.
            stopCapture()
        } else if step == .microphone || step == .tryIt, now, capture == nil, report.inputDevice != nil {
            // A microphone connected while the step shows "Connect a microphone.", or a start that failed on the
            // same device (a Bluetooth renegotiation, an engine error): retried on each check (D10).
            startCapture()
        }
    }

    /// Halo came back. After it opened the typing or Input Monitoring pane, a check still off `staleDelay` later
    /// offers Quit and Reopen (D5 "Known caches"). The Microphone check is live, so it never does.
    func applicationDidBecomeActive() {
        activityChanged()
        guard visible, awaitingReturn, step == .typing || step == .hotkey else { return }
        awaitingReturn = false
        let from = step
        staleTask?.cancel()
        staleTask = Task { [weak self, clock, staleDelay] in
            try? await clock.sleep(for: staleDelay)
            guard !Task.isCancelled, let self, step == from else { return }
            monitor.refresh()
            if stillOff(from) { stale = true }
        }
    }

    /// Halo went to the background: on Any app the panel shows (add-dictation D12).
    func applicationDidResignActive() {
        activityChanged()
    }

    private func activityChanged() {
        guard visible, step == .anywhere else { return }
        anywhere.activeChanged(effects.isActive())
        updateAnywherePanel()
    }

    // MARK: Any app panel (add-dictation D12)

    /// Mirrors the step in the guide panel while Halo is not active, through every change of the step's state.
    private func watchAnywherePanel() {
        panelWatch += 1
        let watch = panelWatch
        withObservationTracking {
            updateAnywherePanel()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.panelWatch == watch else { return }
                self.watchAnywherePanel()
            }
        }
    }

    /// Reads the step's state before Halo's activity, so the observation follows the state while Halo is active.
    private func updateAnywherePanel() {
        let content = visible && step == .anywhere ? state.anywherePanel : nil
        guard let content, !effects.isActive() else { return hideAnywherePanel() }
        guard content != anywherePanel else { return }
        anywherePanel = content
        guide.showAnywhere(content) { [weak self] in self?.effects.activate() }
    }

    private func hideAnywherePanel() {
        guard anywherePanel != nil else { return }
        anywherePanel = nil
        guide.close()
    }

    // MARK: Actions (D5, D13)

    private func primary() {
        let report = monitor.report
        switch step {
        case .welcome:
            downloadModels()
            advance()
        case .microphone, .tryIt:
            switch report.microphone {
            case .notDetermined: requestMicrophone()
            case .denied, .restricted: openWithGuide(.microphone)
            case .granted: advance()
            }
        case .typing:
            switch report.scope {
            case .full:
                advance()
            case .chosenAppsOnly:
                openWithGuide(.typing, lines: SystemSettingsPane.allAppsGuideLines(appName: appName))
            case .notGranted:
                requestTyping()
            }
        case .hotkey:
            if report.hotkeyReady {
                advance()
            } else {
                requestInputMonitoring()
            }
        case .anywhere:
            switch state.anywherePhase {
            case .microphoneNeeded(let denied): denied ? openWithGuide(.microphone) : requestMicrophone()
            case .hotkeyOff, .notNoticed: requestInputMonitoring()
            default: advance()
            }
        case .complete:
            stopStep()
            progress.completed = true
            onComplete()
        }
    }

    /// Download Later on Welcome, Continue on a Microphone step without a device, and Open System Settings in
    /// the body of a stale typing or Input Monitoring step.
    private func secondary() {
        switch step {
        case .welcome, .microphone: advance()
        case .typing: openWithGuide(.typing)
        case .hotkey: openWithGuide(.inputMonitoring)
        case .anywhere:
            if case .copied = state.anywherePhase { openWithGuide(.typing) } else { practiceNote.create() }
        case .tryIt, .complete: break
        }
    }

    /// Input Monitoring's request and pane with the guide. On 27.3 the key listener starts first, because creating
    /// its tap may list Halo under Input Monitoring (add-dictation D12).
    private func requestInputMonitoring() {
        if monitor.report.regime == .protectionOverride { dictation.startListener() }
        effects.requestListen()
        openWithGuide(.inputMonitoring)
    }

    private func notNow() {
        skipped.insert(step)
        progress.skipped = skipped
        advance()
    }

    private func requestMicrophone() {
        requestingMicrophone = true
        Task { [weak self, effects] in
            _ = await effects.requestMicrophone()
            self?.requestingMicrophone = false
            self?.monitor.refresh()
        }
    }

    /// Before 27.3 the first press shows the system prompt (which offers its own Open System Settings) with the
    /// guide, and later presses open the pane. On 27.3 the request calls run once (they may list Halo under
    /// "Recently Requested"), then every press opens the pane with the guide.
    private func requestTyping() {
        let regime = monitor.report.regime
        if regime == .protectionOverride {
            if !typingRequested {
                effects.requestPostEvent()
                effects.promptTyping()
                typingRequested = true
            }
            openWithGuide(.typing)
        } else if !typingRequested {
            typingRequested = true
            effects.promptTyping()
            guide.show(.typing, regime, nil)
            awaitingReturn = true
        } else {
            openWithGuide(.typing)
        }
    }

    private func openWithGuide(_ pane: SystemSettingsPane, lines: [String]? = nil) {
        // The pane's guide takes the panel's place, so the Any app mode shows again only after a change.
        anywherePanel = nil
        guide.show(pane, monitor.report.regime, lines)
        effects.openPane(pane)
        if pane == .typing || pane == .inputMonitoring { awaitingReturn = true }
    }

    // MARK: Microphone proof (D10)

    /// Starts the capture: on Microphone with the meter and the proof, on Try it for the test's recordings.
    private func startCapture() {
        stopCapture()
        let capture = makeCapture()
        capture.select(deviceUID: resolvedDevice(in: environment))
        do {
            try capture.start()
        } catch {
            let noDevice = error as? MicrophoneCaptureError == .noInputDevice
            captureHasNoDevice = noDevice
            captureFailed = !noDevice
            return
        }
        captureHasNoDevice = false
        captureFailed = false
        self.capture = capture
        let events = capture.events
        eventsTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled else { return }
                self?.captureEvent(event)
            }
        }
        guard step == .microphone else { return }
        meterTask = Task { [weak self, clock, meterInterval] in
            while !Task.isCancelled {
                self?.sampleLevel()
                try? await clock.sleep(for: meterInterval)
            }
        }
    }

    /// Stops the capture, cancelling a Try it recording first (nothing is sent).
    private func stopCapture() {
        tryIt.cancel()
        meterTask?.cancel()
        meterTask = nil
        eventsTask?.cancel()
        eventsTask = nil
        capture?.stop()
        capture = nil
        level = MicrophoneCapture.floor
        resetMicrophoneProof()
    }

    /// The device the microphone setting resolves to now (add-dictation D6), nil to follow the system default.
    private func resolvedDevice(in environment: InputEnvironment) -> String? {
        let settings = dictation.settings
        return settings.microphone.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed,
            lastKnownName: settings.microphoneName
        ).device?.uid
    }

    /// The Microphone step's picker: stores the choice with the device's name and restarts the capture on it.
    private func setMicrophone(_ uid: String?) {
        let settings = dictation.settings
        environment = dictation.environment()
        if let uid {
            settings.microphone = .device(uid: uid)
            settings.microphoneName = environment.devices.first { $0.uid == uid }?.name
        } else {
            settings.microphone = .automatic
        }
        if capture != nil { startCapture() }
    }

    private func captureEvent(_ event: MicrophoneCaptureEvent) {
        switch event {
        case .deviceChanged:
            guard step == .microphone else { return }
            environment = dictation.environment()
            resetMicrophoneProof()
        case .noInputDevice:
            stopCapture()
            captureHasNoDevice = true
        }
    }

    /// Input changes invalidate both the verdict and the advance it scheduled.
    private func resetMicrophoneProof() {
        tracker.reset()
        levelVerdict = nil
        advanceHeld = false
        guard step == .microphone else { return }
        advanceTask?.cancel()
        advanceTask = nil
        proofGeneration = nil
        check = MicrophoneCheck()
        microphoneCheck = .listening
    }

    /// Recheck the grant and the running input, which may change before their notifications arrive.
    private func microphoneProofIsCurrent() -> Bool {
        monitor.refresh()
        guard isGranted(.microphone) else {
            stopCapture()
            return false
        }
        environment = dictation.environment()
        guard let sample = microphoneSample(), sample.generation == proofGeneration else {
            resetMicrophoneProof()
            return false
        }
        return true
    }

    private func microphoneSample() -> CaptureInputSample? {
        // Dictation owns the shared input. A selected device can differ from the one delivering samples.
        guard let expectedUID = resolvedDevice(in: environment), let sample = capture?.inputSample,
            sample.deviceUID == expectedUID
        else { return nil }
        return sample
    }

    private func sampleLevel() {
        guard let sample = microphoneSample() else {
            level = MicrophoneCapture.floor
            if proofGeneration != nil { resetMicrophoneProof() }
            return
        }
        if sample.generation != proofGeneration {
            resetMicrophoneProof()
            proofGeneration = sample.generation
        }
        let now = sample.level
        if abs(now - level) >= 0.1 { level = now }
        let at = instant()
        setLevelVerdict(tracker.update(level: now, at: at).map(Self.levelVerdict))
        let result = check.update(level: now, at: at)
        guard result != microphoneCheck else { return }
        microphoneCheck = result
        // "Heard you" stamps, then the step advances unless the level is too loud; Continue stays available (D5,
        // D10; onboarding-live-mark D6).
        guard result == .heard, step == .microphone else { return }
        if levelVerdict == .tooLoud { advanceHeld = true } else { scheduleAdvance() }
    }

    /// Stores the verdict. After "Heard you" on Microphone, too loud holds the automatic advance, and the next verdict
    /// that is not too loud schedules it once. Clearing the verdict on a device change does not schedule an
    /// advance; the replacement device must earn its own "Heard you" (onboarding-live-mark D6).
    private func setLevelVerdict(_ verdict: LevelVerdict?) {
        guard verdict != levelVerdict else { return }
        levelVerdict = verdict
        guard step == .microphone, microphoneCheck == .heard else { return }
        if verdict == .tooLoud {
            advanceTask?.cancel()
            advanceTask = nil
            advanceHeld = true
        } else if advanceHeld, verdict != nil {
            advanceHeld = false
            scheduleAdvance()
        }
    }

    private static func levelVerdict(_ verdict: MicrophoneLevelVerdict) -> LevelVerdict {
        switch verdict {
        case .tooQuiet: .tooQuiet
        case .good: .good
        case .tooLoud: .tooLoud
        }
    }

    // MARK: Time

    /// Now, as a continuous instant read from the injected clock.
    private func instant() -> ContinuousClock.Instant {
        instantBase + uptime()
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

extension Clock where Duration == Swift.Duration {
    /// The time since this call, read from this clock.
    func stopwatch() -> () -> Swift.Duration {
        let start = now
        return { start.duration(to: now) }
    }
}
