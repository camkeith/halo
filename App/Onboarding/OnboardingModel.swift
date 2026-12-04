import AppKit
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Observation

/// The onboarding flow's live state (design.md D5, D8, D10, D12): which step shows, the permission requests, live
/// grant detection with the injected delays, the microphone proof, the model downloads and the ledger, Parakeet
/// Ultra's engine readiness, Try it, skips and progress. Everything that touches the system is injected, so tests
/// drive it with fakes. The view state comes from the pure `makeState`.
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
    /// `onboarding.downloadConsent`, kept here so the ledger re-renders when it changes.
    private var consent: Bool
    /// One rate meter per downloading model (D8).
    private var meters: [ModelSpec.ID: DownloadMeter] = [:]
    private var ultraEngine = EngineReadiness.loading
    /// The speech service's latest `prepare()` answer; nil until it answers.
    private var speechStatus: SpeechServiceStatus?
    /// The local transcription test (D10); created at the end of `init` because it reads the model.
    @ObservationIgnored private(set) var tryIt: TryItSession!

    /// Runs when the user presses Open Halo on Complete, after `onboarding.completed` is stored.
    @ObservationIgnored var onComplete: () -> Void = {}

    @ObservationIgnored private let progress: OnboardingProgress
    @ObservationIgnored private let monitor: HealthMonitor
    @ObservationIgnored private let effects: OnboardingEffects
    @ObservationIgnored private let guide: GuidePresenter
    @ObservationIgnored private let makeCapture: () -> any MicrophoneCapturing
    @ObservationIgnored private let installs: OnboardingInstalls
    private var installer: any ModelInstalling { installs.installer }
    @ObservationIgnored private let prepare: @Sendable () async throws -> SpeechServiceStatus
    @ObservationIgnored private let appName: String
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let advanceDelay: Duration
    @ObservationIgnored private let staleDelay: Duration
    /// How often the meter samples the capture's level.
    @ObservationIgnored private let meterInterval: Duration
    @ObservationIgnored private let enginePollInterval: Duration
    @ObservationIgnored private let engineTimeout: Duration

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
    @ObservationIgnored private var capture: (any MicrophoneCapturing)?
    @ObservationIgnored private var check = MicrophoneCheck()
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    @ObservationIgnored private var staleTask: Task<Void, Never>?
    @ObservationIgnored private var enginePoll: Task<Void, Never>?
    @ObservationIgnored private var engineReadyLogged = false
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?

    /// `monitor` holds the probes and the 500 ms poll interval, so onboarding, Diagnostics and the status item share
    /// one report (D11). The step starts at the saved one, moved forward when the flow no longer has it.
    init(
        progress: OnboardingProgress,
        monitor: HealthMonitor,
        effects: OnboardingEffects,
        guide: GuidePresenter,
        makeCapture: @escaping () -> any MicrophoneCapturing,
        installs: OnboardingInstalls,
        prepare: @escaping @Sendable () async throws -> SpeechServiceStatus,
        transcriber: DictationTranscriber,
        language: DictationLanguage = TryItSession.defaultLanguage(for: .current),
        appName: String = FileManager.default.displayName(atPath: Bundle.main.bundlePath),
        clock: any Clock<Duration> = ContinuousClock(),
        advanceDelay: Duration = .milliseconds(600),
        staleDelay: Duration = .seconds(3),
        meterInterval: Duration = .milliseconds(33),
        enginePollInterval: Duration = .seconds(1),
        engineTimeout: Duration = .seconds(180)
    ) {
        self.progress = progress
        self.monitor = monitor
        self.effects = effects
        self.guide = guide
        self.makeCapture = makeCapture
        self.installs = installs
        self.prepare = prepare
        self.appName = appName
        self.clock = clock
        self.advanceDelay = advanceDelay
        self.staleDelay = staleDelay
        self.meterInterval = meterInterval
        self.enginePollInterval = enginePollInterval
        self.engineTimeout = engineTimeout
        uptime = clock.stopwatch()
        skipped = progress.skipped
        consent = progress.downloadConsent
        step = .welcome
        step = resolve(progress.step ?? .welcome)
        tryIt = TryItSession(
            capture: { [weak self] in self?.capture }, transcriber: transcriber,
            conditions: { [weak self] in
                self?.tryItConditions ?? TryItConditions(microphone: .notDetermined, status: nil, wait: .loading)
            },
            language: language, clock: clock)
        watchReport()
        watchReadiness()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationDidBecomeActive() }
        }
    }

    isolated deinit {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        for task in [meterTask, eventsTask, advanceTask, staleTask, enginePoll] { task?.cancel() }
        capture?.stop()
    }

    // MARK: View

    var inputs: OnboardingInputs {
        OnboardingInputs(
            step: step, report: monitor.report, skipped: skipped, appName: appName,
            requestingMicrophone: requestingMicrophone, stale: stale, microphoneCheck: microphoneCheck,
            captureHasNoDevice: captureHasNoDevice, captureFailed: captureFailed, level: level,
            tryPhase: tryIt.phase, language: tryIt.language, fastestTest: tryIt.fastest, ledger: ledger,
            animateTurn: true)
    }

    /// The plate's ledger, one row per onboarding model (D8).
    private var ledger: [LedgerRow] {
        ModelRegistry.onboarding.map { spec in
            LedgerRow.make(
                spec: spec, readiness: installer.readiness[spec.id], consent: consent, meter: meters[spec.id],
                engine: ultraEngine)
        }
    }

    /// What Try it needs to record: the Microphone, an engine for the language, and the ledger's reason to wait.
    private var tryItConditions: TryItConditions {
        TryItConditions(
            microphone: monitor.report.microphone, status: speechStatus,
            wait: WaitReason.from(
                ultra: installer.readiness[ModelRegistry.parakeetUltra.id], consent: consent, engine: ultraEngine))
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
            downloadModels: { [weak self] in self?.downloadModels() },
            setLanguage: { [weak self] code in
                if let language = DictationLanguage(rawValue: code) { self?.tryIt.language = language }
            }
        )
    }

    // MARK: Window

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

    /// Download in the ledger after Download Later (or on Try it): stores consent and starts the sequence (D8).
    private func downloadModels() {
        consent = true
        progress.downloadConsent = true
        installs.start()
    }

    /// Try Again on a ledger row: the install again after a store failure, or the engine polling again after
    /// Parakeet Ultra couldn't start (D8).
    private func retryModel(_ id: ModelSpec.ID) {
        if case .failed = installer.readiness[id] {
            installer.install(id)
        } else if id == ModelRegistry.parakeetUltra.id, ultraEngine == .failed {
            pollEngine()
        }
    }

    /// Try it's Try Again: polls the engine again when it couldn't start, installs Parakeet Ultra again when its
    /// download failed, else returns to ready (D10).
    private func tryAgain() {
        switch tryIt.phase {
        case .waitingForModel(.engineFailed): pollEngine()
        case .waitingForModel(.downloadFailed): retryModel(ModelRegistry.parakeetUltra.id)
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

    /// Feeds each download's meter, and starts polling Parakeet Ultra's engine once its install is ready.
    private func readinessChanged() {
        let readiness = installer.readiness
        let now = instant()
        for spec in ModelRegistry.onboarding {
            if case .downloading(let completed, _) = readiness[spec.id] {
                meters[spec.id, default: DownloadMeter()].record(completedBytes: completed, at: now)
            } else if meters[spec.id] != nil {
                meters[spec.id] = nil
            }
        }
        if case .ready = readiness[ModelRegistry.parakeetUltra.id], ultraEngine == .loading, enginePoll == nil {
            pollEngine()
        }
    }

    /// Calls `prepare()` every `enginePollInterval` until Parakeet Ultra reads ready or failed, for at most
    /// `engineTimeout`; failing or timing out shows "Parakeet Ultra couldn't start." with Try Again.
    private func pollEngine() {
        enginePoll?.cancel()
        ultraEngine = .loading
        enginePoll = Task { [weak self, clock, prepare, enginePollInterval, engineTimeout] in
            let elapsed = clock.stopwatch()
            while !Task.isCancelled {
                let status = try? await prepare()
                guard !Task.isCancelled, let self else { return }
                if let status { speechStatus = status }
                switch status?.engines[.ultra] {
                case .ready?:
                    return engineBecameReady()
                case .failed?:
                    return engineFailed()
                default:
                    if elapsed() >= engineTimeout { return engineFailed() }
                }
                try? await clock.sleep(for: enginePollInterval)
            }
        }
    }

    private func engineBecameReady() {
        ultraEngine = .ready
        enginePoll = nil
        guard !engineReadyLogged else { return }
        engineReadyLogged = true
        let seconds = elapsed.map { Self.seconds($0()) } ?? 0
        HaloLog.app.notice("onboarding engine=ready at_s=\(String(format: "%.1f", seconds), privacy: .public)")
    }

    private func engineFailed() {
        ultraEngine = .failed
        enginePoll = nil
    }

    /// One `prepare()` for Try it's languages, unless the engine polling is already asking.
    private func refreshSpeechStatus() {
        guard enginePoll == nil else { return }
        Task { [weak self, prepare] in
            guard let status = try? await prepare() else { return }
            self?.speechStatus = status
        }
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
    private func go(to next: OnboardingStep) {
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
        case .microphone, .typing, .hotkey, .tryIt:
            if liveToken == nil { liveToken = monitor.beginLive() }
            monitor.refresh()
        case .welcome, .complete:
            break
        }
        granted = isGranted(step)
        if step == .tryIt {
            tryIt.installKeyMonitor()
            refreshSpeechStatus()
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
        staleTask?.cancel()
        staleTask = nil
        stopCapture()
        tryIt.removeKeyMonitor()
        liveToken?.end()
        liveToken = nil
    }

    private func isGranted(_ step: OnboardingStep) -> Bool {
        let report = monitor.report
        return switch step {
        case .microphone, .tryIt: report.microphone == .granted
        case .typing: report.scope == .full
        case .hotkey: report.hotkeyReady
        case .welcome, .complete: false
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
                effects.requestListen()
                openWithGuide(.inputMonitoring)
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
        case .tryIt, .complete: break
        }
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
        guide.show(pane, monitor.report.regime, lines)
        effects.openPane(pane)
        if pane == .typing || pane == .inputMonitoring { awaitingReturn = true }
    }

    // MARK: Microphone proof (D10)

    /// Starts the capture: on Microphone with the meter and the proof, on Try it for the test's recordings.
    private func startCapture() {
        stopCapture()
        let capture = makeCapture()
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
        check = MicrophoneCheck()
        microphoneCheck = .listening
        let events = capture.events
        eventsTask = Task { [weak self] in
            for await event in events { self?.captureEvent(event) }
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
    }

    private func captureEvent(_ event: MicrophoneCaptureEvent) {
        switch event {
        case .deviceChanged:
            guard microphoneCheck != .heard else { return }
            check = MicrophoneCheck()
            microphoneCheck = .listening
        case .noInputDevice:
            stopCapture()
            captureHasNoDevice = true
        }
    }

    private func sampleLevel() {
        guard let capture else { return }
        let now = capture.level
        if abs(now - level) >= 0.1 { level = now }
        let result = check.update(level: now, at: instant())
        guard result != microphoneCheck else { return }
        microphoneCheck = result
        // "Heard you" stamps, then the step advances; Continue stays available (D5, D10).
        if result == .heard, step == .microphone { scheduleAdvance() }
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
