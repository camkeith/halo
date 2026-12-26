import AppKit
import CoreGraphics
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Synchronization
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
    /// throws `startError` while it is set; each successful start after a `stop()` opens a new events stream that
    /// `emit` feeds, like a new capture client.
    @MainActor final class FakeCapture: OnboardingMicrophoneCapture {
        var level = -30.0
        var meterReading = CaptureMeterReading(
            lowDBFS: MicrophoneCapture.floor, highDBFS: MicrophoneCapture.floor, gateOpened: false,
            gateOpen: false, digitalSilence: false)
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

        /// Whether the capture holds a start that no `stop()` ended.
        private var running = false
        private var activeDeviceUID: String?
        private var inputGeneration: UInt64 = 0

        var inputSample: CaptureInputSample? {
            guard running, let activeDeviceUID else { return nil }
            return CaptureInputSample(deviceUID: activeDeviceUID, generation: inputGeneration, level: level)
        }

        func route(to uid: String?) {
            activeDeviceUID = uid
            inputGeneration += 1
        }

        func start() throws {
            startAttempts += 1
            if let startError { throw startError }
            started += 1
            // A start on a running capture keeps its events, as a hub client's does (a Try it press).
            guard !running else { return }
            running = true
            route(to: selected.last ?? nil)
            (events, eventContinuation) = AsyncStream.makeStream(of: MicrophoneCaptureEvent.self)
        }

        func prepare() throws {
            prepares += 1
        }

        func stop() {
            stops += 1
            running = false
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

        func setGateOpenedHook(_ hook: (@Sendable () -> Void)?) {}

        func emit(_ event: MicrophoneCaptureEvent) {
            eventContinuation.yield(event)
        }

        /// Every sample a recording yields.
        var sample: Float = 0

        func beginRecording() -> AsyncStream<[Float]> {
            recordings += 1
            let (stream, continuation) = AsyncStream.makeStream(of: [Float].self)
            for _ in 0..<10 { continuation.yield([Float](repeating: sample, count: MicrophoneCapture.chunkSize)) }
            recording = continuation
            return stream
        }

        func endRecording() {
            recording?.finish()
            recording = nil
        }

        /// The host time the last `finishRecording(through:)` was given, nil until one is called.
        var finishedThrough: UInt64?

        /// A chunk the capture still holds at release: `finishRecording(through:)` delivers it, `endRecording()`
        /// does not.
        var heldChunk: [Float]?

        /// Records the instant, delivers a held chunk, then ends the stream exactly as `endRecording()` does.
        func finishRecording(through hostTime: UInt64) async {
            finishedThrough = hostTime
            if let heldChunk { recording?.yield(heldChunk) }
            endRecording()
        }
    }

    /// Records each install's start and end; with `holdUltra`, Parakeet Ultra's install waits for `releaseUltra`.
    @MainActor @Observable final class FakeInstaller: ModelInstalling, SelfTestInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] = [:]
        /// Bumped when an install ends, as `ResourceCoordinator` does when its install sets `.ready`; tests set the
        /// readiness themselves.
        var installCompletions: [ModelSpec.ID: Int] = [:]
        var installed: [ModelSpec.ID] = []
        var log: [String] = []
        /// A removal reports a file-system failure instead of deleting the model.
        var failRemoval = false
        @ObservationIgnored var holdUltra = false
        @ObservationIgnored private var gate: CheckedContinuation<Void, Never>?
        /// The held install's task starts after `install` returns, so a release can come before it waits.
        @ObservationIgnored private var released = false

        var ultraIsHeld: Bool { gate != nil }

        func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
            installed.append(id)
            log.append("start \(id)")
            guard holdUltra, id == ModelRegistry.parakeetUltra.id else {
                log.append("end \(id)")
                installCompletions[id, default: 0] += 1
                return nil
            }
            return Task {
                if !self.released { await withCheckedContinuation { self.gate = $0 } }
                self.log.append("end \(id)")
                self.installCompletions[id, default: 0] += 1
            }
        }

        func remove(_ id: ModelSpec.ID) async {
            log.append("remove \(id)")
            readiness[id] = failRemoval ? .failed(.fileSystem(description: "disk")) : .missing
        }

        func releaseUltra() {
            released = true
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

        var waitToBegin: (() async -> Void)?
        var onFinish: (() -> Void)?

        private func begin(_ request: SpeechSessionRequest) async -> SpeechEngineID {
            requests.append(request)
            await waitToBegin?()
            return transcript.engine
        }

        private func finish() -> Transcript {
            finished += 1
            clock?.advance(by: latency)
            onFinish?()
            return transcript
        }

        var transcriber: DictationTranscriber {
            DictationTranscriber(
                prewarm: { _, _ in },
                begin: { await self.begin($0) },
                append: { _, _ in await MainActor.run { self.appended += 1 } },
                finish: { _ in await self.finish() },
                cancel: { _ in await MainActor.run { self.cancelled += 1 } })
        }
    }

    /// A key event source that counts `start()` (add-dictation task 11.5); it never creates a tap.
    final class FakeKeySource: KeyEventSource {
        private let count = Mutex(0)
        var starts: Int { count.withLock { $0 } }
        var events: AsyncStream<KeyEvent> { AsyncStream { $0.finish() } }
        func start() throws { count.withLock { $0 += 1 } }
        func stop() {}
        func startKeyTap() {}
        func stopKeyTap() {}
        func currentFlags() -> CGEventFlags { [] }
    }

    /// The global dictation as onboarding sees it (add-dictation D12): a scripted state, target, delivery and
    /// signals, the suspension calls, the 27.3 listener start through a fake key source, and the input devices.
    @MainActor @Observable final class FakeDictation {
        var state = DictationState.idle
        var targetApp: FrontmostApp?
        var delivery = BackgroundDelivery.unknown
        var environment = InputEnvironment(
            defaultInput: OnboardingFixtures.builtIn, devices: [OnboardingFixtures.builtIn], lidClosed: false)
        @ObservationIgnored var suspended: [Bool] = []
        /// Every `suspendShortcuts` call (add-onboarding-shortcuts D4).
        @ObservationIgnored var shortcutsOff: [Bool] = []
        /// Chords another app holds; Halo's own Paste Last and Copy Last read as held while they are on (D7).
        @ObservationIgnored var otherAppHolds: Set<ShortcutAction> = []
        @ObservationIgnored var voiceOver = false
        @ObservationIgnored var hasFnKeyboard: Bool?
        @ObservationIgnored let keySource = FakeKeySource()
        @ObservationIgnored private var continuations: [AsyncStream<DictationSignal>.Continuation] = []

        /// The last suspension the model asked for.
        var isSuspended: Bool { suspended.last ?? false }

        func send(_ signal: DictationSignal) {
            for continuation in continuations { continuation.yield(signal) }
        }

        func dictation(settings: DictationSettings) -> OnboardingDictation {
            OnboardingDictation(
                settings: settings, cleanupSettings: SettingsFixtures.cleanup(), cleaner: .passThrough,
                lowPower: { false },
                source: AnywhereSource(
                    state: { self.state }, targetApp: { self.targetApp }, backgroundDelivery: { self.delivery },
                    signals: {
                        let (stream, continuation) = AsyncStream.makeStream(of: DictationSignal.self)
                        self.continuations.append(continuation)
                        return stream
                    }),
                setSuspended: { self.suspended.append($0) },
                startListener: { try? self.keySource.start() },
                environment: { self.environment },
                suspendShortcuts: { self.shortcutsOff.append($0) },
                shortcutConflicts: {
                    // A probe of a chord Halo still holds is refused like another app's (D7).
                    let held =
                        self.shortcutsOff.last == true ? [] : [ShortcutAction.pasteLastTranscript, .copyLastTranscript]
                    var conflicts: [ShortcutAction: ShortcutConflict] = [:]
                    for action in Set(held).union(self.otherAppHolds) { conflicts[action] = .otherApp }
                    return conflicts
                },
                lookup: {
                    .fixed(menuKeys: OnboardingFixtures.menuKeys, chords: DictationShortcuts.defaultChords)
                },
                voiceOver: { self.voiceOver },
                hasFnKeyboard: { self.hasFnKeyboard })
        }
    }

    /// Records every effect and guide call.
    @MainActor final class Recorder {
        var opened: [SystemSettingsPane] = []
        var guides: [SystemSettingsPane] = []
        var prompts = 0
        var typingResponse = PermissionRequests.TypingRequest.prompted
        var listenRequests = 0
        var microphoneRequests = 0
        var activations = 0
        var allowed = 0
        var closes = 0
        /// Whether Halo is the active app, as the model reads it.
        var active = true
        /// Every Any app panel shown, with its Back to Halo action.
        var panels: [AnywherePanelContent] = []
        var backToHalo: (@MainActor () -> Void)?

        var effects: OnboardingEffects {
            OnboardingEffects(
                openPane: { self.opened.append($0) },
                requestMicrophone: {
                    self.microphoneRequests += 1
                    return false
                },
                promptTyping: {
                    self.prompts += 1
                    return self.typingResponse
                },
                requestListen: { self.listenRequests += 1 },
                activate: { self.activations += 1 }, quitAndReopen: {}, isActive: { self.active },
                openLegal: { _ in })
        }

        var guide: GuidePresenter {
            GuidePresenter(
                show: { pane, _ in self.guides.append(pane) }, markAllowed: { self.allowed += 1 },
                close: { self.closes += 1 },
                showAnywhere: { content, back in
                    self.panels.append(content)
                    self.backToHalo = back
                })
        }
    }

    /// The model's wall clock (inactive time) and the practice notes it opened.
    @MainActor final class World {
        var date = Date(timeIntervalSinceReferenceDate: 0)
        var openedNotes: [URL] = []
    }

    static let macOS27Point3 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)

    /// One model on macOS 26.1 (or `osVersion`) at `step`, in a defaults suite removed by `cleanUp`.
    @MainActor final class Harness {
        let system = FakeSystem()
        let recorder = Recorder()
        let capture = FakeCapture()
        let installer = FakeInstaller()
        let installs: OnboardingInstalls
        let network: ModelEgressSettings
        let speech: FakeSpeech
        let dictation = FakeDictation()
        let suiteName = "OnboardingModelTests.\(UUID().uuidString)"
        let progress: OnboardingProgress
        let settings: DictationSettings
        /// The practice note's folder, removed by `cleanUp`.
        let noteFolder = FileManager.default.temporaryDirectory.appending(path: "OnboardingModelTests-\(UUID())")
        let world = World()
        let monitor: HealthMonitor
        let selfTests: ModelSelfTests
        let model: OnboardingModel

        init(
            step: OnboardingStep, configure: (FakeSystem) -> Void = { _ in }, staleDelay: Duration = .seconds(5),
            readiness: [ModelSpec.ID: ModelReadiness] = [:], holdUltra: Bool = false,
            prepare: @escaping @Sendable () async throws -> SpeechServiceStatus = {
                throw SpeechServiceError.sessionNotFound
            },
            transcript: @escaping @Sendable (SpeechEngineID) -> String = { _ in ModelSelfTestSample.sentence },
            makeSample: @escaping @MainActor () async throws -> [Float] = { [Float](repeating: 0.1, count: 16_000) },
            readStatus: (@Sendable () async throws -> SpeechServiceStatus)? = nil,
            testClock: TestClock? = nil,
            advanceDelay: Duration = .milliseconds(10),
            reportPollInterval: Duration = .milliseconds(10),
            meterInterval: Duration = .milliseconds(10),
            captureError: (any Error)? = nil,
            defaultLanguage: DictationLanguage = .en,
            configureDictation: (FakeDictation, DictationSettings) -> Void = { _, _ in },
            osVersion: OperatingSystemVersion = OperatingSystemVersion(
                majorVersion: 26, minorVersion: 1, patchVersion: 0),
            passed: [ModelSpec.ID] = [], failed: [ModelSpec.ID] = [],
            openAtLogin: Bool = false, termsAccepted: Bool = true
        ) {
            configure(system)
            capture.startError = captureError
            installer.readiness = readiness
            installer.holdUltra = holdUltra
            speech = FakeSpeech(clock: testClock)
            let defaults = UserDefaults(suiteName: suiteName)!
            if step != .welcome && termsAccepted {
                TermsAssent(defaults: defaults).record(in: defaults, at: Date())
            }
            progress = OnboardingProgress(defaults: defaults)
            progress.step = step
            network = ModelEgressSettings(defaults: defaults)
            installs = OnboardingInstalls(installer: installer, egress: network.policy, progress: progress)
            settings = DictationSettings(defaults: defaults, globe: { .doNothing })
            configureDictation(dictation, settings)
            try? FileManager.default.createDirectory(at: noteFolder, withIntermediateDirectories: true)
            monitor = HealthMonitor(
                probes: system.probes,
                facts: SystemFacts(osVersion: osVersion, signature: .certificate),
                pollInterval: reportPollInterval)
            let capture = capture
            let world = world
            let note = PracticeNote(directory: noteFolder) { world.openedNotes.append($0) }
            let pinSettings = self.settings
            // `passed` and `failed` are checks stored by an earlier launch on this OS build, so they run nothing now.
            let store = ModelSelfTestStore(defaults: defaults, osBuild: "25B78", appBuild: "1")
            for id in passed {
                store.save(
                    ModelSelfTestRecord(
                        modelID: id, stamp: store.currentStamp(for: id),
                        outcome: .passed(milliseconds: 70, engine: .ultra)))
            }
            for id in failed {
                store.save(
                    ModelSelfTestRecord(
                        modelID: id, stamp: store.currentStamp(for: id), outcome: .failed(.transcriptMismatch)))
            }
            selfTests = ModelSelfTests(
                installs: installer,
                service: Self.selfTestService(
                    prepare: prepare, readStatus: readStatus ?? prepare, transcript: transcript),
                store: store, quiet: .alwaysOpen(),
                speechPin: { pinSettings.speechPin }, language: { pinSettings.language }, makeSample: makeSample,
                clock: testClock.map { $0 as any Clock<Duration> } ?? ContinuousClock())
            model = OnboardingModel(
                progress: progress, monitor: monitor, effects: recorder.effects, guide: recorder.guide,
                makeCapture: { capture }, installs: installs, selfTests: selfTests, transcriber: speech.transcriber,
                dictation: dictation.dictation(settings: settings), practiceNote: note,
                defaultLanguage: defaultLanguage, appName: "Halo", ownPID: 4242, now: { world.date },
                clock: testClock.map { $0 as any Clock<Duration> } ?? ContinuousClock(),
                advanceDelay: advanceDelay, staleDelay: staleDelay, meterInterval: meterInterval,
                memoryBytes: 16 * HardwareModelTiers.gibibyte, openAtLogin: openAtLogin)
            selfTests.start()
            model.windowDidShow()
        }

        /// The speech service as the checks use it: `prepare` and the status read answer `prepare`; a session
        /// transcribes the check's sentence (or `transcript` when set) and cleanup keeps every word.
        static func selfTestService(
            prepare: @escaping @Sendable () async throws -> SpeechServiceStatus,
            readStatus: @escaping @Sendable () async throws -> SpeechServiceStatus,
            transcript: @escaping @Sendable (SpeechEngineID) -> String = { _ in ModelSelfTestSample.sentence }
        ) -> SelfTestService {
            let engines = Mutex<[UUID: SpeechEngineID]>([:])
            let latest = LatestSpeechStatus()
            return SelfTestService(
                latest: latest, prepare: latest.noting(prepare), status: latest.noting(readStatus),
                begin: { request in
                    let engine = request.preferredEngine ?? .ultra
                    engines.withLock { $0[request.sessionID] = engine }
                    return engine
                },
                append: { _, _ in },
                finish: { id in
                    let engine = engines.withLock { $0[id] } ?? .ultra
                    return Transcript(
                        text: transcript(engine), engine: engine, language: .en, mode: .batch,
                        audioMilliseconds: 1_000, decodeMilliseconds: 40)
                },
                cancel: { _ in },
                cleanup: { _ in
                    CleanupModelReply(
                        text: "This is a quick check that cleanup works on this computer.", failure: nil,
                        modelMilliseconds: 50)
                })
        }

        func cleanUp() {
            model.windowDidClose()
            progress.defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: noteFolder)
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

    @Test func cancelledTypingChooserMakesNoRequestOrSettingsVisit() {
        let harness = Harness(step: .typing, osVersion: Self.macOS27Point3)
        defer { harness.cleanUp() }
        harness.recorder.typingResponse = .cancelled
        harness.model.actions.primary()
        #expect(harness.model.state.currentStep == .typing)
        #expect(harness.model.state.guideLines.isEmpty)
        #expect(harness.model.state.inlineButton == nil)
        #expect(harness.recorder.opened.isEmpty)
        #expect(harness.recorder.guides.isEmpty)
        harness.model.actions.notNow()
        #expect(harness.progress.skipped.contains(.typing))
    }

    @Test func selectedTypingAppLeavesTheNativePromptVisible() async {
        let harness = Harness(step: .typing, osVersion: Self.macOS27Point3)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(harness.recorder.prompts == 1)
        #expect(harness.recorder.opened.isEmpty)
        #expect(harness.recorder.guides.isEmpty)
        #expect(harness.model.state.inlineButton == .openSystemSettings)
        harness.model.actions.perform(.openSystemSettings, asPrimary: false)
        #expect(harness.recorder.opened == [.typing])
        #expect(harness.recorder.prompts == 1)
        harness.system.trusted = true
        harness.system.allApps = false
        harness.monitor.refresh()
        #expect(await eventually { harness.model.state.currentStep == .tryIt })
    }

    @Test func existingChosenAppsGrantContinuesWithoutARequest() {
        let harness = Harness(
            step: .typing,
            configure: {
                $0.trusted = true
                $0.allApps = false
            }, osVersion: Self.macOS27Point3)
        defer { harness.cleanUp() }
        #expect(harness.model.state.permission == .chosenAppsOnly)
        harness.model.actions.primary()
        #expect(harness.model.state.currentStep == .tryIt)
        #expect(harness.recorder.opened.isEmpty)
        #expect(harness.recorder.guides.isEmpty)
        #expect(harness.recorder.prompts == 0)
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

    @Test(arguments: [OnboardingStep.microphone, .tryIt, .anywhere])
    func oneRequestWhileWaitingForMacOS(_ step: OnboardingStep) async {
        let harness = Harness(
            step: step,
            configure: {
                $0.listen = true
                $0.microphone = .notDetermined
            })
        defer { harness.cleanUp() }
        #expect(harness.model.state.primaryButton == .allowMicrophone)
        harness.model.actions.primary()
        #expect(harness.model.state.primaryButton == .waitingForMacOS)
        #expect(harness.model.state.permissionValue == "Waiting for macOS")
        #expect(!harness.model.state.primaryEnabled)
        harness.model.actions.primary()
        #expect(await eventually { harness.model.state.primaryButton == .allowMicrophone })
        #expect(harness.recorder.microphoneRequests == 1)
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
        #expect(harness.model.state.numberedSteps == [.microphone, .typing, .hotkey, .tryIt, .shortcuts, .anywhere])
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

    /// add-meeting-capture D17: meeting audio is not part of first run, so neither the ledger nor the download choice
    /// names a meeting model, even when one is toggled by id.
    @Test func ledgerAndChoiceLeaveOutTheMeetingModels() {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        let meetingIDs = Set(ModelRegistry.meetings.map(\.id))
        #expect(meetingIDs == ["silero-vad-coreml", "localvqe-coreml", "speaker-diarization-coreml"])
        let ledger = harness.model.state.ledger.map(\.id)
        // First run also leaves out the models only Settings offers (add-personalization D6, add-context-retrieval D8).
        let settingsOnly = [ModelRegistry.parakeetCtc110m.id, ModelRegistry.qwen3Embedding.id]
        #expect(ledger == ModelRegistry.all.map(\.id).filter { !settingsOnly.contains($0) })
        #expect(meetingIDs.isDisjoint(with: ledger))
        let choice = DownloadChoice(progress: harness.progress, memoryBytes: 64 * HardwareModelTiers.gibibyte)
        #expect(meetingIDs.isDisjoint(with: choice.recommended))
        #expect(meetingIDs.isDisjoint(with: choice.installOrder))
        choice.toggle(ModelRegistry.sileroVad.id)
        #expect(meetingIDs.isDisjoint(with: choice.installOrder))
        #expect(meetingIDs.isDisjoint(with: harness.progress.downloadSelection ?? []))
    }

    /// The held install's task starts after `install` returns, so a release can arrive before it waits.
    @Test func releasingUltraBeforeItsInstallWaitsStillEndsIt() async {
        let installer = FakeInstaller()
        installer.holdUltra = true
        let ultra = ModelRegistry.parakeetUltra.id
        _ = installer.install(ultra)
        installer.releaseUltra()
        #expect(await eventually { installer.log == ["start \(ultra)", "end \(ultra)"] })
    }

    @Test(arguments: [OnboardingStep.microphone, .tryIt])
    func resumedSetupWaitsForTermsBeforeOpeningTheMicrophone(_ step: OnboardingStep) async {
        let harness = Harness(step: step, termsAccepted: false)
        defer { harness.cleanUp() }
        #expect(harness.capture.startAttempts == 0)
        let defaults = harness.progress.defaults
        defaults.set("2025-01-01", forKey: TermsAssent.versionKey)
        defaults.set(Date(), forKey: TermsAssent.acceptedAtKey)
        let checks = harness.system.microphoneReads
        #expect(await eventually { harness.system.microphoneReads >= checks + 2 })
        #expect(harness.capture.startAttempts == 0)

        TermsAssent(defaults: defaults).record(in: defaults, at: Date())
        harness.model.termsAcceptanceChanged()
        #expect(harness.capture.started == 1)
        harness.model.termsAcceptanceChanged()
        #expect(harness.capture.started == 1)
        #expect(harness.capture.recordings == 0)
    }

    @Test func acceptingTermsRespectsTheCurrentWindowAndMicrophonePermission() {
        let harness = Harness(step: .tryIt, termsAccepted: false)
        defer { harness.cleanUp() }
        harness.model.windowDidClose()
        let defaults = harness.progress.defaults
        TermsAssent(defaults: defaults).record(in: defaults, at: Date())
        harness.model.termsAcceptanceChanged()
        #expect(harness.capture.startAttempts == 0)
        harness.system.microphone = .denied
        harness.model.windowDidShow()
        harness.model.termsAcceptanceChanged()
        #expect(harness.capture.startAttempts == 0)
    }

    /// Either button on Welcome is the agreement to the Terms, so each one writes the record, and nothing before it does
    /// (update-legal-terms 6.1).
    @Test(arguments: [true, false]) func eitherWelcomeButtonRecordsTheTerms(getStarted: Bool) throws {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        let defaults = harness.progress.defaults
        var told = 0
        harness.model.onTermsAccepted = { told += 1 }
        #expect(TermsAssent(defaults: defaults).needsAcceptance)
        let before = Date()
        if getStarted { harness.model.actions.primary() } else { harness.model.actions.secondary() }
        let assent = TermsAssent(defaults: defaults)
        #expect(assent.version == TermsAssent.currentVersion)
        #expect(try #require(assent.acceptedAt) >= before)
        #expect(told == 1)
    }

    @Test func getStartedInstallsUltraThenS1Mini() async {
        let harness = Harness(step: .welcome, holdUltra: true)
        defer { harness.cleanUp() }
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        harness.model.actions.primary()
        #expect(harness.progress.downloadConsent)
        #expect(
            await eventually { harness.installer.ultraIsHeld && harness.installer.log == ["start \(ultra)"] })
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
        #expect(phases == DownloadChoice.firstRunModels.map { .notDownloaded(totalBytes: $0.totalBytes) })
        #expect(harness.model.state.recommendationLine == "Recommended for this Mac.")
        // The ledger's Download stores consent and starts the same sequence.
        harness.model.actions.downloadModels()
        #expect(harness.progress.downloadConsent)
        #expect(await eventually { harness.installer.installed == ModelRegistry.onboarding.map(\.id) })
    }

    /// add-personalization D6: first run never offers the word boosting model; Settings › Models still lists it.
    @Test func theLedgerHasNoWordBoostingRow() {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        let boosting = ModelRegistry.parakeetCtc110m.id
        #expect(!harness.model.state.ledger.contains { $0.id == boosting })
        #expect(harness.model.state.ledger.map(\.id) == DownloadChoice.firstRunModels.map(\.id))
        #expect(!DownloadChoice.firstRunModels.contains { $0.id == boosting })
        let choice = DownloadChoice(progress: harness.progress, memoryBytes: 64 * HardwareModelTiers.gibibyte)
        #expect(!choice.recommended.contains(boosting))
        #expect(!choice.installOrder.contains(boosting))
    }

    /// The ledger's Download fetches only the first-run models it shows, even with a word boosting check saved
    /// from Settings › Models; Settings' Download passes its whole checked selection (review of #184).
    @Test func theLedgerDownloadLeavesOutAWordBoostingCheck() async {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        let boosting = ModelRegistry.parakeetCtc110m.id
        harness.model.actions.toggleModel(boosting)
        #expect(harness.progress.downloadSelection?.contains(boosting) == true)
        harness.model.actions.downloadModels()
        #expect(await eventually { harness.installer.installed == ModelRegistry.onboarding.map(\.id) })
        for _ in 0..<20 { await Task.yield() }
        #expect(!harness.installer.installed.contains(boosting))

        harness.model.downloadModels([boosting])
        #expect(await eventually { harness.installer.installed.contains(boosting) })
    }

    @Test func anUncheckedModelIsLeftOutAndTheLineHides() async {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        let ultra = ModelRegistry.parakeetUltra.id
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        #expect(harness.model.state.ledger.first { $0.id == ultra }?.checked == true)
        #expect(harness.model.state.ledger.first { $0.id == cleanup }?.checked == true)
        #expect(harness.model.state.recommendationLine == "Recommended for this Mac.")
        harness.model.actions.toggleModel(cleanup)
        #expect(harness.model.state.recommendationLine == nil)
        #expect(harness.model.state.ledgerDownloadTitle == nil)
        harness.model.actions.downloadModels()
        #expect(!harness.progress.downloadConsent)
        harness.model.actions.primary()
        #expect(await eventually { harness.installer.installed == [ultra] })
        #expect(!harness.installer.installed.contains(cleanup))
        #expect(harness.progress.downloadSelection == [ultra])
        let again = DownloadChoice(progress: harness.progress, memoryBytes: 16 * HardwareModelTiers.gibibyte)
        #expect(again.installOrder == [ultra])
    }

    /// A confirmed removal deletes that model and shows it as not downloaded, including after consent, and leaves
    /// the other row alone. Asking to download again installs the removed model.
    @Test func confirmedRemovalReturnsTheRowToNotDownloaded() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        let harness = Harness(
            step: .microphone,
            readiness: [
                ultra: .ready(URL(filePath: "/models/ultra")),
                s1: .ready(URL(filePath: "/models/s1")),
            ],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [], cleanup: .ready) })
        defer { harness.cleanUp() }
        harness.model.actions.downloadModels()
        let ultraReady = LedgerRow.Phase.ready(hallmark: LedgerRow.hallmark(for: ModelRegistry.parakeetUltra))
        let s1Ready = LedgerRow.Phase.ready(hallmark: LedgerRow.hallmark(for: ModelRegistry.s1MiniQ4KM))
        #expect(await eventually { harness.model.state.ledger.first?.phase == ultraReady })
        #expect(await eventually { harness.installer.installed.contains(ultra) })
        harness.model.actions.removeModel(ultra)
        let notDownloaded = LedgerRow.Phase.notDownloaded(totalBytes: ModelRegistry.parakeetUltra.totalBytes)
        #expect(await eventually { harness.model.state.ledger.first?.phase == notDownloaded })
        #expect(await eventually { harness.installer.log.contains("remove \(ultra)") })
        // Download Models above also asked the fake to install S1-mini, and the fake counts that as a finished
        // install, so that row may still be on its check here.
        #expect(await eventually { harness.model.state.ledger.first { $0.id == s1 }?.phase == s1Ready })
        let before = harness.installer.installed.filter { $0 == ultra }.count
        harness.model.actions.downloadModels()
        #expect(await eventually { harness.installer.installed.filter { $0 == ultra }.count > before })
    }

    /// Removing a model the sequence has not reached keeps that install from starting.
    @Test func removalSkipsTheModelInTheRunningSequence() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        let harness = Harness(step: .welcome, holdUltra: true)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(
            await eventually { harness.installer.ultraIsHeld && harness.installer.log == ["start \(ultra)"] })
        harness.model.actions.removeModel(s1)
        harness.installer.releaseUltra()
        #expect(await eventually { harness.installer.log.contains("end \(ultra)") })
        for _ in 0..<30 { await Task.yield() }
        #expect(!harness.installer.installed.contains(s1))
        let notDownloaded = LedgerRow.Phase.notDownloaded(totalBytes: ModelRegistry.s1MiniQ4KM.totalBytes)
        #expect(harness.model.state.ledger.first { $0.id == s1 }?.phase == notDownloaded)
    }

    /// A removal is stored with consent still on. The resume that follows `refresh()` leaves that model out, and
    /// so does the next launch. Download Models asks for it again, after the install already running.
    @Test func removalStaysOutUntilDownloadModels() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        let harness = Harness(
            step: .microphone,
            readiness: [ultra: .ready(URL(filePath: "/models/ultra"))])
        defer { harness.cleanUp() }
        harness.progress.downloadConsent = true
        harness.model.actions.removeModel(ultra)
        let notDownloaded = LedgerRow.Phase.notDownloaded(totalBytes: ModelRegistry.parakeetUltra.totalBytes)
        #expect(harness.model.state.ledger.first?.phase == notDownloaded)
        #expect(harness.progress.downloadConsent)
        #expect(harness.progress.removedModels == Set([ultra]))

        harness.installs.start()
        #expect(await eventually { harness.installer.installed.contains(s1) })
        #expect(!harness.installer.installed.contains(ultra))

        let resumed = OnboardingInstalls(
            installer: harness.installer, egress: ModelEgressSettings(defaults: harness.progress.defaults).policy,
            progress: harness.progress)
        resumed.start()
        for _ in 0..<30 { await Task.yield() }
        #expect(!harness.installer.installed.contains(ultra))

        let before = harness.installer.installed.filter { $0 == ultra }.count
        harness.model.actions.downloadModels()
        #expect(harness.progress.removedModels.isEmpty)
        #expect(await eventually { harness.installer.installed.filter { $0 == ultra }.count > before })
    }

    /// QA MODELS-3: Settings' Remove and Delete Downloaded Models delete the files and keep the models out of the
    /// next launch's resume, which saved consent would otherwise start again; Download asks for them again.
    @Test func aSettingsRemovalStaysOutOfTheNextLaunch() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        harness.progress.downloadConsent = true
        harness.installs.remove([ultra, s1])
        #expect(harness.progress.removedModels == [ultra, s1])
        #expect(await eventually { harness.installer.log.suffix(2) == ["remove \(ultra)", "remove \(s1)"] })

        let launch = OnboardingInstalls(
            installer: harness.installer, egress: ModelEgressSettings(defaults: harness.progress.defaults).policy,
            progress: harness.progress)
        launch.start([ultra, s1])
        for _ in 0..<30 { await Task.yield() }
        #expect(harness.installer.installed.isEmpty)

        #expect(launch.download([ultra]))
        #expect(await eventually { harness.installer.installed == [ultra] })
        #expect(harness.progress.removedModels == [s1])
    }

    /// QA MODELS-7: a word boosting check made in Settings › Models is still checked at the next launch, and a
    /// launch never downloads it on its own.
    @Test func aWordBoostingCheckSurvivesARelaunchButDoesNotResume() {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        let boosting = ModelRegistry.parakeetCtc110m.id
        let choice = DownloadChoice(progress: harness.progress, memoryBytes: 16 * HardwareModelTiers.gibibyte)
        #expect(!choice.contains(boosting))
        choice.toggle(boosting)
        let again = DownloadChoice(progress: harness.progress, memoryBytes: 16 * HardwareModelTiers.gibibyte)
        #expect(again.contains(boosting))
        #expect(again.installOrder.contains(boosting))
        #expect(!again.firstRunOrder.contains(boosting))
        #expect(again.firstRunOrder.contains(ModelRegistry.parakeetUltra.id))
    }

    /// Download Models while a sequence is installing one model does not start the removed model beside it.
    @Test func downloadWhileASequenceRunsStaysInOrder() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let s1 = ModelRegistry.s1MiniQ4KM.id
        let harness = Harness(step: .welcome, holdUltra: true)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(
            await eventually { harness.installer.ultraIsHeld && harness.installer.log == ["start \(ultra)"] })
        harness.model.actions.removeModel(s1)
        harness.model.actions.downloadModels()
        for _ in 0..<30 { await Task.yield() }
        #expect(!harness.installer.log.contains("start \(s1)"))
        harness.installer.releaseUltra()
        #expect(await eventually { harness.installer.log.contains("start \(s1)") })
        let ended = harness.installer.log.firstIndex(of: "end \(ultra)")
        let started = harness.installer.log.firstIndex(of: "start \(s1)")
        #expect(ended != nil && started != nil && ended! < started!)
    }

    @Test func offlineLedgerExplainsWhyDownloadsAreUnavailable() {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }

        #expect(harness.model.state.ledgerDownloadEnabled)
        #expect(harness.model.state.modelDownloadNotice == nil)

        harness.network.setOffline(true)
        #expect(!harness.model.state.ledgerDownloadEnabled)
        #expect(harness.model.state.modelDownloadNotice == ModelDownloadCopy.offlineLine)

        harness.network.setOffline(false)
        #expect(harness.model.state.ledgerDownloadEnabled)
        #expect(harness.model.state.modelDownloadNotice == nil)
    }

    @Test func offlineLedgerRetryDoesNotRestoreARemovedModel() async throws {
        let ultra = ModelRegistry.parakeetUltra.id
        let harness = Harness(step: .welcome, readiness: [ultra: .ready(URL(filePath: "/models/ultra"))])
        defer { harness.cleanUp() }
        harness.progress.downloadConsent = true
        harness.progress.downloadSelection = [ultra]
        // Startup has already finished, so a later Offline toggle cannot mask a lost mark by pausing startup.
        harness.installs.start([])
        harness.installer.failRemoval = true
        harness.model.actions.removeModel(ultra)
        let failed = LedgerRow.Phase.failed(message: "Couldn't save the model.")
        try #require(await eventually { harness.model.state.ledger.first { $0.id == ultra }?.phase == failed })

        harness.network.setOffline(true)
        harness.model.actions.retryModel(ultra)
        #expect(harness.progress.removedModels == [ultra])
        #expect(harness.installer.installed.isEmpty)

        harness.network.setOffline(false)
        let defaults = try #require(UserDefaults(suiteName: harness.suiteName))
        let progress = OnboardingProgress(defaults: defaults)
        let network = ModelEgressSettings(defaults: defaults)
        let installer = FakeInstaller()
        let installs = OnboardingInstalls(installer: installer, egress: network.policy, progress: progress)
        let choice = DownloadChoice(progress: progress, memoryBytes: 16 * HardwareModelTiers.gibibyte)
        #expect(progress.removedModels == [ultra])
        #expect(progress.downloadConsent)
        #expect(!network.isOffline)
        try #require(LaunchRoute.decide(progress: progress).resumeInstalls)
        #expect(choice.installOrder == [ultra])
        installs.start(choice.installOrder)
        for _ in 0..<30 { await Task.yield() }
        #expect(installer.installed.isEmpty)
        #expect(harness.installer.installed.isEmpty)

        // A ready copy after the failed removal stays withheld until an admitted retry.
        harness.installer.readiness[ultra] = .ready(URL(filePath: "/models/ultra"))
        #expect(
            harness.model.state.ledger.first { $0.id == ultra }?.phase
                == .notDownloaded(totalBytes: ModelRegistry.parakeetUltra.totalBytes))
        harness.installer.readiness[ultra] = .failed(.fileSystem(description: "disk"))
        harness.model.actions.retryModel(ultra)
        try #require(await eventually { harness.installer.installed.contains(ultra) })
        #expect(harness.installer.installed == [ultra])
        #expect(!progress.removedModels.contains(ultra))
    }

    /// Removing Parakeet Ultra leaves the ready row alone until the files are gone, and a failed removal's Try
    /// Again checks the model again once the reinstall is ready (add-model-self-test D6).
    @Test func removingUltraDoesNotStickOnLoading() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let url = URL(filePath: "/models/ultra")
        let prepares = Mutex(0)
        let harness = Harness(
            step: .microphone,
            readiness: [ultra: .ready(url)],
            prepare: {
                prepares.withLock { $0 += 1 }
                return SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [])
            })
        defer { harness.cleanUp() }
        let ready = LedgerRow.Phase.ready(hallmark: LedgerRow.hallmark(for: ModelRegistry.parakeetUltra))
        #expect(await eventually { harness.model.state.ledger.first?.phase == ready })
        let baseline = prepares.withLock { $0 }
        #expect(baseline > 0)

        harness.model.actions.removeModel(ultra)
        let notDownloaded = LedgerRow.Phase.notDownloaded(totalBytes: ModelRegistry.parakeetUltra.totalBytes)
        #expect(harness.model.state.ledger.first?.phase == notDownloaded)
        #expect(await eventually { harness.installer.readiness[ultra] == .missing })

        harness.model.actions.downloadModels()
        harness.installer.readiness[ultra] = .ready(url)
        #expect(await eventually { prepares.withLock { $0 } > baseline })

        harness.installer.failRemoval = true
        harness.installer.readiness[ultra] = .ready(url)
        #expect(await eventually { harness.model.state.ledger.first?.phase == ready })
        harness.model.actions.removeModel(ultra)
        #expect(harness.model.state.ledger.first?.phase == notDownloaded)
        let failed = LedgerRow.Phase.failed(message: "Couldn't save the model.")
        #expect(await eventually { harness.model.state.ledger.first?.phase == failed })
        let afterFailure = prepares.withLock { $0 }
        harness.model.actions.retryModel(ultra)
        #expect(!harness.progress.removedModels.contains(ultra))
        harness.installer.readiness[ultra] = .ready(url)
        #expect(await eventually { prepares.withLock { $0 } > afterFailure })
    }

    @Test func engineFailureShowsTheEngineRow() async {
        let harness = Harness(
            step: .welcome,
            readiness: [ModelRegistry.parakeetUltra.id: .ready(URL(filePath: "/nonexistent"))],
            prepare: { SpeechServiceStatus(engines: [.ultra: .failed(description: "x")], appleLanguages: []) })
        defer { harness.cleanUp() }
        let failed = LedgerRow.Phase.checkFailed(
            message: "Parakeet Ultra couldn't start on this Mac.", fallbackTitle: nil, fallbackChecking: nil)
        #expect(await eventually { harness.model.state.ledger.first?.phase == failed })
    }

    /// Like the service, `prepare` marks a failed engine loading again: the poll reads the running load's status
    /// instead, so a failure shows at the next poll and the load is not restarted. Check Again asks for one new load
    /// (issue #189).
    @Test func aFailedEngineLoadIsNotRestartedByThePoll() async {
        let clock = TestClock()
        let prepares = Mutex(0)
        let engine = Mutex(SpeechEngineState.notInstalled)
        let status: @Sendable () -> SpeechServiceStatus = {
            SpeechServiceStatus(engines: [.ultra: engine.withLock { $0 }], appleLanguages: [])
        }
        let harness = Harness(
            step: .welcome,
            readiness: [ModelRegistry.parakeetUltra.id: .ready(URL(filePath: "/nonexistent"))],
            prepare: {
                prepares.withLock { $0 += 1 }
                engine.withLock { $0 = .loading }
                return status()
            }, readStatus: { status() }, testClock: clock)
        defer { harness.cleanUp() }
        #expect(await eventually { clock.sleepers > 0 })
        guard case .checking? = harness.model.state.ledger.first?.phase else {
            Issue.record("Ultra's row is not checking while it loads")
            return
        }
        let asked = prepares.withLock { $0 }

        engine.withLock { $0 = .failed(description: "x") }
        clock.advance(by: .seconds(1))
        #expect(
            await eventually { harness.selfTests.checks[ModelRegistry.parakeetUltra.id] == .failed(.loadFailed) })
        guard case .checkFailed? = harness.model.state.ledger.first?.phase else {
            Issue.record("Ultra's row does not show the failed load")
            return
        }
        #expect(prepares.withLock { $0 } == asked)

        harness.model.actions.checkModelAgain(ModelRegistry.parakeetUltra.id)
        #expect(await eventually { prepares.withLock { $0 } == asked + 1 })
        #expect(harness.selfTests.checks[ModelRegistry.parakeetUltra.id]?.isFailed == false)
    }

    @Test func engineStillLoadingAfter180SecondsShowsTheEngineRow() async {
        let clock = TestClock()
        let harness = Harness(
            step: .welcome,
            readiness: [ModelRegistry.parakeetUltra.id: .ready(URL(filePath: "/nonexistent"))],
            prepare: { SpeechServiceStatus(engines: [.ultra: .loading], appleLanguages: []) }, testClock: clock)
        defer { harness.cleanUp() }
        // The poll asked once and sleeps on the test clock; the row reads checking (the service loads Ultra, the
        // first model in its load order) until the timeout.
        #expect(await eventually { clock.sleepers > 0 })
        #expect(
            await eventually {
                if case .checking? = harness.model.state.ledger.first?.phase { return true }
                return false
            })
        clock.advance(by: .seconds(181))
        let failed = LedgerRow.Phase.checkFailed(
            message: "Parakeet Ultra couldn't start on this Mac.", fallbackTitle: nil, fallbackChecking: nil)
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

    // MARK: Level verdict (onboarding-live-mark D6)

    private static let tooQuiet = "Too quiet. Move closer or speak up."
    private static let tooLoud = "Too loud. Move back a little."

    /// The status row follows the capture: nothing at -80 dBFS, too quiet at -45, good at -24, and too quiet after
    /// 4 s of a quiet microphone at -55.
    @Test func levelLineFollowsTheCapture() async {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock)
        defer { harness.cleanUp() }
        harness.capture.level = -80
        #expect(await run(clock) { clock.now.offset >= .seconds(1) })
        #expect(harness.model.state.microphoneStatus == nil)
        harness.capture.level = -45
        #expect(await run(clock) { harness.model.state.microphoneStatus?.text == Self.tooQuiet })
        harness.capture.level = -24
        #expect(await run(clock) { harness.model.state.microphoneStatus?.text == "Sounds good." })
        #expect(harness.model.state.microphonePhase == .listening)

        let quietClock = TestClock()
        let quiet = Harness(step: .microphone, testClock: quietClock)
        defer { quiet.cleanUp() }
        quiet.capture.level = -55
        #expect(await run(quietClock) { quietClock.now.offset >= .seconds(2) })
        #expect(quiet.model.state.microphoneStatus == nil)
        #expect(await run(quietClock) { quiet.model.state.microphoneStatus?.text == Self.tooQuiet })
        #expect(quietClock.now.offset >= .seconds(3))
        #expect(quietClock.now.offset <= .seconds(4))
    }

    /// A -8 dBFS capture reaches "Heard you" but the row says Too loud and the step waits; Continue still advances.
    @Test func tooLoudHoldsTheAdvance() async {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock)
        defer { harness.cleanUp() }
        harness.capture.level = -8
        #expect(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(harness.model.state.microphoneStatus?.text == Self.tooLoud)
        #expect(harness.model.state.microphoneStatus?.glyph == .attention)
        let heardAt = clock.now.offset
        #expect(await run(clock) { clock.now.offset >= heardAt + .seconds(2) })
        #expect(harness.model.state.currentStep == .microphone)
        harness.model.actions.primary()
        #expect(harness.model.state.currentStep == .typing)
    }

    /// The same start, then a good level: the verdict leaves too loud once the loud samples are a second old, and
    /// the step advances once `advanceDelay` later.
    @Test func tooLoudReleasesTheAdvance() async throws {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock, advanceDelay: .milliseconds(600))
        defer { harness.cleanUp() }
        harness.capture.level = -8
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        harness.capture.level = -24
        let releasedAt = clock.now.offset
        try #require(await run(clock) { harness.model.state.levelVerdict == .good })
        #expect(clock.now.offset >= releasedAt + .seconds(1))
        try await expectAdvanceAfterLoudHold(harness, clock: clock)
    }

    /// A good level keeps the existing path: "Heard you", then the step advances.
    @Test func goodLevelStillAdvances() async {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock)
        defer { harness.cleanUp() }
        harness.capture.level = -24
        #expect(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(harness.model.state.microphoneStatus?.text == "Heard you")
        #expect(await run(clock) { harness.model.state.currentStep == .typing })
    }

    /// Changing devices during a loud hold clears the verdict and hides the success row and announcement.
    /// The step stays open until the new device is heard at a level that is not too loud.
    @Test func verdictResetsOnDeviceChangeAfterHeard() async throws {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock, advanceDelay: .milliseconds(600))
        defer { harness.cleanUp() }
        harness.capture.level = -8
        #expect(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(harness.model.state.levelVerdict == .tooLoud)
        harness.capture.level = -80
        harness.capture.emit(.deviceChanged)
        #expect(await eventually { harness.model.state.levelVerdict == nil })
        #expect(harness.model.state.microphonePhase == .listening)
        #expect(harness.model.state.microphoneStatus == nil)
        #expect(harness.model.state.announcement == harness.model.state.headline)
        let changedAt = clock.now.offset
        #expect(await run(clock) { clock.now.offset >= changedAt + .seconds(2) })
        #expect(harness.model.state.currentStep == .microphone)
        harness.capture.level = -24
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(harness.model.state.levelVerdict == .good)
        #expect(harness.model.state.microphoneStatus?.text == "Heard you")
        #expect(harness.model.state.announcement == "Heard you")
        try await expectAdvanceAfterLoudHold(harness, clock: clock)
    }

    @Test func captureRestartClearsTheLoudHoldWithoutADeviceEvent() async throws {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock, advanceDelay: .milliseconds(600))
        defer { harness.cleanUp() }
        harness.capture.level = -8
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(harness.model.state.levelVerdict == .tooLoud)

        let device = try #require(harness.capture.inputSample?.deviceUID)
        harness.capture.level = MicrophoneCapture.floor
        harness.capture.route(to: device)
        try #require(await run(clock) { harness.model.state.microphonePhase == .listening })
        #expect(harness.model.state.microphoneStatus == nil)
        #expect(harness.model.state.levelVerdict == nil)
        #expect(harness.model.state.currentStep == .microphone)

        harness.capture.level = -24
        try #require(await run(clock) { harness.model.state.microphoneStatus?.text == "Heard you" })
        try await expectAdvanceAfterLoudHold(harness, clock: clock)
    }

    @Test func quietReplacementMicrophoneMustBeHeardBeforeAdvancing() async throws {
        let clock = TestClock()
        let harness = Harness(step: .microphone, testClock: clock, advanceDelay: .milliseconds(600))
        defer { harness.cleanUp() }
        harness.capture.level = -8
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(harness.model.state.microphoneStatus?.text == Self.tooLoud)

        harness.capture.level = -55
        harness.capture.emit(.deviceChanged)
        try #require(await eventually { harness.model.state.levelVerdict == nil })
        let changedAt = clock.now.offset
        var showedHeard = false
        var announcedHeard = false
        try #require(
            await run(clock) {
                let state = harness.model.state
                showedHeard = showedHeard || state.microphoneStatus?.text == "Heard you"
                announcedHeard = announcedHeard || state.announcement == "Heard you"
                return clock.now.offset >= changedAt + .seconds(4) || state.currentStep != .microphone
            })
        #expect(harness.model.state.microphoneStatus?.text == Self.tooQuiet)
        #expect(!showedHeard)
        #expect(!announcedHeard)
        try #require(harness.model.state.currentStep == .microphone)

        harness.capture.level = -24
        try #require(await run(clock) { harness.model.state.microphoneStatus?.text == "Heard you" })
        #expect(harness.model.state.announcement == "Heard you")
        try await expectAdvanceAfterLoudHold(harness, clock: clock)
    }

    private func expectAdvanceAfterLoudHold(_ harness: Harness, clock: TestClock) async throws {
        // Wait without moving the clock so the meter and the single advance task both register their sleeps.
        try #require(await eventually { clock.sleepers == 2 })
        clock.advance(by: .milliseconds(599))
        try #require(await eventually { clock.sleepers == 2 || harness.model.state.currentStep != .microphone })
        #expect(harness.model.state.currentStep == .microphone)
        clock.advance(by: .milliseconds(1))
        #expect(await eventually { harness.model.state.currentStep == .typing })
    }

    enum MicrophoneChange: CaseIterable {
        case defaultInput, picker, disconnected, permissionRevoked
    }

    @Test(arguments: MicrophoneChange.allCases)
    func inputChangesInvalidatePendingMicrophoneProof(change: MicrophoneChange) async throws {
        let clock = TestClock()
        let harness = Harness(
            step: .microphone, testClock: clock,
            configureDictation: { dictation, _ in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.builtIn, devices: [Self.builtIn, Self.shure], lidClosed: false)
            })
        defer { harness.cleanUp() }
        harness.capture.level = -30
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        try #require(await eventually { clock.sleepers >= 2 })
        harness.capture.level = MicrophoneCapture.floor

        switch change {
        case .defaultInput:
            harness.capture.emit(.deviceChanged)
            #expect(await eventually { harness.model.state.microphonePhase == .listening })
        case .picker:
            harness.model.actions.setMicrophone(Self.shure.uid)
            #expect(harness.capture.selected.last == Self.shure.uid)
        case .disconnected:
            harness.system.device = nil
            harness.capture.emit(.noInputDevice)
            #expect(
                await eventually {
                    harness.capture.stops == 1 && harness.model.state.microphonePhase == .noDevice
                })
        case .permissionRevoked:
            harness.system.microphone = .denied
            #expect(await eventually { harness.capture.stops == 1 })
        }

        clock.advance(by: .seconds(1))
        for _ in 0..<10 { await Task.yield() }
        try #require(harness.model.state.currentStep == .microphone)

        if change == .disconnected {
            harness.system.device = Self.shure
            try #require(await eventually { harness.capture.started == 2 })
        } else if change == .permissionRevoked {
            harness.system.microphone = .granted
            try #require(await eventually { harness.capture.started == 2 })
        }
        #expect(harness.model.state.proofLine != "Heard you")
        harness.capture.level = -30
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        #expect(await run(clock) { harness.model.state.currentStep == .typing })
    }

    @Test(arguments: ["permission", "default input", "unrelated default input", "same input restart"])
    func microphoneAdvanceRechecksInputBeforeTheNextPoll(change: String) async throws {
        let clock = TestClock()
        let manualSelection = change == "unrelated default input"
        let harness = Harness(
            step: .microphone, testClock: clock, reportPollInterval: .seconds(60),
            configureDictation: { dictation, settings in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.builtIn, devices: [Self.builtIn, Self.shure], lidClosed: false)
                if manualSelection { settings.microphone = .device(uid: Self.builtIn.uid) }
            })
        defer { harness.cleanUp() }
        harness.capture.level = -30
        try #require(await run(clock) { harness.model.state.microphonePhase == .heard })
        try #require(await eventually { clock.sleepers >= 2 })
        harness.capture.level = MicrophoneCapture.floor

        if change == "permission" {
            harness.system.microphone = .denied
            #expect(harness.monitor.report.microphone == .granted)
        } else if change == "same input restart" {
            harness.capture.route(to: Self.builtIn.uid)
        } else {
            harness.system.device = Self.shure
            harness.dictation.environment = InputEnvironment(
                defaultInput: Self.shure, devices: [Self.builtIn, Self.shure], lidClosed: false)
        }

        clock.advance(by: .seconds(1))
        if manualSelection {
            try #require(await eventually { harness.capture.stops >= 1 })
            #expect(harness.model.state.currentStep == .typing)
            #expect(harness.capture.selected.last == Self.builtIn.uid)
        } else {
            try #require(await eventually { harness.model.state.proofLine != "Heard you" })
            #expect(harness.model.state.currentStep == .microphone)
            if change == "default input" {
                #expect(harness.capture.inputSample?.deviceUID == Self.builtIn.uid)
            } else if change == "permission" {
                #expect(harness.capture.stops == 1)
            }
        }
    }

    @Test func microphoneProofKeepsTheInputThatProducedItAcrossHealthPolls() async throws {
        let clock = TestClock()
        let harness = Harness(
            step: .microphone, testClock: clock, reportPollInterval: .seconds(60),
            configureDictation: { dictation, _ in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.builtIn, devices: [Self.builtIn, Self.shure], lidClosed: false)
            })
        defer { harness.cleanUp() }
        harness.capture.level = MicrophoneCapture.floor
        #expect(harness.capture.selected == [Self.builtIn.uid])

        harness.system.device = Self.shure
        harness.dictation.environment = InputEnvironment(
            defaultInput: Self.shure, devices: [Self.builtIn, Self.shure], lidClosed: false)
        harness.monitor.refresh()
        try #require(await eventually { harness.model.inputs.environment?.defaultInput == Self.shure })

        // The poll updates the picker before the shared input owner acknowledges the change.
        harness.capture.level = -30
        try #require(await run(clock) { clock.now.offset >= .seconds(2) })
        #expect(harness.model.state.currentStep == .microphone)
        #expect(harness.model.state.proofLine != "Heard you")
        #expect(harness.capture.inputSample?.deviceUID == Self.builtIn.uid)

        harness.capture.route(to: Self.shure.uid)
        harness.capture.level = MicrophoneCapture.floor
        try #require(await run(clock) { clock.now.offset >= .seconds(3) })
        #expect(harness.model.state.currentStep == .microphone)
        #expect(harness.model.state.proofLine != "Heard you")
        harness.capture.level = -30
        #expect(await run(clock) { harness.model.state.currentStep == .typing })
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
        let airPods = InputDevice(name: "AirPods Pro", uid: "AirPodsPro:input", transport: .bluetooth)
        harness.dictation.environment = InputEnvironment(defaultInput: airPods, devices: [airPods], lidClosed: false)
        harness.system.device = airPods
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

    @Test func tryItRetriesAPresentMicrophoneThatCouldNotStart() {
        struct EngineError: Error {}
        let harness = Harness(step: .tryIt, captureError: EngineError())
        defer { harness.cleanUp() }
        #expect(harness.model.state.tryPhase == .inputFailed)
        #expect(harness.model.state.primaryButton == .tryAgain)
        #expect(harness.model.state.secondaryButtons == [.skip])
        harness.capture.startError = nil
        harness.model.actions.perform(.tryAgain, asPrimary: true)
        #expect(harness.capture.started == 1)
        #expect(harness.capture.recordings == 0)
        #expect(harness.model.state.tryPhase == .waitingForModel(.notDownloaded))
    }

    @Test(arguments: [OnboardingStep.tryIt, .anywhere])
    func aStoredPassCannotHideAnUnreachableSpeechService(_ step: OnboardingStep) async throws {
        let reachable = Mutex(false)
        let harness = Harness(
            step: step, configure: { $0.listen = true }, readiness: [Self.ultraID: Self.installedModel],
            readStatus: {
                guard reachable.withLock({ $0 }) else { throw SpeechServiceError.sessionNotFound }
                return SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [])
            },
            passed: [Self.ultraID])
        defer { harness.cleanUp() }
        try #require(await eventually { harness.model.state.primaryButton == .tryAgain })
        #expect(harness.model.state.secondaryButtons.contains(.skip))
        #expect(harness.speech.requests.isEmpty)
        reachable.withLock { $0 = true }
        harness.model.actions.perform(.tryAgain, asPrimary: true)
        #expect(
            await eventually {
                let state = harness.model.state
                return step == .tryIt ? state.tryPhase == .ready : state.anywherePhase == .ready
            })
        #expect(harness.installer.installed.isEmpty)
    }

    @Test func unavailableAppleLanguageDoesNotOfferAnUnrelatedModel() async {
        let harness = Harness(
            step: .tryIt, prepare: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en]) },
            configureDictation: { _, settings in settings.language = .ja })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .waitingForModel(.languageUnavailable) })
        #expect(!harness.model.state.primaryEnabled)
        #expect(harness.model.state.secondaryButtons == [.skip])
    }

    @Test func failedServiceOverridesAnEarlierPass() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .failed(description: "load")], appleLanguages: []) },
            passed: [Self.ultraID])
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.primaryButton == .checkAgain })
        harness.model.actions.toggleRecording()
        #expect(harness.speech.requests.isEmpty)
    }

    @Test(arguments: [OnboardingStep.tryIt, .anywhere])
    func checkingSpeechAfterDownloadingCleanupDoesNotQueueIt(_ step: OnboardingStep) async throws {
        let harness = Harness(step: step, configure: { $0.listen = true }, readiness: [Self.ultraID: .missing])
        defer { harness.cleanUp() }
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        harness.model.actions.toggleModel(Self.ultraID)
        harness.model.downloadModels()
        harness.model.actions.toggleModel(Self.ultraID)
        #expect(harness.model.state.ledger.first { $0.id == Self.ultraID }?.showsCheckbox == true)
        #expect(harness.model.state.primaryTitle == "Download Speech Model")
        #expect(harness.model.state.secondaryButtons == [.skip])
        try #require(await eventually { harness.installer.installed == [cleanup] })

        // A check is saved for the next visit. Only the previous download action may resume at launch.
        let choice = DownloadChoice(progress: harness.progress, memoryBytes: nil)
        #expect(choice.contains(Self.ultraID))
        #expect(choice.attentionOrder == [cleanup])
        let next = FakeInstaller()
        let resumed = OnboardingInstalls(installer: next, egress: harness.network.policy, progress: harness.progress)
        #expect(resumed.willResume(cleanup))
        #expect(!resumed.willResume(Self.ultraID))
        resumed.start(choice.firstRunOrder)
        try #require(await eventually { next.installed.contains(cleanup) })
        #expect(next.installed == [cleanup])
        #expect(!resumed.willResume(cleanup))
        harness.model.actions.perform(.downloadModels, asPrimary: true)
        #expect(await eventually { harness.installer.installed == [cleanup, Self.ultraID] })
        #expect(harness.progress.consentedModelIDs == [cleanup])
    }

    @Test func anOlderChecklistCannotAuthorizeANewCheck() {
        let harness = Harness(step: .welcome)
        defer { harness.cleanUp() }
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        harness.progress.downloadConsent = true
        harness.progress.downloadSelection = [cleanup]
        let choice = DownloadChoice(progress: harness.progress, memoryBytes: nil)
        #expect(choice.attentionOrder == [cleanup])
        choice.toggle(Self.ultraID)
        #expect(choice.contains(Self.ultraID))
        #expect(harness.progress.consentedModelIDs == [cleanup])
        #expect(choice.attentionOrder == [cleanup])
        harness.network.setOffline(true)
        #expect(!harness.installs.download(choice.firstRunOrder))
        #expect(harness.progress.consentedModelIDs == [cleanup])
        harness.network.setOffline(false)
        #expect(harness.installs.download(choice.firstRunOrder))
        #expect(harness.progress.consentedModelIDs == choice.firstRunOrder)
        #expect(choice.attentionOrder == choice.firstRunOrder)
    }

    @Test func uncheckedSpeechDoesNotWaitOnCleanupConsent() async {
        let harness = Harness(step: .tryIt, readiness: [Self.ultraID: .missing])
        defer { harness.cleanUp() }
        harness.model.actions.toggleModel(Self.ultraID)
        harness.model.downloadModels()
        #expect(harness.progress.downloadConsent)
        #expect(harness.model.state.tryPhase == .waitingForModel(.notDownloaded))
        #expect(harness.model.state.primaryEnabled)
        harness.model.actions.perform(.downloadModels, asPrimary: true)
        #expect(harness.model.state.tryPhase == .waitingForModel(.queued))
        #expect(!harness.model.state.primaryEnabled)
        #expect(await eventually { harness.installer.installed.last == Self.ultraID })
    }

    /// After Download Later, Try it's primary downloads speech alone; after a failed download, Try Again installs
    /// Parakeet Ultra again.
    @Test func tryItWaitingActionsRecover() async {
        let ultra = ModelRegistry.parakeetUltra.id
        let harness = Harness(step: .tryIt)
        defer { harness.cleanUp() }
        #expect(harness.model.state.tryPhase == .waitingForModel(.notDownloaded))
        #expect(harness.model.state.primaryButton == .downloadModels)
        #expect(harness.model.state.primaryTitle == "Download Speech Model")
        harness.model.actions.perform(.downloadModels, asPrimary: true)
        #expect(!harness.progress.downloadConsent)
        #expect(await eventually { harness.installer.installed == [ultra] })

        harness.installer.readiness[ultra] = .failed(.download(description: "offline"))
        #expect(await eventually { harness.model.state.tryPhase == .waitingForModel(.downloadFailed) })
        #expect(harness.model.state.primaryButton == .tryAgain)
        harness.model.actions.perform(.tryAgain, asPrimary: true)
        #expect(harness.installer.installed.last == ultra)
        #expect(harness.installer.installed.count == 2)
    }

    // MARK: The routed engine's check (add-model-self-test D9)

    static let ultraID = ModelRegistry.parakeetUltra.id
    static let v2ID = ModelRegistry.parakeetV2.id
    static let installedModel = ModelReadiness.ready(URL(filePath: "/nonexistent"))

    /// Holds every sample until `release`, so a check stays in its run.
    @MainActor final class SampleGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var open = false

        func make() async -> [Float] {
            if !open { await withCheckedContinuation { waiters.append($0) } }
            return [Float](repeating: 0.1, count: 16_000)
        }

        func release() {
            open = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    /// The engine reads ready in the service, but Try it does not record until its check passed on this Mac.
    @Test("try it waits while the routed engine checks") func tryItWaitsWhileTheRoutedEngineChecks() async {
        let gate = SampleGate()
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: []) },
            makeSample: { await gate.make() })
        defer { harness.cleanUp() }
        #expect(
            await eventually {
                if case .checking? = harness.selfTests.checks[Self.ultraID] { return true }
                return false
            })
        #expect(harness.model.state.tryPhase == .waitingForModel(.loading(engine: "Parakeet Ultra")))
        harness.model.actions.toggleRecording()
        #expect(harness.speech.requests.isEmpty)
        gate.release()
        #expect(await eventually { harness.model.state.tryPhase == .ready })
    }

    @Test func tryItWaitsForPinnedV2WhileItVerifies() async throws {
        let ready = Mutex(false)
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel, Self.v2ID: .verifying],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: .ready, .parakeetV2: ready.withLock { $0 } ? .ready : .notInstalled],
                    appleLanguages: [])
            },
            configureDictation: { _, settings in settings.speechPin = .parakeetV2 },
            passed: [Self.ultraID])
        defer { harness.cleanUp() }
        try #require(
            await eventually {
                harness.capture.started > 0 && harness.selfTests.speechStatus?.engines[.ultra] == .ready
            })
        #expect(harness.model.state.tryPhase == .waitingForModel(.verifying))
        harness.model.actions.toggleRecording()
        #expect(harness.capture.recordings == 0)
        harness.model.actions.cancelRecording()

        ready.withLock { $0 = true }
        harness.installer.readiness[Self.v2ID] = Self.installedModel
        try #require(await eventually { harness.selfTests.checks[Self.v2ID]?.isPassed == true })
        #expect(harness.model.state.tryPhase == .ready)
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.last?.preferredEngine == .parakeetV2 })
        harness.model.actions.cancelRecording()
    }

    /// The chosen Parakeet v2 could not load, so dictation uses the healthy Ultra, and so does Try it.
    @Test("try it uses ultra when the chosen v2 could not load") func tryItWithAPinThatCannotLoad() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel, Self.v2ID: Self.installedModel],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: .ready, .parakeetV2: .failed(description: "load")], appleLanguages: [])
            },
            configureDictation: { _, settings in settings.speechPin = .parakeetV2 },
            passed: [Self.ultraID])
        defer { harness.cleanUp() }
        #expect(await eventually { harness.selfTests.checks[Self.v2ID] == .failed(.loadFailed) })
        #expect(await eventually { harness.model.state.tryPhase == .ready })
    }

    /// Parakeet Ultra failed its check and Parakeet v2 passed: Try it records with v2, and says so while v2 checks.
    @Test("try it names the routed engine") func tryItNamesTheRoutedEngine() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel, Self.v2ID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: []) },
            transcript: { $0 == .ultra ? "hello there" : ModelSelfTestSample.sentence })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.selfTests.checks[Self.v2ID]?.isPassed == true })
        #expect(harness.selfTests.checks[Self.ultraID] == .failed(.transcriptMismatch))
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.preferredEngine == .parakeetV2)
        harness.model.actions.cancelRecording()
        let row = harness.model.state.ledger.first { $0.id == Self.ultraID }
        guard case .checkFailed(let message, nil, nil)? = row?.phase else {
            Issue.record("Ultra's row is not a failed check: \(String(describing: row?.phase))")
            return
        }
        #expect(
            message.hasPrefix(
                "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet\u{00A0}TDT\u{00A0}v2 · "))
        #expect(harness.model.state.completion.contains { $0.value == "Uses Parakeet TDT v2" })
    }

    /// Ultra failed, no v2, and Apple Speech has English: Try it's primary is the fallback, and Check Again stays.
    @Test("try it offers the fallback as primary action") func tryItOffersTheFallbackAsPrimaryAction() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en]) },
            transcript: { $0 == .ultra ? "hello there" : ModelSelfTestSample.sentence })
        defer { harness.cleanUp() }
        let failed = TryPhase.waitingForModel(.engineFailed(engine: "Parakeet Ultra", failure: .didNotPass))
        #expect(await eventually { harness.model.state.tryPhase == failed })
        let state = harness.model.state
        #expect(state.primaryButton == .useFallback)
        #expect(state.primaryTitle == "Use Apple Speech")
        #expect(state.secondaryButtons == [.skip, .checkAgain])
        #expect(state.tryFallback?.id == Self.ultraID)
    }

    /// Pressing the fallback checks Apple Speech; once it passes, Try it records with it.
    @Test("try it becomes ready when the route-around engine passed") func tryItReadyAfterRouteAround() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en]) },
            transcript: { $0 == .ultra ? "hello there" : ModelSelfTestSample.sentence })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.primaryButton == .useFallback })
        harness.model.actions.perform(.useFallback, asPrimary: true, modelID: harness.model.state.tryFallback?.id)
        #expect(await eventually { harness.selfTests.checks[ModelSelfTestStore.appleSpeechID]?.isPassed == true })
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.preferredEngine == .appleSpeech)
        harness.model.actions.cancelRecording()
    }

    /// Parakeet Ultra's load fails every time, so the service's table already skips it: Try it still takes the passed
    /// Parakeet v2, and the plate and Complete name it.
    @Test("try it uses a passed v2 when ultra failed to load") func tryItUsesV2AfterAnUltraLoadFailure() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel, Self.v2ID: Self.installedModel],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: .failed(description: "load"), .parakeetV2: .ready], appleLanguages: [])
            })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.selfTests.checks[Self.v2ID]?.isPassed == true })
        #expect(harness.selfTests.checks[Self.ultraID] == .failed(.loadFailed))
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.model.state.completion.contains { $0.value == "Uses Parakeet TDT v2" })
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.preferredEngine == .parakeetV2)
        harness.model.actions.cancelRecording()
    }

    /// The same load failure with only Apple Speech to fall back to: once its check passes, Try it records with it.
    @Test("try it uses a passed Apple Speech when ultra failed to load")
    func tryItUsesAppleSpeechAfterAnUltraLoadFailure() async {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: {
                SpeechServiceStatus(engines: [.ultra: .failed(description: "load")], appleLanguages: [.en])
            })
        defer { harness.cleanUp() }
        let failed = TryPhase.waitingForModel(.engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart))
        #expect(await eventually { harness.model.state.tryPhase == failed })
        #expect(harness.model.state.primaryTitle == "Use Apple Speech")
        harness.model.actions.perform(.useFallback, asPrimary: true, modelID: harness.model.state.tryFallback?.id)
        #expect(await eventually { harness.selfTests.checks[ModelSelfTestStore.appleSpeechID]?.isPassed == true })
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.model.state.completion.contains { $0.value == "Uses Apple Speech" })
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.preferredEngine == .appleSpeech)
        harness.model.actions.cancelRecording()
    }

    /// A German Mac whose Parakeet Ultra fails to load, with no English in Apple Speech or with a passed Parakeet TDT
    /// v2 that cannot take German: dictation goes through Apple Speech, so Try it records with it at once.
    @Test("try it in German uses Apple Speech when ultra failed to load", arguments: [false, true])
    func tryItInGermanAfterAnUltraLoadFailure(withV2: Bool) async {
        let harness = Harness(
            step: .tryIt,
            readiness: withV2
                ? [Self.ultraID: Self.installedModel, Self.v2ID: Self.installedModel]
                : [Self.ultraID: Self.installedModel],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: .failed(description: "load"), .parakeetV2: withV2 ? .ready : .notInstalled],
                    appleLanguages: withV2 ? [.en, .de] : [.de])
            },
            configureDictation: { _, settings in settings.language = .de })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.selfTests.checks[Self.ultraID] == .failed(.loadFailed) })
        if withV2 { #expect(await eventually { harness.selfTests.checks[Self.v2ID]?.isPassed == true }) }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.language == .de)
        #expect(harness.speech.requests.first?.preferredEngine == .appleSpeech)
        harness.model.actions.cancelRecording()
        let row = harness.model.state.ledger.first { $0.id == Self.ultraID }
        guard case .checkFailed(let message, nil, nil)? = row?.phase else {
            Issue.record("Ultra's row is not a failed check: \(String(describing: row?.phase))")
            return
        }
        #expect(message == "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Apple\u{00A0}Speech")
        #expect(harness.model.state.completion.contains { $0.value == "Uses Apple Speech" })
    }

    /// A relaunch into Try it with the check stored as passed: the first status read finds Parakeet Ultra still
    /// loading, and Try it becomes ready once a later read finds it ready, without leaving the step.
    @Test("try it sees the engine finish loading after a relaunch") func tryItSeesTheEngineAfterARelaunch() async {
        let loaded = Mutex(false)
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: loaded.withLock { $0 } ? .ready : .loading], appleLanguages: [])
            },
            passed: [Self.ultraID])
        defer { harness.cleanUp() }
        #expect(harness.selfTests.checks[Self.ultraID]?.isPassed == true)
        #expect(
            await eventually {
                harness.selfTests.speechStatus != nil
                    && harness.model.state.tryPhase == .waitingForModel(.loading(engine: "Parakeet Ultra"))
            })
        loaded.withLock { $0 = true }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
    }

    /// After a relaunch Parakeet v2, which passed, loads after the Parakeet Ultra that failed its check. Until v2 is in,
    /// the service would hand a session to Ultra, so Try it waits for v2.
    @Test("try it waits for the passed engine to load") func tryItWaitsForThePassedEngineToLoad() async {
        let loaded = Mutex(false)
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel, Self.v2ID: Self.installedModel],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: .ready, .parakeetV2: loaded.withLock { $0 } ? .ready : .loading],
                    appleLanguages: [])
            },
            passed: [Self.v2ID], failed: [Self.ultraID])
        defer { harness.cleanUp() }
        #expect(
            await eventually {
                harness.selfTests.speechStatus != nil
                    && harness.model.state.tryPhase == .waitingForModel(.loading(engine: "Parakeet TDT v2"))
            })
        harness.model.actions.toggleRecording()
        #expect(harness.speech.requests.isEmpty)
        loaded.withLock { $0 = true }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
    }

    /// Only Parakeet v2 is on this Mac: Try it waits on v2's check, not on a Parakeet Ultra that never comes.
    @Test("try it with only parakeet v2 waits on v2") func tryItWithOnlyV2() async {
        let gate = SampleGate()
        let harness = Harness(
            step: .tryIt, readiness: [Self.v2ID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.parakeetV2: .ready], appleLanguages: []) },
            makeSample: { await gate.make() })
        defer { harness.cleanUp() }
        #expect(
            await eventually {
                harness.model.state.tryPhase == .waitingForModel(.loading(engine: "Parakeet TDT v2"))
            })
        gate.release()
        #expect(await eventually { harness.selfTests.checks[Self.v2ID]?.isPassed == true })
        #expect(await eventually { harness.model.state.tryPhase == .ready })
    }

    /// Nothing downloaded and Apple's English installed: Try it records with Apple Speech, which needs no check.
    @Test("try it with no download uses apple speech") func tryItWithAppleSpeechOnly() async {
        let harness = Harness(
            step: .tryIt, prepare: { SpeechServiceStatus(engines: [:], appleLanguages: [.en]) })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
    }

    /// Parakeet Ultra's download failed or is paused, and another engine serves dictation: Try it records with that
    /// one, and its result does not say that Ultra is still loading.
    @Test(
        "try it uses the engine that serves when ultra's download stopped",
        arguments: [
            ModelReadiness.failed(.download(description: "offline")), .paused(completedBytes: 1, totalBytes: 2),
        ], [SpeechEngineID.parakeetV2, .appleSpeech])
    func tryItWithAStoppedUltraDownload(stopped: ModelReadiness, engine: SpeechEngineID) async {
        let hasV2 = engine == .parakeetV2
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: stopped, Self.v2ID: hasV2 ? Self.installedModel : .missing],
            prepare: {
                SpeechServiceStatus(
                    engines: [.ultra: .notInstalled, .parakeetV2: hasV2 ? .ready : .notInstalled],
                    appleLanguages: [.en])
            },
            passed: hasV2 ? [Self.v2ID] : [])
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        harness.speech.transcript.engine = engine
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        harness.model.actions.toggleRecording()
        #expect(
            await eventually {
                if case .result(_, _, nil, _) = harness.model.state.tryPhase { return true }
                return false
            })
    }

    /// Parakeet TDT v2 is chosen in Settings and the language is German, which only Parakeet Ultra takes: the session
    /// asks for no engine by name, and the result has no caption.
    @Test("try it with a choice that cannot take the language uses ultra") func tryItWithAChoiceForAnotherLanguage()
        async
    {
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel, Self.v2ID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .ready], appleLanguages: []) },
            configureDictation: { _, settings in
                settings.speechPin = .parakeetV2
                settings.language = .de
            },
            passed: [Self.ultraID, Self.v2ID])
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        harness.model.actions.toggleRecording()
        #expect(await eventually { harness.speech.requests.count == 1 })
        #expect(harness.speech.requests.first?.preferredEngine == nil)
        harness.model.actions.toggleRecording()
        #expect(
            await eventually {
                if case .result(_, _, nil, _) = harness.model.state.tryPhase { return true }
                return false
            })
    }

    /// Check Again on Try it and on the ledger runs the check again, which passes this time.
    @Test("check again calls checkAgain") func checkAgainChecksAgain() async {
        let passes = Mutex(false)
        let prepares = Mutex(0)
        let harness = Harness(
            step: .tryIt, readiness: [Self.ultraID: Self.installedModel],
            prepare: {
                prepares.withLock { $0 += 1 }
                return SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [])
            },
            transcript: { _ in passes.withLock { $0 } ? ModelSelfTestSample.sentence : "hello there" })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.selfTests.checks[Self.ultraID] == .failed(.transcriptMismatch) })
        #expect(harness.model.state.primaryButton == .checkAgain)
        let row = harness.model.state.ledger.first { $0.id == Self.ultraID }
        #expect(row?.control == .checkAgain)
        let before = prepares.withLock { $0 }
        harness.model.actions.perform(.checkAgain, asPrimary: true)
        #expect(await eventually { prepares.withLock { $0 } > before })
        #expect(await eventually { harness.selfTests.checks[Self.ultraID] == .failed(.transcriptMismatch) })
        passes.withLock { $0 = true }
        harness.model.actions.checkModelAgain(Self.ultraID)
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.selfTests.checks[Self.ultraID]?.isPassed == true)
    }
    @Test(arguments: [
        (key: DictationSettingsViewState.Key.rightOption, instruction: "Hold Right Option"),
        (key: DictationSettingsViewState.Key.rightCommand, instruction: "Hold Right Command"),
    ])
    func voiceOverConflictKeepsAccessiblePracticeAndLetsTheUserChooseAnotherKey(
        replacement: (key: DictationSettingsViewState.Key, instruction: String)
    ) async throws {
        let harness = Harness(
            step: .tryIt, configure: { $0.trusted = true }, readiness: [Self.ultraID: Self.installedModel],
            prepare: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: []) },
            configureDictation: { dictation, settings in
                dictation.voiceOver = true
                settings.key = .controlOption
            },
            passed: [Self.ultraID])
        defer { harness.cleanUp() }

        try #require(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.model.state.headline == "Try dictation here.")
        #expect(harness.model.state.primaryButton == .holdToTalk)
        #expect(harness.model.state.paragraph?.contains("Activate Hold to Talk") == true)
        harness.model.actions.toggleRecording()
        guard case .listening(_, _, let handsFree) = harness.model.state.tryPhase else {
            Issue.record("The accessible Hold to Talk action did not start recording")
            return
        }
        #expect(handsFree)
        #expect(harness.progress.defaults.string(forKey: DictationSettings.Key.key) == "controlOption")
        harness.model.actions.cancelRecording()
        harness.model.actions.perform(.skip, asPrimary: false)

        #expect(harness.model.state.currentStep == .shortcuts)
        #expect(try #require(harness.model.state.shortcuts).keyConflict == .voiceOver)
        #expect(harness.settings.key == .controlOption)
        harness.model.actions.shortcuts.chooseKey(replacement.key)
        harness.model.actions.primary()
        #expect(harness.settings.key.rawValue == replacement.key.rawValue)
        #expect(harness.model.state.currentStep == .anywhere)
        #expect(harness.model.state.paragraph?.contains(replacement.instruction) == true)
    }

    // MARK: Language and suspension (add-dictation D12, task 11.3)

    /// A German system with no stored language: entering Try it stores `de`, which later dictations use.
    @Test func tryItStoresTheSystemLanguageWhenUnset() {
        let harness = Harness(step: .tryIt, defaultLanguage: .de)
        defer { harness.cleanUp() }
        #expect(harness.settings.language == .de)
        #expect(harness.progress.defaults.string(forKey: DictationSettings.Key.language) == "de")
        #expect(harness.model.state.language == "de")
    }

    /// A language chosen earlier (in Settings) is kept.
    @Test func tryItKeepsAStoredLanguage() {
        let harness = Harness(
            step: .tryIt, defaultLanguage: .de, configureDictation: { _, settings in settings.language = .nl })
        defer { harness.cleanUp() }
        #expect(harness.settings.language == .nl)
        #expect(harness.model.state.language == "nl")
    }

    /// Global dictation is suspended only while Try it or Shortcuts shows: not before, not after, not while the
    /// window is closed, minimized or hidden.
    @Test func suspendedOnlyOnTryItAndShortcuts() async {
        let harness = Harness(step: .microphone)
        defer { harness.cleanUp() }
        #expect(!harness.dictation.isSuspended)
        harness.model.actions.notNow()
        harness.model.actions.notNow()
        if harness.model.state.currentStep == .hotkey { harness.model.actions.notNow() }
        #expect(harness.model.state.currentStep == .tryIt)
        #expect(harness.dictation.isSuspended)
        harness.model.windowDidClose()
        #expect(!harness.dictation.isSuspended)
        harness.model.windowDidShow()
        #expect(harness.dictation.isSuspended)
        harness.model.actions.notNow()
        // The Shortcuts step owns the key too (add-onboarding-shortcuts D4); Any app runs global dictation.
        #expect(harness.model.state.currentStep == .shortcuts)
        #expect(harness.dictation.isSuspended)
        harness.model.actions.primary()
        #expect(harness.model.state.currentStep == .anywhere)
        #expect(!harness.dictation.isSuspended)
    }

    // MARK: Microphone picker (add-dictation D12, task 11.4)

    static let builtIn = OnboardingFixtures.builtIn
    static let airPods = OnboardingFixtures.airPods
    static let shure = InputDevice(name: "Shure MV7", uid: "AppleUSBAudioEngine:Shure:MV7", transport: .wired)
    static let krisp = InputDevice(name: "Krisp Microphone", uid: "KrispMicrophone", transport: .virtual)

    @Test func pickingADeviceRestartsTheCapture() {
        let harness = Harness(
            step: .microphone,
            configureDictation: { dictation, _ in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.builtIn, devices: [Self.builtIn, Self.shure], lidClosed: false)
            })
        defer { harness.cleanUp() }
        #expect(harness.capture.started == 1)
        #expect(harness.capture.selected.last == Self.builtIn.uid)
        #expect(harness.model.state.showsMicrophonePicker)
        #expect(harness.model.state.microphoneChoice.automaticTitle == "Automatic (Built-in Microphone)")
        harness.model.actions.setMicrophone(Self.shure.uid)
        #expect(harness.capture.started == 2)
        #expect(harness.capture.selected.last == Self.shure.uid)
        #expect(harness.settings.microphone == .device(uid: Self.shure.uid))
        #expect(harness.settings.microphoneName == "Shure MV7")
        #expect(harness.model.state.microphoneChoice.selectedTitle == "Shure MV7")
        #expect(harness.model.state.deviceLine == "Shure MV7")
        harness.model.actions.setMicrophone(nil)
        #expect(harness.capture.started == 3)
        #expect(harness.settings.microphone == .automatic)
        #expect(harness.capture.selected.last == Self.builtIn.uid)
    }

    @Test func automaticAvoidsBluetooth() {
        let harness = Harness(
            step: .microphone, configure: { $0.device = Self.airPods },
            configureDictation: { dictation, _ in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.airPods, devices: [Self.builtIn, Self.airPods], lidClosed: false)
            })
        defer { harness.cleanUp() }
        let state = harness.model.state
        #expect(harness.capture.selected.last == Self.builtIn.uid)
        #expect(state.microphoneChoice.automaticTitle == "Automatic (Built-in Microphone)")
        #expect(state.deviceLine == "Built-in Microphone")
        #expect(
            state.bluetoothLine
                == "Halo uses the built-in mic while AirPods Pro is connected, so your audio stays at full quality.")
    }

    @Test func lidClosedLineNamesTheDevice() {
        let harness = Harness(
            step: .microphone, configure: { $0.device = Self.airPods },
            configureDictation: { dictation, _ in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.airPods, devices: [Self.builtIn, Self.airPods], lidClosed: true)
            })
        defer { harness.cleanUp() }
        #expect(harness.capture.selected.last == Self.airPods.uid)
        #expect(harness.model.state.bluetoothLine == "Your Mac's lid is closed, so Halo uses AirPods Pro.")
    }

    @Test func virtualDevicesAreUnderOtherDevices() {
        let harness = Harness(
            step: .microphone,
            configureDictation: { dictation, _ in
                dictation.environment = InputEnvironment(
                    defaultInput: Self.builtIn, devices: [Self.krisp, Self.builtIn, Self.shure], lidClosed: false)
            })
        defer { harness.cleanUp() }
        let choice = harness.model.state.microphoneChoice
        #expect(choice.mainDevices.map(\.name) == ["Shure MV7", "Built-in Microphone"])
        #expect(choice.otherDevices.map(\.name) == ["Krisp Microphone"])
        #expect(MicrophoneChoice.otherDevicesTitle == "Other Devices")
    }

    @Test func missingDeviceShowsTheLine() {
        let harness = Harness(
            step: .microphone,
            configureDictation: { _, settings in
                settings.microphone = .device(uid: Self.shure.uid)
                settings.microphoneName = "Shure MV7"
            })
        defer { harness.cleanUp() }
        let state = harness.model.state
        #expect(state.bluetoothLine == "Shure MV7 isn't connected. Halo uses Automatic until it's back.")
        #expect(state.microphoneChoice.selectedTitle == "Shure MV7")
        #expect(harness.capture.selected.last == Self.builtIn.uid)
    }

    // MARK: Hotkey step on 27.3 (add-dictation D12, task 11.5)

    @Test func hotkeyStepStartsTheListenerOn27Point3() {
        let harness = Harness(step: .hotkey, osVersion: Self.macOS27Point3)
        defer { harness.cleanUp() }
        #expect(harness.dictation.keySource.starts == 0)
        harness.model.actions.primary()
        #expect(harness.dictation.keySource.starts == 1)
        #expect(harness.recorder.listenRequests == 1)
        #expect(harness.recorder.opened == [.inputMonitoring])
    }

    /// Before 27.3 the listener follows the permission alone; the step does not start it.
    @Test func hotkeyStepBefore27Point3LeavesTheListener() {
        let harness = Harness(step: .hotkey)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(harness.dictation.keySource.starts == 0)
        #expect(harness.recorder.opened == [.inputMonitoring])
    }

    // MARK: Shortcuts step (add-onboarding-shortcuts D3, D4, D7, D8)

    /// A Fn press or release in the onboarding window.
    private static func fn(_ down: Bool) -> PracticeKeyReader {
        PracticeKeyReader(
            type: .flagsChanged, keyCode: UInt16(63), flags: down ? CGEventFlags.maskSecondaryFn.rawValue : 0,
            carbonModifiers: 0)!
    }

    @Test func enteringSuspendsDictationAndShortcuts() throws {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        #expect(harness.dictation.isSuspended)
        #expect(harness.dictation.shortcutsOff == [true])
        let step = try #require(harness.model.state.shortcuts)
        #expect(step.selectedKey == .fn)
        #expect(step.chordConflicts.isEmpty)
    }

    @Test func continueResumesBoth() {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        #expect(harness.model.state.currentStep == .anywhere)
        #expect(harness.dictation.shortcutsOff == [true, false])
        #expect(!harness.dictation.isSuspended)
        #expect(harness.progress.skipped.isEmpty)
    }

    @Test func closingOrHidingTheWindowResumesBoth() {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.windowDidClose()
        #expect(harness.dictation.shortcutsOff == [true, false])
        #expect(!harness.dictation.isSuspended)
        // Shown again: the step takes them again; closed for good: they come back.
        harness.model.windowDidShow()
        #expect(harness.dictation.shortcutsOff == [true, false, true])
        #expect(harness.dictation.isSuspended)
        harness.model.windowWillClose()
        #expect(harness.dictation.shortcutsOff == [true, false, true, false])
        #expect(!harness.dictation.isSuspended)
    }

    /// Through Any app to Complete and Open Halo, nothing stays off.
    @Test func completeLeavesBothOn() {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.actions.primary()
        harness.model.actions.notNow()
        #expect(harness.model.state.currentStep == .complete)
        harness.model.actions.primary()
        #expect(harness.dictation.shortcutsOff.last == false)
        #expect(harness.dictation.shortcutsOff.filter { $0 }.count == 1)
        #expect(!harness.dictation.isSuspended)
    }

    /// The conflict check runs with Halo's own shortcuts off, so they never read as another app's; a chord another
    /// app holds does (D7).
    @Test func activationWhileSuspendedReportsOnlyOtherApps() throws {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.applicationDidBecomeActive()
        #expect(try #require(harness.model.state.shortcuts).chordConflicts.isEmpty)
        harness.dictation.otherAppHolds = [.copyLastTranscript]
        harness.model.applicationDidBecomeActive()
        #expect(try #require(harness.model.state.shortcuts).chordConflicts == ["copyLastTranscript": .otherApp])
    }

    @Test func activationReadsTheGlobeKeyAgain() throws {
        let harness = Harness(step: .shortcuts, configure: { $0.fnUsage = 2 })
        defer { harness.cleanUp() }
        #expect(try #require(harness.model.state.shortcuts).keyConflict == .globe(.emojiAndSymbols))
        harness.system.fnUsage = 0
        harness.model.applicationDidBecomeActive()
        #expect(try #require(harness.model.state.shortcuts).keyConflict == nil)
    }

    /// The shortcut list must not offer Control and Option as Hold or Lock while VoiceOver runs (issue #134).
    /// The stored key stays Control and Option, and the caps stay so the list still describes the choice.
    @Test func voiceOverAnnotatesTheShortcutSheetAndKeepsTheStoredKey() throws {
        let harness = Harness(
            step: .shortcuts,
            configureDictation: { dictation, settings in
                dictation.voiceOver = true
                settings.key = .controlOption
            })
        defer { harness.cleanUp() }
        let step = try #require(harness.model.state.shortcuts)
        #expect(step.keyConflict == .voiceOver)
        #expect(harness.settings.key == .controlOption)
        #expect(step.rows.first { $0.id == "hold" }?.condition == "VoiceOver uses these keys")
        #expect(step.rows.first { $0.id == "lock" }?.condition == "VoiceOver uses these keys")
        #expect(step.rows.first { $0.id == "hold" }?.caps.map(\.label) == ["control", "option"])
        #expect(step.sheet.menuSubtitle == "VoiceOver uses\nControl and Option")
    }

    /// Fn with the Control and Option fallback: VoiceOver blocks the fallback, so Try it names Fn (issue #134).
    /// Turning VoiceOver off restores the usual Control and Option instruction without changing the stored key.
    @Test func voiceOverAdvertisesFnWhenControlAndOptionIsOnlyTheFallback() async {
        let harness = Harness(
            step: .tryIt, configure: { $0.fnUsage = 2 },
            prepare: { SpeechServiceStatus(engines: [:], appleLanguages: [.en]) },
            configureDictation: { dictation, settings in
                dictation.voiceOver = true
                settings.key = .fn
                settings.controlOption = true
            })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.settings.key == .fn)
        #expect(harness.model.state.headline == "Hold Fn and say hello.")
        harness.dictation.voiceOver = false
        harness.model.applicationDidBecomeActive()
        #expect(harness.model.state.headline == "Hold Control and Option and say hello.")
        #expect(harness.settings.key == .fn)
    }

    /// Right Option still starts dictation while VoiceOver runs (issue #134).
    @Test func voiceOverKeepsARightOptionInstruction() async throws {
        let harness = Harness(
            step: .tryIt,
            prepare: { SpeechServiceStatus(engines: [:], appleLanguages: [.en]) },
            configureDictation: { dictation, settings in
                dictation.voiceOver = true
                settings.key = .rightOption
            })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.settings.key == .rightOption)
        #expect(harness.model.state.headline == "Hold Right Option and say hello.")
        harness.model.actions.perform(.skip, asPrimary: false)
        let step = try #require(harness.model.state.shortcuts)
        #expect(step.keyConflict == nil)
        #expect(step.sheet.menuSubtitle == "Hold Right Option\ndouble-tap to lock")
        #expect(step.rows.first { $0.id == "hold" }?.condition == nil)
    }

    @Test func activationReadsVoiceOverAgain() throws {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.actions.shortcuts.chooseKey(.controlOption)
        #expect(try #require(harness.model.state.shortcuts).keyConflict == nil)
        harness.dictation.voiceOver = true
        harness.model.applicationDidBecomeActive()
        #expect(try #require(harness.model.state.shortcuts).keyConflict == .voiceOver)
    }

    @Test func recorderChangeKeepsShortcutsOffAndLeavingResumes() {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.actions.shortcuts.change("pasteLastTranscript")
        #expect(harness.model.state.shortcuts?.recording == "pasteLastTranscript")
        harness.model.recorderChanged()
        #expect(harness.dictation.shortcutsOff == [true, true])
        #expect(harness.model.state.shortcuts?.recording == nil)
        harness.model.actions.primary()
        #expect(harness.dictation.shortcutsOff.last == false)
    }

    /// A recorder change on another step (Settings) does not turn the shortcuts off.
    @Test func recorderChangeOffTheStepLeavesShortcutsOn() {
        let harness = Harness(step: .anywhere)
        defer { harness.cleanUp() }
        harness.model.recorderChanged()
        #expect(harness.dictation.shortcutsOff.isEmpty)
    }

    @Test func eventsCountOnlyWhileTheWindowIsKey() throws {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        #expect(OnboardingModel.PracticeGate.of(nil) == .elsewhere)
        #expect(!harness.model.practiceKey(Self.fn(true), gate: .elsewhere))
        let step = try #require(harness.model.state.shortcuts)
        #expect(step.keysDown.isEmpty)
        #expect(step.cards.allSatisfy { !$0.down })
    }

    /// While a recorder edits, events pass through untouched; the next event that counts ends the recording and
    /// practices (D3, D8).
    @Test func editingPassesEventsThrough() throws {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.actions.shortcuts.change("pauseDictation")
        let escape = PracticeKeyReader(type: .keyDown, keyCode: 53, flags: 0, carbonModifiers: 0)!
        #expect(!harness.model.practiceKey(escape, gate: .editing))
        #expect(!harness.model.practiceKey(Self.fn(true), gate: .editing))
        var step = try #require(harness.model.state.shortcuts)
        #expect(step.recording == "pauseDictation")
        #expect(step.keysDown.isEmpty)
        #expect(step.emphasized.isEmpty)
        #expect(!harness.model.practiceKey(Self.fn(true), gate: .practice))
        step = try #require(harness.model.state.shortcuts)
        #expect(step.recording == nil)
        #expect(step.keysDown == [.fn])
        #expect(step.cards.first { $0.key == .fn }?.down == true)
    }

    @Test func useControlAndOptionStoresIt() throws {
        let harness = Harness(step: .shortcuts, configure: { $0.fnUsage = 2 })
        defer { harness.cleanUp() }
        #expect(try #require(harness.model.state.shortcuts).offersGlobeFix)
        harness.model.actions.shortcuts.useControlOption()
        #expect(harness.settings.key == .controlOption)
        let step = try #require(harness.model.state.shortcuts)
        #expect(step.selectedKey == .controlOption)
        #expect(step.keyConflict == nil)
    }

    @Test func choosingAKeyUpdatesTheSheet() throws {
        let harness = Harness(step: .shortcuts)
        defer { harness.cleanUp() }
        harness.model.actions.shortcuts.chooseKey(.rightOption)
        #expect(harness.settings.key == .rightOption)
        let step = try #require(harness.model.state.shortcuts)
        #expect(step.selectedKey == .rightOption)
        #expect(step.instructedKey == .rightOption)
        #expect(step.rows.first?.caps.map(\.label) == ["right option"])
        #expect(step.cards.first { $0.key == .rightOption }?.selected == true)
        #expect(step.sheet.menuSubtitle == "Hold Right Option\ndouble-tap to lock")
    }

    @Test func keyboardShortcutsButtonCallsTheApp() {
        let harness = Harness(step: .complete)
        defer { harness.cleanUp() }
        var shown = 0
        harness.model.onShowKeyboardShortcuts = { shown += 1 }
        harness.model.actions.shortcuts.showKeyboardShortcuts()
        #expect(shown == 1)
    }

    /// Complete's checkbox starts off and is only an answer once the user changes it (add-startup-setting D2).
    @Test func openAtLoginIsTheUsersChoice() {
        let harness = Harness(step: .complete)
        defer { harness.cleanUp() }
        #expect(!harness.model.state.openAtLogin)
        #expect(harness.model.openAtLoginChoice == nil)
        harness.model.actions.setOpenAtLogin(true)
        #expect(harness.model.state.openAtLogin)
        #expect(harness.model.openAtLoginChoice == true)
        harness.model.actions.setOpenAtLogin(false)
        #expect(harness.model.openAtLoginChoice == nil)
    }

    // MARK: Starting key (add-onboarding-shortcuts D20)

    @Test func globeActingStartsOnControlAndOption() async {
        let harness = Harness(
            step: .tryIt, configure: { $0.fnUsage = 2 },
            prepare: { SpeechServiceStatus(engines: [:], appleLanguages: [.en]) })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.settings.hasStoredKey)
        #expect(harness.settings.key == .controlOption)
        #expect(harness.model.state.headline == "Hold Control and Option and say hello.")
    }

    @Test func noFnKeyboardStartsOnControlAndOption() {
        let harness = Harness(step: .tryIt, configureDictation: { dictation, _ in dictation.hasFnKeyboard = false })
        defer { harness.cleanUp() }
        #expect(harness.settings.key == .controlOption)
    }

    @Test func builtInKeyboardStartsOnFn() async {
        let harness = Harness(
            step: .tryIt, prepare: { SpeechServiceStatus(engines: [:], appleLanguages: [.en]) },
            configureDictation: { dictation, _ in dictation.hasFnKeyboard = true })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.settings.hasStoredKey)
        #expect(harness.settings.key == .fn)
        #expect(harness.model.state.headline == "Hold Fn and say hello.")
    }

    @Test func aStoredKeyIsNeverReplaced() async {
        let harness = Harness(
            step: .tryIt, configure: { $0.fnUsage = 2 },
            prepare: { SpeechServiceStatus(engines: [:], appleLanguages: [.en]) },
            configureDictation: { dictation, settings in
                dictation.hasFnKeyboard = false
                settings.key = .rightCommand
            })
        defer { harness.cleanUp() }
        #expect(await eventually { harness.model.state.tryPhase == .ready })
        #expect(harness.settings.key == .rightCommand)
        #expect(harness.model.state.headline == "Hold Right Command and say hello.")
    }
}
