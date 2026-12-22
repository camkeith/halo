#if DEBUG
    import AppKit
    import CryptoKit
    import HaloCore
    import HaloPlatform

    /// `make g0` in the app (add-dictation-cleanup design.md D13): `-HaloG0 <absolute plan.json>` replaces the normal
    /// launch. It starts the speech client and nothing else of dictation, waits for Parakeet and S1-mini (180 s cap),
    /// opens the G0 Target window, and runs a separate `DictationController` over the live transcriber, cleaner,
    /// inserter and accessibility client with a `FixtureCapture` and a `FixtureKeySource`. Each trial holds Fn for the
    /// fixture's length, releases it and waits for the settled signal; it presses and releases only while the G0
    /// Target window is the frontmost app's key window, and otherwise fails the run. Trials run in ABBA pairs, the
    /// load started 500 ms before its trial and stopped after it; each trial and load step becomes one JSON line in
    /// the plan's output, and the run prints `g0 done` (or `g0 failed: <reason>`) and exits.
    final class G0Runner {
        private struct Fixture {
            var name: String
            var samples: [Float]
        }

        enum Failure: Error {
            case modelsNotReady, signalsEnded, output, fixtureMismatch
        }

        private let plan: G0Plan
        private let speech = SpeechServiceClient.embedded()
        private let target = G0TargetWindow()
        private let keys: FixtureKeySource
        private let vaultGate: NotesWorkGate
        private let capture = FixtureCapture()
        private var vaultMeter: VaultG0Meter?
        /// Set for `brain-saturated`, whose progress is counted from the moment the press closed the gate.
        private var brain: BrainLoad?

        private init(plan: G0Plan) {
            self.plan = plan
            let gate = NotesWorkGate()
            vaultGate = gate
            keys = FixtureKeySource(
                workAdmission: plan.vaultMode == nil && !plan.yieldsToGate ? nil : gate.workAdmission)
        }

        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloG0") else { return false }
            let path = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            Task {
                do {
                    let plan = try G0Plan.read(Data(contentsOf: URL(filePath: path)))
                    try await G0Runner(plan: plan).run()
                    // `make g0` launches through `open`, which hides the exit status, so it checks this line.
                    print("g0 done")
                    exit(0)
                } catch {
                    fail(String(describing: error))
                }
            }
            return true
        }

        static func fail(_ reason: String) -> Never {
            print("g0 failed: \(reason)")
            exit(1)
        }

        private func run() async throws {
            let fixtures = try fixturesForPlan()
            let trials = plan.trials
            if plan.vaultMode != nil { try await target.waitForVaultStart() }
            // A stuck trial never hangs the run: every trial gets its fixture, the lead-in, the gap and 30 s.
            let longest = fixtures.map { Double($0.samples.count) / Double(SpeechAudioFormat.sampleRate) }.max() ?? 0
            let budget = 180 + Double(trials.count) * (longest + Double(plan.gapMilliseconds) / 1_000 + 30.5)
            Task {
                try? await Task.sleep(for: .seconds(budget))
                Self.fail("timeout")
            }
            try await waitForModels()

            guard FileManager.default.createFile(atPath: plan.output, contents: nil),
                let output = FileHandle(forWritingAtPath: plan.output)
            else { throw Failure.output }
            defer { try? output.close() }

            let suite = (Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo") + ".g0"
            // The app's dictation and cleanup settings at their defaults, in a suite removed after the run.
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            defer { defaults.removePersistentDomain(forName: suite) }
            if let mode = plan.vaultMode {
                let vault = try VaultG0Load(mode: mode, gate: vaultGate)
                do {
                    try await vault.prepare()
                    try await runVaultTrials(
                        mode: mode, load: vault, defaults: defaults, fixtures: fixtures, output: output)
                    await vault.close()
                } catch {
                    await vault.close()
                    throw error
                }
                return
            }

            let controller = makeController(defaults: defaults)
            if plan.yieldsToGate {
                // The shipping wiring (`AppDelegate`): a press closes the gate before background work can start again.
                controller.onBackgroundWorkSignal = { [weak self, gate = vaultGate] signal in
                    gate.receive(signal)
                    if case .keyDown = signal { self?.brain?.keyWentDown() }
                }
                controller.onBackgroundInputDrained = { [gate = vaultGate] in gate.inputDrained() }
            }
            target.show()
            controller.startListening()
            defer { controller.stopListening() }
            var signals = controller.signals().makeAsyncIterator()

            let load =
                G0Plan.makeLoad(plan.load, speech: speech, fixture: fixtures[0].samples, gate: vaultGate)
                ?? IdleLoad()
            brain = load as? BrainLoad
            let idle = IdleLoad()
            for trial in trials {
                let fixture = fixtures[trial.fixture]
                let condition: any G0Load = trial.underLoad ? load : idle
                target.reset()
                capture.samples = fixture.samples
                await condition.start()
                try await Task.sleep(for: .milliseconds(500))
                try await Self.hold(
                    keys, for: .milliseconds(fixture.samples.count * 1_000 / SpeechAudioFormat.sampleRate)
                ) {
                    target.trialRefusal()
                }
                let settled = try await Self.nextSettled(&signals)
                let loaded = trial.underLoad ? brain : nil
                await loaded?.waitUntilResumed()
                let progress = loaded?.progress(pair: trial.pair)
                await condition.stop()
                let codes = DictationController.codes(settled.outcome)
                let line = G0Line.Trial(
                    pair: trial.pair, condition: condition.name, fixture: fixture.name,
                    endToInsertMs: settled.milliseconds,
                    outcome: codes.reason == "none" ? codes.outcome : "\(codes.outcome):\(codes.reason)",
                    cleanup: settled.cleanupModel, samples: fixture.samples.count)
                var text = G0Line.encode(line)
                if let progress { text += G0Line.encode(progress) }
                for step in condition.steps() {
                    text += G0Line.encode(G0Line.Step(condition: condition.name, stepMs: step))
                }
                try output.write(contentsOf: Data(text.utf8))
                try await Task.sleep(for: .milliseconds(plan.gapMilliseconds))
            }
        }

        private func fixturesForPlan() throws -> [Fixture] {
            if plan.vaultMode != nil {
                guard let manifest = plan.manifest, let digest = plan.manifestSHA256,
                    try Self.digest(manifest) == digest
                else { throw Failure.fixtureMismatch }
            }
            return try plan.fixtures.enumerated().map { index, path in
                let samples = try SpeechDebugTrigger.readSamples(path: path)
                if plan.vaultMode != nil, let expected = plan.fixtureSHA256 {
                    guard try Self.digest(path) == expected[index], samples.count == [48_000, 104_000][index],
                        samples.contains(where: { $0 != 0 })
                    else {
                        throw Failure.fixtureMismatch
                    }
                }
                return Fixture(
                    name: URL(filePath: path).deletingPathExtension().lastPathComponent, samples: samples)
            }
        }

        private static func digest(_ path: String) throws -> String {
            SHA256.hash(data: try Data(contentsOf: URL(filePath: path))).map { String(format: "%02x", $0) }.joined()
        }

        private func runVaultTrials(
            mode: G0VaultMode, load: VaultG0Load, defaults: UserDefaults, fixtures: [Fixture], output: FileHandle
        ) async throws {
            let history = DictationHistory(settings: DictationHistorySettings(defaults: defaults), pausePlayback: {})
            await history.attach(load.store)
            var sink = history.sink
            let transcribed = sink.transcribed
            var transcriptCheck: (session: UUID, responses: AsyncStream<Bool>)?
            sink.transcribed = { [weak self] session, text in
                self?.vaultMeter?.cleanup(session: session, milliseconds: text.cleanupMilliseconds)
                transcribed(session, text)
                // Insertion can signal before or after settlement queues. Register the exact
                // session here so the journal read precedes the background publication claim.
                transcriptCheck = (
                    session, history.requestCommittedTranscript(session: session, requiringOutcome: true)
                )
            }
            let controller = makeController(defaults: defaults, history: sink)
            try await target.waitForVaultStart()
            var guardTransition: (session: UUID, before: ContinuousClock.Instant, after: ContinuousClock.Instant)?
            controller.onBackgroundWorkSignal = { [weak self, gate = load.gate] signal in
                if case .keyDown(let session, _) = signal {
                    // The next trial can be preparing before an idle release callback arrives.
                    let sessionMeter = self?.vaultMeter
                    gate.onFixtureWorkReleased = { [weak sessionMeter] in sessionMeter?.workReleased(at: .now) }
                    let before = ContinuousClock.now
                    gate.receive(signal)
                    guardTransition = (session, before, .now)
                } else {
                    gate.receive(signal)
                }
            }
            controller.onBackgroundInputDrained = { [gate = load.gate] in gate.inputDrained() }
            controller.startListening()
            defer {
                controller.stopListening()
                load.gate.onFixtureWorkReleased = nil
                vaultMeter = nil
            }
            var signals = controller.signals().makeAsyncIterator()
            let start = ContinuousClock.now

            for trial in plan.trials {
                let fixture = fixtures[trial.fixture]
                let meter = VaultG0Meter(start: start)
                vaultMeter = meter
                await load.store.observeVaultJournal { stage, wait in
                    meter.writer(stage: stage, wait: wait)
                }
                target.reset()
                capture.samples = fixture.samples
                if trial.underLoad { try await load.start(meter: meter) }
                let leadEnd = ContinuousClock.now + .milliseconds(500)
                try await Task.sleep(until: leadEnd, clock: .continuous)
                if trial.underLoad && mode.exportLeadIn != nil {
                    try await load.waitForExportLoad(meter: meter, deadline: leadEnd + .seconds(30)) {
                        target.trialRefusal()
                    }
                }
                try await Self.hold(
                    keys, for: .milliseconds(fixture.samples.count * 1_000 / SpeechAudioFormat.sampleRate)
                ) {
                    target.trialRefusal()
                }
                let pulse = try await Self.nextVaultPulse(&signals)
                let settled = ContinuousClock.now
                let gapEnd = settled + .milliseconds(plan.gapMilliseconds)
                // Drain the measured journal before cancellation and fixture cleanup can contend with it.
                var proof =
                    transcriptCheck?.session == pulse.session ? transcriptCheck?.responses.makeAsyncIterator() : nil
                transcriptCheck = nil
                let committed = await proof?.next(isolation: #isolation) == true
                await load.store.observeVaultJournal(nil)
                if trial.underLoad { try await load.stop() }
                let codes = DictationController.codes(pulse.outcome)
                let insertion = codes.reason == "none" ? codes.outcome : "\(codes.outcome):\(codes.reason)"
                let outcome = committed ? insertion : "journal-not-committed:\(insertion)"
                let result = meter.trial(
                    plan: plan, mode: mode, trial: trial, session: pulse.session,
                    keyDown: meter.milliseconds(at: pulse.keyDown), settled: meter.milliseconds(at: settled),
                    outcome: outcome, insertionMs: pulse.insertionMs)
                try output.write(contentsOf: Data(G0Line.encode(result).utf8))
                try output.synchronize()
                let resumed = meter.resumedSteps()
                if resumed > 0 {
                    let line = "g0 vault resumed pair=\(trial.pair) steps=\(resumed)\n"
                    try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
                }
                if let transition = guardTransition, transition.session == pulse.session,
                    result.steps.contains(where: { $0.startMs >= result.keyDownMs })
                {
                    let before = meter.milliseconds(at: transition.before)
                    let after = meter.milliseconds(at: transition.after)
                    let beforeGuard = result.steps.filter { $0.startMs >= result.keyDownMs && $0.startMs < before }
                        .count
                    let afterGuard = result.steps.filter { $0.startMs >= after }.count
                    let duringGuard = result.steps.filter { $0.startMs >= before && $0.startMs < after }.count
                    let message =
                        "g0 vault guard pair=\(trial.pair) keyDownMs=\(result.keyDownMs) "
                        + "startedClosingMs=\(before) closedMs=\(after) "
                        + "lateBefore=\(beforeGuard) lateDuring=\(duringGuard) lateAfter=\(afterGuard)\n"
                    try FileHandle.standardOutput.write(contentsOf: Data(message.utf8))
                }
                for message in meter.stepDiagnostics(pair: trial.pair, keyDown: result.keyDownMs) {
                    try FileHandle.standardOutput.write(contentsOf: Data(message.utf8))
                }
                for wait in meter.writerWaits() {
                    let summary = "g0 vault writer wait pair=\(trial.pair) condition=\(result.condition)"
                    let cause: String
                    switch wait.cause {
                    case .storeGate(let owner, let phase, let writing, _, let admission):
                        let phaseName = phase.map { String(describing: $0) } ?? "none"
                        let admissionMs = SpinShared.milliseconds(admission)
                        cause =
                            "storeGate holder=\(owner) phase=\(phaseName) runningWrite=\(writing)"
                            + " admissionMs=\(admissionMs)"
                    case .databaseBusy: cause = "databaseBusy"
                    }
                    let detail = "stage=\(wait.stage) cause=\(cause)"
                    let timing = "fromKeyDownMs=\(Int((wait.timeMs - result.keyDownMs).rounded()))"
                    let end = "fromSettledMs=\(Int((wait.timeMs - result.settledMs).rounded()))"
                    let line = "\(summary) \(detail) \(timing) \(end)\n"
                    try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
                }
                try await load.store.discardDictation(id: pulse.session)
                try await ContinuousClock().sleep(until: gapEnd)
            }
        }

        private struct VaultPulse {
            let session: UUID
            let keyDown: ContinuousClock.Instant
            let outcome: DictationOutcome
            let insertionMs: Int?
        }

        private static func nextVaultPulse(
            _ signals: inout AsyncStream<DictationSignal>.Iterator
        ) async throws -> VaultPulse {
            var pressed: (UUID, ContinuousClock.Instant)?
            while let signal = await signals.next(isolation: #isolation) {
                switch signal {
                case .keyDown(let session, let uptime):
                    let now = DispatchTime.now().uptimeNanoseconds
                    let elapsed = Int64(clamping: now >= uptime ? now - uptime : 0)
                    pressed = (session, .now - .nanoseconds(elapsed))
                case .settled(let session, let outcome, let milliseconds, _, _):
                    guard let pressed, pressed.0 == session else { throw Failure.signalsEnded }
                    return VaultPulse(session: session, keyDown: pressed.1, outcome: outcome, insertionMs: milliseconds)
                }
            }
            throw Failure.signalsEnded
        }

        /// Holds Fn for `duration`, checking the G0 Target window before the press and again before the release
        /// (#174). A refusal throws before the press, or with the key still held so the trial is never released into
        /// a window the run does not own; the run then fails with the refusal's reason.
        static func hold(
            _ keys: FixtureKeySource, for duration: Duration, refusal: () -> G0TargetRefusal?
        ) async throws {
            if let refusal = refusal() { throw refusal }
            keys.press()
            try await Task.sleep(for: duration)
            if let refusal = refusal() { throw refusal }
            keys.release()
        }

        /// Waits until a Parakeet engine and the cleanup model are ready, asking the service once a second.
        private func waitForModels() async throws {
            let deadline = ContinuousClock.now + .seconds(180)
            while true {
                if let status = try? await speech.prepare(),
                    [SpeechEngineID.ultra, .parakeetV2].contains(where: { status.engines[$0] == .ready }),
                    status.cleanup == .ready
                {
                    return
                }
                guard ContinuousClock.now < deadline else { throw Failure.modelsNotReady }
                try await Task.sleep(for: .seconds(1))
            }
        }

        /// The run's only target is the G0 Target window: the frontmost app the controller sees is Halo and its text
        /// view is the field, so no trial types into another app. A trial also runs only while that window really is
        /// the frontmost app's key window (`hold`), so a refused activation stops the run instead (#174).
        private func makeController(
            defaults: UserDefaults, history: DictationHistorySink = .none
        ) -> DictationController {
            let accessibility = LiveAccessibilityClient()
            let clock = SystemInsertionClock()
            let ownWindow = OwnWindowText(pid: ProcessInfo.processInfo.processIdentifier) {
                [textView = target.textView] in
                textView
            }
            let ownApp = FrontmostApp(
                pid: ownWindow.pid, bundleID: Bundle.main.bundleIdentifier, name: target.window.title, bundleURL: nil)
            return DictationController(
                DictationController.Dependencies(
                    source: keys,
                    hotkeys: { _ in G0NoHotkeys() },
                    shortcuts: .fixed(),
                    settings: DictationSettings(defaults: defaults, globe: { .doNothing }),
                    capture: capture,
                    microphoneAccess: { .granted },
                    inputs: { InputEnvironment.current() },
                    transcriber: .live(speech),
                    cleaner: .live(speech),
                    cleanupSettings: CleanupSettings(defaults: defaults),
                    lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled },
                    inserter: .live(
                        sourceBundleID: Bundle.main.bundleIdentifier ?? "", accessibility: accessibility,
                        ownWindow: ownWindow),
                    accessibility: accessibility,
                    scope: ControlPermission.liveScope,
                    trusted: ControlPermission.trusted(forBundleID:),
                    frontmost: { ownApp },
                    isActive: { NSApp.isActive },
                    voiceOverRunning: { false },
                    announcer: .silent(clock: clock),
                    clock: clock,
                    history: history,
                    personalization: PersonalizationSettings(defaults: defaults),
                    commonWords: SpellCheckerCommonWords()))
        }

        private static func nextSettled(
            _ signals: inout AsyncStream<DictationSignal>.Iterator
        ) async throws -> (outcome: DictationOutcome, milliseconds: Int?, cleanupModel: String?) {
            while let signal = await signals.next(isolation: #isolation) {
                if case .settled(_, let outcome, let milliseconds, _, let cleanupModel) = signal {
                    return (outcome, milliseconds, cleanupModel)
                }
            }
            throw Failure.signalsEnded
        }
    }

    /// No session keys: the run never presses Escape or Space, and Carbon registrations would reach the whole session.
    final class G0NoHotkeys: HotkeyRegistering {
        func register(_ key: SessionHotkey) -> Bool { true }
        func unregister(_ key: SessionHotkey) {}
    }
#endif
