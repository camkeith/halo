import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// The speech service as Try it uses it (design.md D10 "Pipeline"); `live` wraps the app's client, tests pass
/// fakes. The client already logs only numbers, never the text.
struct SpeechTranscriber {
    var prewarm: @Sendable (DictationLanguage) async -> Void
    var begin: @Sendable (SpeechSessionRequest) async throws -> SpeechEngineID
    var append: @Sendable (UUID, [Float]) async -> Void
    var finish: @Sendable (UUID) async throws -> Transcript
    var cancel: @Sendable (UUID) async -> Void

    static func live(_ client: SpeechServiceClient) -> SpeechTranscriber {
        SpeechTranscriber(
            prewarm: { await client.prewarm($0) },
            begin: { try await client.beginSession($0) },
            append: { await client.appendAudio(sessionID: $0, samples: $1) },
            finish: { try await client.finishSession(sessionID: $0) },
            cancel: { await client.cancelSession(sessionID: $0) })
    }
}

/// What Try it needs before it can record (design.md D10 "Readiness"), read from the model on demand.
struct TryItConditions {
    var microphone: MicrophoneAccess
    /// The speech service's latest `prepare()` answer; nil until it answers.
    var status: SpeechServiceStatus?
    /// Why it waits, from the ledger's Parakeet Ultra row.
    var wait: WaitReason
}

/// The Try it step's local test (design.md D2, D10): Fn or Control and Option while the onboarding window is key,
/// or the Hold to Talk control, records through the running capture, streams 16 kHz audio to the speech service
/// and shows the words with the time from stop to transcript. The text lives only in `phase` and is never logged
/// or stored; the language is in memory only (add-dictation owns the stored setting).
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

    var language: DictationLanguage
    /// The fastest measured test in this process, in seconds, for the Complete step.
    private(set) var fastest: Double?

    private enum Activity: Equatable { case idle, recording, writing }
    /// What started a recording: a key (Fn or Control and Option) or the Hold to Talk control.
    private enum Source { case key, control }

    private var activity = Activity.idle
    /// Ready, a result or a message, shown while idle.
    private var outcome = TryPhase.ready
    private var handsFree = false
    private var level = MicrophoneCapture.floor
    private var elapsed = 0.0

    @ObservationIgnored private let capture: () -> (any MicrophoneCapturing)?
    @ObservationIgnored private let transcriber: SpeechTranscriber
    @ObservationIgnored private let conditions: () -> TryItConditions
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let minimumHold: Duration
    @ObservationIgnored private let cap: Duration
    @ObservationIgnored private let meterInterval: Duration

    @ObservationIgnored private var source = Source.control
    @ObservationIgnored private var held: (() -> Duration)?
    @ObservationIgnored private var recordingCapture: (any MicrophoneCapturing)?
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
        transcriber: SpeechTranscriber,
        conditions: @escaping () -> TryItConditions,
        language: DictationLanguage = TryItSession.defaultLanguage(for: .current),
        clock: any Clock<Duration> = ContinuousClock(),
        minimumHold: Duration = .milliseconds(300),
        cap: Duration = .seconds(15),
        meterInterval: Duration = .milliseconds(33)
    ) {
        self.capture = capture
        self.transcriber = transcriber
        self.conditions = conditions
        self.language = language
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
        guard now.status?.canServe(language) == true else { return .waitingForModel(now.wait) }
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
        // Recording starts at once so no audio is lost while the session opens; the stream buffers until the
        // forwarding task sends it.
        let chunks = capture.beginRecording()
        let request = SpeechSessionRequest(sessionID: id, language: language)
        forward = Task { [transcriber] in
            await transcriber.prewarm(request.language)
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
                self?.finish(transcript, seconds: Self.seconds(measure()))
            } catch {
                self?.finish(.message(TryPhase.failureMessage))
            }
        }
    }

    /// Shows the words and the hallmark; logs only the engine and the milliseconds (D16).
    private func finish(_ transcript: Transcript, seconds: Double) {
        let engine = transcript.engine
        let milliseconds = Int((seconds * 1000).rounded())
        HaloLog.app.notice(
            "onboarding try engine=\(engine.rawValue, privacy: .public) ms=\(milliseconds, privacy: .public)")
        let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return finish(.message(TryPhase.silenceMessage)) }
        fastest = min(fastest ?? seconds, seconds)
        let name = engine.displayName
        finish(
            .result(
                text: words, hallmark: TryPhase.hallmark(engine: name, seconds: seconds),
                caption: engine == .ultra ? nil : TryPhase.fallbackCaption(engine: name)))
    }

    private func finish(_ next: TryPhase) {
        forward = nil
        sessionID = nil
        activity = .idle
        outcome = next
    }

    /// Stops the meter and the cap and ends the recording, which flushes the last chunk and ends the stream.
    private func endCapture() {
        meterTask?.cancel()
        meterTask = nil
        capTask?.cancel()
        capTask = nil
        recordingCapture?.endRecording()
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
