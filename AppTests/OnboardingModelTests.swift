import AppKit
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The onboarding model with fakes (design.md D5, D12 "Injection"): no test requests a permission, opens System
/// Settings, starts the real microphone or writes the app's defaults. Delays are 10 ms and every wait has a 5 s
/// deadline, so no result depends on wall-clock timing.
@Suite @MainActor struct OnboardingModelTests {
    /// What the fake probes answer; tests flip it to simulate a grant in System Settings.
    @MainActor final class FakeSystem {
        var microphone = MicrophoneAccess.granted
        var trusted = false
        var listen = false
        var device: InputDevice? = InputDevice(
            name: "Built-in Microphone", uid: "BuiltInMicrophoneDevice", transport: .builtIn)
        var fnUsage: Int? = 0
        /// The 27.3 all-apps answer; nil before 27.3.
        var allApps: Bool?
        /// How many times the Microphone probe ran.
        var microphoneReads = 0

        var probes: PermissionProbes {
            PermissionProbes(
                microphone: {
                    self.microphoneReads += 1
                    return self.microphone
                }, inputDevice: { self.device },
                accessibilityTrusted: { self.trusted }, allAppsTrusted: { self.allApps }, listenAccess: { self.listen },
                listenPreflight: { false }, postPreflight: { false }, fnUsage: { self.fnUsage }, secureInput: { false },
                pasteboard: { .default })
        }
    }

    /// A capture whose recordings yield 1 s of zeros (ten 100 ms chunks) and end on `endRecording`. `start()`
    /// throws `startError` while it is set; each successful start opens a new events stream that `emit` feeds,
    /// like a new `MicrophoneCapture`.
    @MainActor final class FakeCapture: MicrophoneCapturing {
        var level = -30.0
        private(set) var events: AsyncStream<MicrophoneCaptureEvent>
        private var eventContinuation: AsyncStream<MicrophoneCaptureEvent>.Continuation
        var startError: (any Error)?
        /// Every `start()` call, including those that threw.
        var startAttempts = 0
        /// Successful starts.
        var started = 0
        var stops = 0
        var prepares = 0
        var pauses = 0
        var recordings = 0
        var onStop: () -> Void = {}
        private var recording: AsyncStream<[Float]>.Continuation?

        init() {
            (events, eventContinuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
        }

        func start() throws {
            startAttempts += 1
            if let startError { throw startError }
            started += 1
            (events, eventContinuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
        }

        func prepare() throws {
            prepares += 1
        }

        func stop() {
            stops += 1
            onStop()
        }

        func pauseInput() {
            pauses += 1
        }

        var firstBufferHostTime: UInt64? { nil }
        /// The UID of each `select(deviceUID:)` call, in order.
        var selected: [String?] = []

        func select(deviceUID: String?) {
            selected.append(deviceUID)
        }

        func emit(_ event: MicrophoneCaptureEvent) {
            eventContinuation.yield(event)
        }

        func beginRecording() -> AsyncStream<[Float]> {
            recordings += 1
            let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
            for _ in 0..<10 { continuation.yield([Float](repeating: 0, count: MicrophoneCapture.chunkSize)) }
            recording = continuation
            return stream
        }

        func endRecording() {
            recording?.finish()
            recording = nil
        }
    }

    /// Records each install's start and end; with `holdUltra`, Parakeet Ultra's install waits for `releaseUltra`.
    @MainActor @Observable final class FakeInstaller: ModelInstalling {
        var readiness: [ModelSpec.ID: ModelReadiness] = [:]
        var installed: [ModelSpec.ID] = []
        var log: [String] = []
        @ObservationIgnored var holdUltra = false
        @ObservationIgnored private var gate: CheckedContinuation<Void, Never>?

        func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
            installed.append(id)
            log.append("start \(id)")
            guard holdUltra, id == ModelRegistry.parakeetUltra.id else {
                log.append("end \(id)")
                return nil
            }
            return Task {
                await withCheckedContinuation { self.gate = $0 }
                self.log.append("end \(id)")
            }
        }

        func releaseUltra() {
            gate?.resume()
            gate = nil
        }
    }

    /// The speech service: records calls; `finish` advances the test clock by `latency` and returns `transcript`.
    @MainActor final class FakeSpeech {
        var requests: [SpeechSessionRequest] = []
        var appended = 0
        var finished = 0
        var cancelled = 0
        var transcript = Transcript(
            text: "Hello from Halo.", engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 1000,
            decodeMilliseconds: 40)
        let clock: TestClock?
        let latency: Duration

        init(clock: TestClock? = nil, latency: Duration = .milliseconds(50)) {
            self.clock = clock
            self.latency = latency
        }

        private func begin(_ request: SpeechSessionRequest) -> SpeechEngineID {
            requests.append(request)
            return transcript.engine
        }

        private func finish() -> Transcript {
            finished += 1
            clock?.advance(by: latency)
            return transcript
        }

        var transcriber: DictationTranscriber {
            DictationTranscriber(
                prewarm: { _ in },
                begin: { await self.begin($0) },
                append: { _, _ in await MainActor.run { self.appended += 1 } },
                finish: { _ in await self.finish() },
                cancel: { _ in await MainActor.run { self.cancelled += 1 } })
        }
    }

    /// Records every effect and guide call.
    @MainActor final class Recorder {
        var opened: [SystemSettingsPane] = []
        var guides: [SystemSettingsPane] = []
        var prompts = 0
        var postEventRequests = 0
        var listenRequests = 0
        var microphoneRequests = 0
        var activations = 0
        var allowed = 0

        var effects: OnboardingEffects {
            OnboardingEffects(
                openPane: { self.opened.append($0) },
                requestMicrophone: {
                    self.microphoneRequests += 1
                    return false
                },
                promptTyping: { self.prompts += 1 }, requestPostEvent: { self.postEventRequests += 1 },
                requestListen: { self.listenRequests += 1 },
                activate: { self.activations += 1 }, quitAndReopen: {})
        }

        var guide: GuidePresenter {
            GuidePresenter(
                show: { pane, _, _ in self.guides.append(pane) }, markAllowed: { self.allowed += 1 }, close: {})
        }
    }

    static let macOS27Point3 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)

    /// One model on macOS 26.1 (or `osVersion`) at `step`, in a defaults suite removed by `cleanUp`.
    @MainActor final class Harness {
        let system = FakeSystem()
        let recorder = Recorder()
        let capture = FakeCapture()
        let installer = FakeInstaller()
        let installs: OnboardingInstalls
        let speech: FakeSpeech
        let suiteName = "OnboardingModelTests.\(UUID().uuidString)"
        let progress: OnboardingProgress
        let monitor: HealthMonitor
        let model: OnboardingModel

        init(
            step: OnboardingStep, configure: (FakeSystem) -> Void = { _ in }, staleDelay: Duration = .seconds(5),
            readiness: [ModelSpec.ID: ModelReadiness] = [:], holdUltra: Bool = false,
            prepare: @escaping @Sendable () async throws -> SpeechServiceStatus = {
                throw SpeechServiceError.sessionNotFound
            },
            testClock: TestClock? = nil,
            meterInterval: Duration = .milliseconds(10),
            captureError: (any Error)? = nil,
            osVersion: OperatingSystemVersion = OperatingSystemVersion(
                majorVersion: 26, minorVersion: 1, patchVersion: 0)
        ) {
            configure(system)
            capture.startError = captureError
            installs = OnboardingInstalls(installer: installer)
            installer.readiness = readiness
            installer.holdUltra = holdUltra
            speech = FakeSpeech(clock: testClock)
            progress = OnboardingProgress(defaults: UserDefaults(suiteName: suiteName)!)
            progress.step = step
            monitor = HealthMonitor(
                probes: system.probes,
                facts: SystemFacts(osVersion: osVersion, signature: .certificate),
                pollInterval: .milliseconds(10))
            let capture = capture
            model = OnboardingModel(
                progress: progress, monitor: monitor, effects: recorder.effects, guide: recorder.guide,
                makeCapture: { capture }, installs: installs, prepare: prepare, transcriber: speech.transcriber,
                language: .en, appName: "Halo", clock: testClock.map { $0 as any Clock<Duration> } ?? ContinuousClock(),
                advanceDelay: .milliseconds(10), staleDelay: staleDelay, meterInterval: meterInterval)
            model.windowDidShow()
        }

        func cleanUp() {
            model.windowDidClose()
            progress.defaults.removePersistentDomain(forName: suiteName)
        }
    }

    @Test func typingGrantedInSettingsAdvances() async {
        let harness = Harness(step: .typing)
        defer { harness.cleanUp() }
        #expect(harness.model.state.currentStep == .typing)
        // First press: the system prompt and the guide; second press: the pane and the guide (D5).
        harness.model.actions.primary()
        #expect(harness.recorder.prompts == 1)
        #expect(harness.recorder.opened.isEmpty)
        harness.model.actions.primary()
        #expect(harness.recorder.opened == [.typing])
        #expect(harness.recorder.guides == [.typing, .typing])

        harness.system.trusted = true
        #expect(await eventually { harness.model.state.currentStep == .tryIt })
        #expect(harness.recorder.allowed >= 1)
        #expect(harness.recorder.activations >= 1)
        #expect(harness.progress.step == .tryIt)
    }

    /// macOS 27.3: the request calls run once, then every press opens the pane with the guide (D5).
    @Test func typingOn27Point3RequestsOnceThenOpensThePane() {
        let harness = Harness(step: .typing, osVersion: Self.macOS27Point3)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        harness.model.actions.primary()
        #expect(harness.recorder.postEventRequests == 1)
        #expect(harness.recorder.prompts == 1)
        #expect(harness.recorder.opened == [.typing, .typing])
        #expect(harness.recorder.guides == [.typing, .typing])
        #expect(harness.model.state.guideLines.first?.hasPrefix("Click + below the list") == true)
    }

    /// macOS 27.3 Choose Apps: Allow All Apps opens the typing pane with the all-apps guide, without a request.
    @Test func chosenAppsOnlyOpensTheTypingPane() {
        let harness = Harness(
            step: .typing,
            configure: {
                $0.trusted = true
                $0.allApps = false
            }, osVersion: Self.macOS27Point3)
        defer { harness.cleanUp() }
        #expect(harness.model.state.permission == .chosenAppsOnly)
        harness.model.actions.primary()
        #expect(harness.recorder.opened == [.typing])
        #expect(harness.recorder.guides == [.typing])
        #expect(harness.recorder.prompts == 0)
        #expect(harness.recorder.postEventRequests == 0)
        #expect(harness.model.state.guideLines == SystemSettingsPane.allAppsGuideLines(appName: "Halo"))
    }

    /// Minimizing the window (or hiding Halo) stops the microphone; showing it again restarts it (D10).
    @Test func minimizeStopsTheCapture() {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        let controller = OnboardingWindowController(model: harness.model)
        var stops = 0
        harness.capture.onStop = { stops += 1 }
        #expect(harness.capture.started == 1)
        controller.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        #expect(stops == 1)
        harness.model.windowDidShow()
        #expect(harness.capture.started == 2)
    }

    /// The live guide panel outlives the call that made the presenter (finding: it was held only weakly).
    @Test func liveGuidePresenterKeepsThePanel() {
        weak var weakPanel: SettingsGuidePanel?
        let presenter: GuidePresenter = {
            let panel = SettingsGuidePanel(anchorWindow: nil)
            weakPanel = panel
            return .live(panel)
        }()
        #expect(weakPanel != nil)
        presenter.close()
    }

    @Test func continueOnMicrophoneStopsTheCaptureFirst() async {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        #expect(harness.capture.started == 1)
        var order: [String] = []
        harness.capture.onStop = { order.append("stop on \(harness.model.state.currentStep.rawValue)") }
        harness.model.actions.primary()
        order.append("now on \(harness.model.state.currentStep.rawValue)")
        #expect(order.first == "stop on microphone")
        #expect(order.last == "now on typing")
    }

    @Test func staleAfterReturnOnTypingAndHotkey() async {
        for step in [OnboardingStep.typing, .hotkey] {
            let harness = Harness(step: step, staleDelay: .milliseconds(50))
            defer { harness.cleanUp() }
            harness.model.actions.primary()
            harness.model.applicationDidBecomeActive()
            #expect(await eventually { harness.model.state.permission == .stale })
            #expect(harness.model.state.primaryButton == .quitAndReopen)
        }
    }

    @Test func microphoneNeverGoesStale() async {
        let harness = Harness(
            step: .microphone, configure: { $0.microphone = .notDetermined }, staleDelay: .milliseconds(50))
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(await eventually { harness.recorder.microphoneRequests == 1 })
        harness.model.applicationDidBecomeActive()
        let deadline = ContinuousClock.now + .milliseconds(250)
        while ContinuousClock.now < deadline {
            #expect(harness.model.state.permission != .stale)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func escapeOnAPermissionStepChangesNothing() {
        let harness = Harness(step: .typing)
        defer { harness.cleanUp() }
        let before = harness.model.state
        harness.model.actions.cancelRecording()
        #expect(harness.model.state == before)
    }

    @Test func notNowStoresTheSkipAndAdvances() {
        let harness = Harness(step: .typing)
        defer { harness.cleanUp() }
        harness.model.actions.notNow()
        #expect(harness.progress.skipped == [.typing])
        #expect(harness.model.state.currentStep == .hotkey)
        #expect(harness.model.state.numberedSteps == [.microphone, .typing, .hotkey, .tryIt])
    }

    @Test func inputMonitoringRequestsThenOpensThePane() {
        let harness = Harness(step: .hotkey)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(harness.recorder.listenRequests == 1)
        #expect(harness.recorder.opened == [.inputMonitoring])
        #expect(harness.recorder.guides == [.inputMonitoring])
    }

    // MARK: Downloads and the engine (D8, task 8.1)

    @Test func getStartedInstallsUltraThenS1Mini() async {
        let harness = Harness(step: .welcome, holdUltra: true)
        defer { harness.cleanUp() }
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        harness.model.actions.primary()
        #expect(harness.progress.downloadConsent)
        #expect(await eventually { harness.installer.log == ["start \(ultra)"] })
        for _ in 0..<20 { await Task.yield() }
        #expect(harness.installer.log == ["start \(ultra)"])
        harness.installer.releaseUltra()
        #expect(
            await eventually {
                harness.installer.log == ["start \(ultra)", "end \(ultra)", "start \(s1)", "end \(s1)"]
            })
    }

    @Test func downloadLaterStartsNoInstall() async {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        harness.model.actions.secondary()
        for _ in 0..<20 { await Task.yield() }
        #expect(harness.installer.installed.isEmpty)
        #expect(!harness.progress.downloadConsent)
        #expect(harness.model.state.currentStep == .microphone)
        let phases = harness.model.state.ledger.map(\.phase)
        #expect(phases == ModelRegistry.onboarding.map { .notDownloaded(totalBytes: $0.totalBytes) })
        // The ledger's Download stores consent and starts the same sequence.
        harness.model.actions.downloadModels()
        #expect(harness.progress.downloadConsent)
        #expect(await eventually { harness.installer.installed == ModelRegistry.onboarding.map(\.id) })
    }

    @Test func engineFailureShowsTheEngineRow() async {
        let harness = Harness(
            step: .welcome,
            readiness: [ModelRegistry.parakeetUltra.id: .ready(URL(filePath: "/nonexistent"))],
            prepare: { SpeechServiceStatus(engines: [.ultra: .failed(description: "x")], appleLanguages: []) })
        defer { harness.cleanUp() }
        let failed = LedgerRow.Phase.failed(message: "Parakeet Ultra couldn't start.")
        #expect(await eventually { harness.model.state.ledger.first?.phase == failed })
    }

    @Test func engineStillLoadingAfter180SecondsShowsTheEngineRow() async {
        let clock = TestClock()
        let harness = Harness(
            step: .welcome,
            readiness: [ModelRegistry.parakeetUltra.id: .ready(URL(filePath: "/nonexistent"))],
            prepare: { SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: []) }, testClock: clock)
        defer { harness.cleanUp() }
        // The poll asked once and sleeps on the test clock; the row reads loading until the timeout.
        #expect(await eventually { clock.sleepers > 0 })
        #expect(harness.model.state.ledger.first?.phase == .loading)
        clock.advance(by: .seconds(181))
        let failed = LedgerRow.Phase.failed(message: "Parakeet Ultra couldn't start.")
        #expect(await eventually { harness.model.state.ledger.first?.phase == failed })
    }

    /// Static facts read once: the monitor keeps the OS version and signature it was given and re-runs only the
    /// probes on each check (D11). `SystemFacts.read()` has one caller, the app delegate's launch.
    @Test func monitorRerunsOnlyTheProbes() {
        let system = FakeSystem()
        let facts = SystemFacts(
            osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1), signature: .adHoc)
        let monitor = HealthMonitor(probes: system.probes, facts: facts)
        for _ in 0..<5 { monitor.refresh() }
        #expect(system.microphoneReads == 6)
        #expect(monitor.report.osVersion == "27.2.1")
        #expect(monitor.report.regime == .deviceControl)
        #expect(monitor.report.signature == .adHoc)
    }

    // MARK: Microphone proof and devices (D10)

    /// Moves `clock` in `step`s, letting the model's tasks run between moves, until `condition` holds.
    private func run(
        _ clock: TestClock, by step: Duration = .milliseconds(10), until condition: () -> Bool
    ) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            _ = await eventually { clock.sleepers > 0 }
            clock.advance(by: step)
            for _ in 0..<5 { await Task.yield() }
        }
        return condition()
    }

    /// Grant then speak: the grant starts the capture, a level above -40 dBFS for 300 ms stamps "Heard you", and
    /// the step advances `advanceDelay` later.
    @Test func grantThenSpeakStampsHeardYouThenAdvances() async {
        let clock = TestClock()
        let harness = Harness(step: .microphone, configure: { $0.microphone = .notDetermined }, testClock: clock)
        defer { harness.cleanUp() }
        #expect(harness.capture.started == 0)
        harness.system.microphone = .granted
        #expect(await eventually { harness.capture.started == 1 })
        harness.capture.level = -30
        #expect(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(clock.now.offset >= .milliseconds(300))
        #expect(harness.model.state.proofLine == "Heard you")
        #expect(harness.model.state.currentStep == .microphone)
        #expect(await run(clock) { harness.model.state.currentStep == .typing })
        #expect(harness.capture.stops >= 1)
    }

    /// No level above -60 dBFS for 5 s shows the no-sound state; a device change starts the check again.
    @Test func noSoundAfterFiveSecondsThenDeviceChangeRestartsTheCheck() async {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock, meterInterval: .milliseconds(250))
        defer { harness.cleanUp() }
        harness.capture.level = MicrophoneCapture.floor
        #expect(await run(clock, by: .milliseconds(250)) { harness.model.state.microphonePhase == .noSound })
        #expect(clock.now.offset >= .seconds(5))
        #expect(harness.model.state.headline == "Halo can't hear anything yet.")
        #expect(harness.model.state.secondaryButtons == [.openSoundSettings])
        harness.capture.emit(.deviceChanged)
        #expect(await eventually { harness.model.state.microphonePhase == .listening })
        #expect(harness.model.state.currentStep == .microphone)
    }

    /// Turning the Microphone off in System Settings stops the capture; turning it on again restarts it.
    @Test func microphoneRevokeStopsTheCapture() async {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        #expect(harness.capture.started == 1)
        harness.system.microphone = .denied
        #expect(await eventually { harness.capture.stops == 1 })
        #expect(harness.model.state.headline == "Halo can't hear you yet.")
        harness.system.microphone = .granted
        #expect(await eventually { harness.capture.started == 2 })
    }

    /// The input goes away: "Connect a microphone." until a device is connected, then the capture restarts on the
    /// step.
    @Test func noInputDeviceThenReconnectRestartsTheCapture() async {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        harness.system.device = nil
        harness.capture.emit(.noInputDevice)
        #expect(await eventually { harness.model.state.headline == "Connect a microphone." })
        #expect(harness.capture.stops == 1)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.capture.started == 1)
        harness.system.device = InputDevice(name: "AirPods Pro", uid: "AirPodsPro:input", transport: .bluetooth)
        #expect(await eventually { harness.capture.started == 2 })
        #expect(harness.model.state.headline == "Halo can hear you.")
        #expect(harness.model.state.deviceLine == "AirPods Pro")
        #expect(harness.model.state.bluetoothLine != nil)
    }

    /// A lost input on the same default device (a Bluetooth renegotiation) is retried on the next check, although
    /// the health report does not change.
    @Test func noInputDeviceOnTheSameDeviceIsRetried() async {
        let harness = Harness(step: .tryIt)
        defer { harness.cleanUp() }
        #expect(harness.capture.started == 1)
        harness.capture.emit(.noInputDevice)
        #expect(await eventually { harness.capture.started == 2 })
        #expect(harness.model.state.tryPhase != .noInputDevice)
    }

    /// `start()` throws while no input can be opened; the next check after it can retries, without leaving the
    /// step.
    @Test func startThrowingThenRecovering() async {
        let harness = Harness(step: .microphone, captureError: MicrophoneCaptureError.noInputDevice)
        defer { harness.cleanUp() }
        #expect(harness.model.state.headline == "Connect a microphone.")
        #expect(await eventually { harness.capture.startAttempts >= 3 })
        harness.capture.startError = nil
        #expect(await eventually { harness.capture.started == 1 })
        #expect(harness.model.state.headline == "Halo can hear you.")
    }

    /// An engine that does not start on a present device reads as no sound, not as a missing microphone.
    @Test func engineStartFailureIsNotNoDevice() async {
        struct EngineError: Error {}
        let harness = Harness(step: .microphone, captureError: EngineError())
        defer { harness.cleanUp() }
        #expect(harness.model.state.microphonePhase == .noSound)
        #expect(harness.model.state.headline == "Halo can't hear anything yet.")
        harness.capture.startError = nil
        #expect(await eventually { harness.model.state.microphonePhase == .listening })
    }

    // MARK: Try it recovery (D10 "Readiness")

    /// After Download Later, Try it's primary downloads the models; after a failed download, Try Again installs
    /// Parakeet Ultra again.
    @Test func tryItWaitingActionsRecover() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let harness = Harness(step: .tryIt)
        defer { harness.cleanUp() }
        #expect(harness.model.state.tryPhase == .waitingForModel(.notDownloaded))
        #expect(harness.model.state.primaryButton == .downloadModels)
        #expect(harness.model.state.primaryTitle == "Download Models (1.1 GB)")
        harness.model.actions.perform(.downloadModels, asPrimary: true)
        #expect(harness.progress.downloadConsent)
        #expect(await eventually { harness.installer.installed == ModelRegistry.onboarding.map(\.id) })

        harness.installer.readiness[ultra] = .failed(.download(description: "offline"))
        #expect(await eventually { harness.model.state.tryPhase == .waitingForModel(.downloadFailed) })
        #expect(harness.model.state.primaryButton == .tryAgain)
        harness.model.actions.perform(.tryAgain, asPrimary: true)
        #expect(harness.installer.installed.last == ultra)
        #expect(harness.installer.installed.count == ModelRegistry.onboarding.count + 1)
    }
}
