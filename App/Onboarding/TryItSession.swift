import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// What Try it needs before it can record (design.md D10 "Readiness"), read from the model on demand.
struct TryItConditions {
    var microphone: MicrophoneAccess
    /// The speech service's latest status; nil until it answers.
    var status: SpeechServiceStatus?
    /// Why it waits, from the ledger row and the check of the engine Try it routes to (add-model-self-test D9).
    var wait: WaitReason
    /// That engine passed its check on this Mac, so Try it never records into an engine that failed or is
    /// still being checked.
    var engineChecked = true
}

/// What Try it cleans its transcript with (add-dictation-cleanup D15): the user's cleanup settings, the speech
/// service's model host, Low Power Mode and the clock the reply deadline sleeps on.
struct TryItCleanup {
    var settings: CleanupSettings
    var cleaner: DictationCleaner
    var lowPower: @MainActor () -> Bool
    var clock: any InsertionClock = SystemInsertionClock()
}

/// The Try it step's local test (design.md D2, D10): Fn or Control and Option while the onboarding window is key,
/// or the Hold to Talk control, records through the running capture, streams 16 kHz audio to the speech service
/// and shows the words, cleaned the way dictation cleans them (add-dictation-cleanup D15, no caret context), with the
/// time from stop to cleaned text. The text lives only in `phase` and is never logged or stored; the language is the
/// stored dictation language `dictation.language` (add-dictation D12).
@MainActor @Observable final class TryItSession {
    /// The v1 full languages (synthesis D25), in picker order.
    static let languages: [(language: DictationLanguage, name: String)] = [
        (.en, "English"), (.de, "German"), (.fr, "French"), (.es, "Spanish"), (.pt, "Portuguese"),
        (.it, "Italian"), (.nl, "Dutch"),
    ]

    /// The system language when it is one of `languages`, else English.
    static func defaultLanguage(for locale: Locale) -> DictationLanguage {
        let code = locale.language.languageCode?.identifier
        return languages.first { $0.language.rawValue == code }?.language ?? .en
    }

    /// Reads and writes `dictation.language`, so the choice here is the dictation language (add-dictation D12).
    var language: DictationLanguage {
        get { settings.language }
        set { settings.language = newValue }
    }
    /// The fastest measured test in this process, in seconds, for the Complete step.
    private(set) var fastest: Double?

    /// Recording or transcribing (hands-free included): model checks wait (add-model-self-test D7).
    var isBusy: Bool { activity != .idle }

    private enum Activity: Equatable { case idle, recording, writing }
    /// What started a recording: a key (Fn or Control and Option) or the Hold to Talk control.
    private enum Source { case key, control }

    private var activity = Activity.idle
    /// Ready, a result or a message, shown while idle.
    private var outcome = TryPhase.ready
    private var handsFree = false
    private var level = MicrophoneCapture.floor
    private var elapsed = 0.0

    @ObservationIgnored private let settings: DictationSettings
    @ObservationIgnored private let cleanup: TryItCleanup
    @ObservationIgnored private let capture: () -> (any MicrophoneCapturing)?
    @ObservationIgnored private let transcriber: DictationTranscriber
    @ObservationIgnored private let conditions: () -> TryItConditions
    /// The engine dictation would prefer: the pin, or the engine routed around a failed check (D9).
    @ObservationIgnored private let preferredEngine: @MainActor () -> SpeechEngineID?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let minimumHold: Duration
    @ObservationIgnored private let cap: Duration
    @ObservationIgnored private let meterInterval: Duration

    @ObservationIgnored private var source = Source.control
    @ObservationIgnored private var held: (() -> Duration)?
    @ObservationIgnored private var recordingCapture: (any MicrophoneCapturing)?
    /// Counts recordings, so a finish that runs after a newer recording began leaves that one alone.
    @ObservationIgnored private var recordings = 0
    @ObservationIgnored private var sessionID: UUID?
    /// Forwards the chunks in order; returns whether the session began.
    @ObservationIgnored private var forward: Task<Bool, Never>?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var capTask: Task<Void, Never>?
    /// The press that stopped a hands-free recording; its release does nothing.
    @ObservationIgnored private var swallowRelease = false
    @ObservationIgnored private var chordDown = false
    @ObservationIgnored private var keyMonitor: Any?

    init(
        capture: @escaping () -> (any MicrophoneCapturing)?,
        transcriber: DictationTranscriber,
        conditions: @escaping () -> TryItConditions,
        settings: DictationSettings,
        cleanup: TryItCleanup,
        preferredEngine: (@MainActor () -> SpeechEngineID?)? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        minimumHold: Duration = .milliseconds(300),
        cap: Duration = .seconds(15),
        meterInterval: Duration = .milliseconds(33)
    ) {
        self.capture = capture
        self.transcriber = transcriber
        self.conditions = conditions
        self.settings = settings
        self.cleanup = cleanup
        self.preferredEngine = preferredEngine ?? { settings.speechPin }
        self.clock = clock
        self.minimumHold = minimumHold
        self.cap = cap
        self.meterInterval = meterInterval
    }

    isolated deinit {
        removeKeyMonitor()
        for task in [meterTask, capTask] { task?.cancel() }
        forward?.cancel()
    }

    // MARK: State

    /// The phase the step shows: recording and writing first, then what blocks a start, then the last outcome.
    var phase: TryPhase {
        switch activity {
        case .recording: .listening(level: level, elapsed: elapsed, handsFree: handsFree)
        case .writing: .writing
        case .idle: blocked ?? outcome
        }
    }

    /// Why a recording cannot start now: no Microphone, no running capture (no usable input device), or no
    /// engine for the language (the ledger's reason).
    private var blocked: TryPhase? {
        let now = conditions()
        switch now.microphone {
        case .granted: break
        case .notDetermined: return .microphoneNeeded(denied: false)
        case .denied, .restricted: return .microphoneNeeded(denied: true)
        }
        guard capture() != nil else { return .noInputDevice }
        guard now.engineChecked, now.status?.canServe(language) == true else { return .waitingForModel(now.wait) }
        return nil
    }

    // MARK: Input (design.md D10 "Keys and the control")

    /// Fn, or Control and Option, went down.
    func keyDown() {
        press(.key)
    }

    /// Fn, or Control and Option, came up: a hold shorter than `minimumHold` is not sent.
    func keyUp() {
        release(.key)
    }

    /// Another key during the first `minimumHold` of a key hold cancels it (Fn plus an arrow key).
    func otherKey() {
        guard activity == .recording, source == .key, !handsFree, let held, held() < minimumHold else { return }
        cancel()
    }

    /// The Hold to Talk control was pressed (mouse or Space).
    func controlDown() {
        press(.control)
    }

    /// The control was released: a hold of `minimumHold` or more was push-to-talk; a shorter press (a click)
    /// keeps recording hands-free.
    func controlUp() {
        release(.control)
    }

    /// A click, Return or the accessibility action: starts a hands-free recording, or stops one.
    func toggle() {
        switch activity {
        case .idle: start(source: .control, handsFree: true)
        case .recording: stop()
        case .writing: break
        }
    }

    /// Stops without sending and returns to ready (Esc, leaving the step, closing the window).
    func cancel() {
        guard activity == .recording else { return }
        endCapture()
        abandonSession()
        activity = .idle
        outcome = .ready
    }

    /// Try Again after a message or a result: back to ready.
    func reset() {
        guard activity == .idle else { return }
        outcome = .ready
    }

    private func press(_ from: Source) {
        switch activity {
        case .idle:
            start(source: from, handsFree: false)
        case .recording where handsFree:
            swallowRelease = true
            stop()
        case .recording, .writing:
            break
        }
    }

    private func release(_ from: Source) {
        if swallowRelease {
            swallowRelease = false
            return
        }
        guard activity == .recording, source == from, !handsFree, let held else { return }
        guard held() < minimumHold else { return stop() }
        switch from {
        case .control:
            handsFree = true
        case .key:
            cancel()
            outcome = .message(TryPhase.tooShortMessage)
        }
    }

    // MARK: Pipeline (design.md D10 "Pipeline")

    private func start(source: Source, handsFree: Bool) {
        guard blocked == nil, let capture = capture() else { return }
        let id = UUID()
        self.source = source
        self.handsFree = handsFree
        swallowRelease = false
        held = clock.stopwatch()
        level = MicrophoneCapture.floor
        elapsed = 0
        outcome = .ready
        activity = .recording
        sessionID = id
        recordingCapture = capture
        recordings += 1
        // The step's meter already runs this capture; starting it again marks the press as the instant the
        // recording begins at, so no audio from before the press (or from an earlier attempt) is sent
        // (add-capture-hub D6). Recording starts at once so no audio is lost while the session opens; the stream
        // buffers until the forwarding task sends it.
        try? capture.start()
        let chunks = capture.beginRecording()
        let request = SpeechSessionRequest(
            sessionID: id, language: language, preferredEngine: preferredEngine())
        forward = Task { [transcriber] in
            await transcriber.prewarm(request.language, request.preferredEngine)
            do {
                _ = try await transcriber.begin(request)
            } catch {
                return false
            }
            for await chunk in chunks { await transcriber.append(id, chunk) }
            return true
        }
        meterTask = Task { [weak self, clock, meterInterval] in
            while !Task.isCancelled {
                self?.sampleMeter()
                try? await clock.sleep(for: meterInterval)
            }
        }
        capTask = Task { [weak self, clock, cap] in
            try? await clock.sleep(for: cap)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    private func stop() {
        guard activity == .recording, let id = sessionID, let forward else { return }
        activity = .writing
        let measure = clock.stopwatch()
        endCapture()
        Task { [weak self, transcriber] in
            guard await forward.value else {
                self?.finish(.message(TryPhase.failureMessage))
                return
            }
            do {
                let transcript = try await transcriber.finish(id)
                await self?.clean(transcript, measure: measure)
            } catch {
                self?.finish(.message(TryPhase.failureMessage))
            }
        }
    }

    /// Cleans the transcript as dictation would, with no caret context, then shows it; silence skips cleanup.
    private func clean(_ transcript: Transcript, measure: () -> Duration) async {
        let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return finish(transcript, cleaned: nil, seconds: Self.seconds(measure())) }
        let cleaned = await DictationCleanup.run(
            text: words, language: transcript.language, bundleID: nil, context: nil, settings: cleanup.settings,
            cleaner: cleanup.cleaner, lowPower: cleanup.lowPower(), clock: cleanup.clock)
        finish(transcript, cleaned: cleaned, seconds: Self.seconds(measure()))
    }

    /// Shows the cleaned words and the hallmark, which names S1-mini when its output was used (D15); logs only the
    /// engine, the cleanup route and the milliseconds (D16).
    private func finish(_ transcript: Transcript, cleaned: CleanedTranscript?, seconds: Double) {
        let engine = transcript.engine
        let milliseconds = Int((seconds * 1000).rounded())
        let route = cleaned?.route.rawValue ?? "none"
        HaloLog.app.notice(
            "onboarding try engine=\(engine.rawValue, privacy: .public) cleanup=\(route, privacy: .public) ms=\(milliseconds, privacy: .public)"
        )
        // A filler-only dictation cleans to nothing: nothing would be inserted, so it reads as silence.
        guard let text = cleaned?.text, !text.isEmpty else { return finish(.message(TryPhase.silenceMessage)) }
        fastest = min(fastest ?? seconds, seconds)
        let name = engine.displayName
        let model = cleaned?.modelID.flatMap { id in ModelRegistry.all.first { $0.id == id }?.displayName }
        let spoken = cleaned.map(\.transcript).flatMap { $0 == text ? nil : $0 }
        finish(
            .result(
                text: text, hallmark: TryPhase.hallmark(engine: name, cleanup: model, seconds: seconds),
                caption: engine == (preferredEngine() ?? .ultra) ? nil : TryPhase.fallbackCaption(engine: name),
                spoken: spoken))
    }

    private func finish(_ next: TryPhase) {
        forward = nil
        sessionID = nil
        activity = .idle
        outcome = next
    }

    /// Stops the meter and the cap and finishes the recording through now (add-capture-hub D7): the stream ends
    /// once it holds the audio up to this instant, so the last word is kept.
    private func endCapture() {
        meterTask?.cancel()
        meterTask = nil
        capTask?.cancel()
        capTask = nil
        if let capture = recordingCapture {
            let release = mach_absolute_time()
            let recording = recordings
            Task { [weak self] in
                // A recording begun since then already ended this one (a client's new reader ends its old one).
                if let self, self.recordings != recording { return }
                await capture.finishRecording(through: release)
            }
        }
        recordingCapture = nil
        held = nil
        level = MicrophoneCapture.floor
    }

    /// Drops a recording that will not be sent: the forwarding stops, and a session that began is cancelled.
    private func abandonSession() {
        guard let forward, let id = sessionID else { return }
        forward.cancel()
        self.forward = nil
        sessionID = nil
        Task { [transcriber] in
            if await forward.value { await transcriber.cancel(id) }
        }
    }

    private func sampleMeter() {
        guard activity == .recording, let recordingCapture, let held else { return }
        level = recordingCapture.level
        elapsed = Self.seconds(held())
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    // MARK: Keys (design.md D10)

    /// Watches Fn, Control and Option and Esc in the onboarding window while Try it is visible. A local monitor
    /// sees only Halo's own events, so it needs no Input Monitoring.
    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return consumed ? nil : event
        }
    }

    func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        chordDown = false
    }

    /// Fn is key code 63 with `.function`; the chord is Control and Option both down. Esc while recording
    /// cancels and is consumed (returns true). Events count only while the onboarding window is key.
    private func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, window.isKeyWindow,
            window.identifier == OnboardingWindowController.identifier
        else { return false }
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 63 {
                flags.contains(.function) ? keyDown() : keyUp()
            } else {
                // VoiceOver's own modifier is Control and Option, so the chord is left to it while it runs.
                let chord = flags.contains([.control, .option]) && !NSWorkspace.shared.isVoiceOverEnabled
                if chord, !chordDown {
                    chordDown = true
                    keyDown()
                } else if !chord, chordDown {
                    chordDown = false
                    keyUp()
                }
            }
            return false
        case .keyDown:
            if event.keyCode == 53, activity == .recording {
                cancel()
                return true
            }
            otherKey()
            return false
        default:
            return false
        }
    }
}
