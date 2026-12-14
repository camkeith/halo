#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloModels
    import HaloPlatform
    import HaloUI

    /// Fixed onboarding, Settings guide and Diagnostics windows for `make snapshots` and the window tests
    /// (design.md D15). Each window comes from fixed `OnboardingInputs` or `DiagnosticsInputs` passed through the real
    /// state mapping, with no-op actions; nothing live runs (no probes, timers, audio or services). Fixed content only,
    /// never user data.
    @MainActor
    enum OnboardingFixtures {
        // MARK: Windows

        static func window(_ inputs: OnboardingInputs) -> NSWindow {
            OnboardingWindowController.makeWindow(
                state: OnboardingModel.makeState(inputs), actions: OnboardingActions())
        }

        static func diagnosticsWindow(_ inputs: DiagnosticsInputs) -> NSWindow {
            DiagnosticsWindowController.makeWindow(
                state: DiagnosticsInputs.makeState(inputs), actions: DiagnosticsActions())
        }

        /// The real guide panel, showing `pane`'s written path, or Allowed with Back to Halo.
        static func guide(_ pane: SystemSettingsPane, regime: PermissionRegime, allowed: Bool = false) -> NSWindow {
            let panel = SettingsGuidePanel(anchorWindow: nil)
            panel.show(pane: pane, regime: regime)
            if allowed { panel.markAllowed() }
            return panel
        }

        // MARK: Reports

        static let builtIn = InputDevice(
            name: "Built-in Microphone", uid: "BuiltInMicrophoneDevice", transport: .builtIn)
        static let airPods = InputDevice(name: "AirPods Pro", uid: "AirPodsPro:input", transport: .bluetooth)

        /// A report from fake probes; by default macOS 26.1 with nothing granted yet and the Globe key on Do Nothing.
        static func report(
            major: Int = 26, minor: Int = 1, microphone: MicrophoneAccess = .notDetermined,
            device: InputDevice? = builtIn, trusted: Bool = false, allApps: Bool = true, inputMonitoring: Bool = false,
            fnUsage: Int? = 0, secureInputHolder: String? = nil
        ) -> HealthReport {
            let protectionOverride = major > 27 || (major == 27 && minor >= 3)
            return HealthReport.check(
                PermissionProbes(
                    microphone: { microphone }, inputDevice: { device }, accessibilityTrusted: { trusted },
                    allAppsTrusted: { protectionOverride ? allApps : nil }, listenAccess: { inputMonitoring },
                    listenPreflight: { false }, postPreflight: { false }, fnUsage: { fnUsage },
                    secureInput: { secureInputHolder != nil }, pasteboard: { .default },
                    secureInputHolder: { secureInputHolder }),
                facts: SystemFacts(
                    osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0),
                    signature: .certificate))
        }

        /// Everything granted on macOS 26.1.
        static var granted: HealthReport { report(microphone: .granted, trusted: true) }

        // MARK: Ledger (design.md D8)

        static let ultra = ModelRegistry.parakeetUltra
        static let s1Mini = ModelRegistry.s1MiniQ4KM
        static let storeFolder = URL(filePath: "/Models")

        static func row(
            _ spec: ModelSpec, _ readiness: ModelReadiness?, consent: Bool = true,
            check: ModelCheckPhase? = .passed(milliseconds: nil, engine: nil), route: CheckRoute = .none
        ) -> LedgerRow {
            LedgerRow.make(spec: spec, readiness: readiness, consent: consent, meter: nil, check: check, route: route)
        }

        /// A download at a fixed 38.2 MB/s, with the time left that rate gives.
        static func downloadingRow(_ spec: ModelSpec, completed: Int64) -> LedgerRow {
            let rate = 38_200_000.0
            return LedgerRow(
                id: spec.id, name: spec.displayName,
                phase: .downloading(
                    completed: completed, total: spec.totalBytes, bytesPerSecond: rate,
                    secondsLeft: Double(spec.totalBytes - completed) / rate))
        }

        /// 412.3 of 632.2 MB at 38.2 MB/s, 0:06 left.
        static var ultraDownloading: LedgerRow { downloadingRow(ultra, completed: 412_300_000) }

        // Model checks on this Mac (add-model-self-test D8, D15). A running check began 7 s ago, so its row shows
        // the travelling segment and the elapsed timer; snapshots draw the segment frozen at its first frame.
        static let v2 = ModelRegistry.parakeetV2
        static var checkStart: Date { Date() - 7 }

        static func checked(_ spec: ModelSpec, _ check: ModelCheckPhase, route: CheckRoute = .none) -> LedgerRow {
            row(spec, .ready(storeFolder), check: check, route: route)
        }

        static var ultraQueued: LedgerRow { checked(ultra, .queued) }
        static var ultraChecking: LedgerRow { checked(ultra, .checking(since: checkStart)) }
        static var ultraPassed: LedgerRow { checked(ultra, .passed(milliseconds: 70, engine: .ultra)) }
        static var s1MiniQueued: LedgerRow { checked(s1Mini, .queued) }
        static var s1MiniChecking: LedgerRow { checked(s1Mini, .checking(since: checkStart)) }
        static var s1MiniPassed: LedgerRow { checked(s1Mini, .passed(milliseconds: 190, engine: nil)) }
        static var v2Checking: LedgerRow { checked(v2, .checking(since: checkStart)) }
        static var v2Passed: LedgerRow { checked(v2, .passed(milliseconds: 90, engine: .parakeetV2)) }

        /// Parakeet Ultra's check failed with `failure`; `route` is what dictation does about it (D9).
        static func ultraCheckFailed(_ failure: ModelSelfTestFailure, route: CheckRoute = .none) -> LedgerRow {
            checked(ultra, .failed(failure), route: route)
        }

        static var ultraEngineFailed: LedgerRow { ultraCheckFailed(.loadFailed) }

        static var ultraDownloadFailed: LedgerRow {
            row(ultra, .failed(.download(description: "offline")))
        }

        static var notDownloaded: [LedgerRow] { [row(ultra, nil, consent: false), row(s1Mini, nil, consent: false)] }
        static var downloading: [LedgerRow] { [ultraDownloading, row(s1Mini, nil)] }
        static var verifying: [LedgerRow] { [row(ultra, .verifying), row(s1Mini, nil)] }
        static var checking: [LedgerRow] { [ultraChecking, s1MiniQueued] }
        static var ready: [LedgerRow] { [ultraPassed, s1MiniPassed] }
        static var failed: [LedgerRow] { [ultraDownloadFailed, row(s1Mini, nil)] }
        /// Ultra didn't pass; Parakeet v2 passed, so dictation routes around Ultra to it.
        static var checkFailedFallbackPassed: [LedgerRow] {
            [
                ultraCheckFailed(.transcriptMismatch, route: .routed(engine: .parakeetV2, seconds: 0.09)),
                s1MiniPassed, v2Passed,
            ]
        }
        /// Ultra couldn't start and nothing later passed: "Use Apple Speech" with Check Again.
        static var checkFailedApple: [LedgerRow] {
            [ultraCheckFailed(.loadFailed, route: .offer(.appleSpeech)), s1MiniPassed]
        }
        /// Ultra didn't pass and no fallback is available: Check Again only.
        static var checkFailedNoFallback: [LedgerRow] { [ultraCheckFailed(.transcriptMismatch), s1MiniPassed] }
        /// "Use Apple Speech" was pressed: its check runs on Ultra's failed row.
        static var fallbackChecking: [LedgerRow] {
            [
                ultraCheckFailed(
                    .transcriptMismatch, route: .fallbackChecking(engine: .appleSpeech, since: checkStart)),
                s1MiniPassed,
            ]
        }
        /// Ultra and the Apple Speech fallback both failed.
        static var fallbackFailed: [LedgerRow] {
            [ultraCheckFailed(.transcriptMismatch, route: .alsoFailed(.appleSpeech)), s1MiniPassed]
        }
        /// S1-mini didn't pass, so cleanup stays on the rules (D10).
        static var cleanupCheckFailed: [LedgerRow] { [ultraPassed, checked(s1Mini, .failed(.cleanupFailed))] }

        // MARK: Onboarding inputs (design.md D13, D15)

        /// The fixture meter level in dBFS.
        static let level = -18.0
        static let transcript = "Hello from Halo."
        static let latency = 0.07

        static func inputs(
            _ step: OnboardingStep, _ report: HealthReport, ledger: [LedgerRow] = downloading,
            configure: (inout OnboardingInputs) -> Void = { _ in }
        ) -> OnboardingInputs {
            var inputs = OnboardingInputs(step: step, report: report, level: level, ledger: ledger)
            configure(&inputs)
            return inputs
        }

        static var welcome: OnboardingInputs { inputs(.welcome, report(), ledger: notDownloaded) }
        static var microphone: OnboardingInputs { inputs(.microphone, report()) }
        static var microphoneWaiting: OnboardingInputs {
            inputs(.microphone, report()) { $0.requestingMicrophone = true }
        }
        /// The built-in microphone as the default input, the only device.
        static let builtInOnly = InputEnvironment(defaultInput: builtIn, devices: [builtIn], lidClosed: false)

        static var microphoneGranted: OnboardingInputs {
            inputs(.microphone, report(microphone: .granted)) {
                $0.microphoneCheck = .heard
                $0.environment = builtInOnly
            }
        }
        /// Nothing heard for 5 s, so the meter rests at the floor.
        static var microphoneNoSound: OnboardingInputs {
            inputs(.microphone, report(microphone: .granted)) {
                $0.microphoneCheck = .noSound
                $0.level = MicrophoneCapture.floor
                $0.environment = builtInOnly
            }
        }
        /// The live mark and the level verdict while the check listens (onboarding-live-mark D6, D13).
        static func microphoneListening(level: Double, verdict: LevelVerdict) -> OnboardingInputs {
            inputs(.microphone, report(microphone: .granted)) {
                $0.microphoneCheck = .listening
                $0.level = level
                $0.levelVerdict = verdict
                $0.environment = builtInOnly
            }
        }
        static var microphoneQuiet: OnboardingInputs { microphoneListening(level: -45, verdict: .tooQuiet) }
        static var microphoneGood: OnboardingInputs { microphoneListening(level: -24, verdict: .good) }
        static var microphoneLoud: OnboardingInputs { microphoneListening(level: -8, verdict: .tooLoud) }
        /// Heard while too loud: the step holds and the row says Too loud, never Heard you.
        static var microphoneHeardLoud: OnboardingInputs {
            var inputs = microphoneLoud
            inputs.microphoneCheck = .heard
            return inputs
        }
        /// No sound after a quiet verdict: only the no-sound line shows.
        static var microphoneNoSoundQuiet: OnboardingInputs {
            var inputs = microphoneListening(level: -80, verdict: .tooQuiet)
            inputs.microphoneCheck = .noSound
            return inputs
        }
        static var microphoneNoDevice: OnboardingInputs {
            inputs(.microphone, report(microphone: .granted, device: nil)) { $0.level = MicrophoneCapture.floor }
        }
        /// AirPods are the default input; Automatic uses the built-in microphone (add-dictation D6, D12).
        static var microphoneBluetooth: OnboardingInputs {
            inputs(.microphone, report(microphone: .granted, device: airPods)) {
                $0.environment = InputEnvironment(defaultInput: airPods, devices: [builtIn, airPods], lidClosed: false)
            }
        }
        static var microphoneDenied: OnboardingInputs { inputs(.microphone, report(microphone: .denied)) }

        static var typingMacOS26: OnboardingInputs { inputs(.typing, report(microphone: .granted)) }
        static var typingMacOS27: OnboardingInputs {
            inputs(.typing, report(major: 27, minor: 0, microphone: .granted))
        }
        /// On 27.3 Input Monitoring comes before typing, so it is already allowed here.
        static var typingMacOS273: OnboardingInputs {
            inputs(.typing, report(major: 27, minor: 3, microphone: .granted, inputMonitoring: true))
        }
        static var typingChosenApps: OnboardingInputs {
            inputs(
                .typing,
                report(
                    major: 27, minor: 3, microphone: .granted, trusted: true, allApps: false, inputMonitoring: true))
        }
        static var typingStale: OnboardingInputs { inputs(.typing, report(microphone: .granted)) { $0.stale = true } }
        static var hotkeyMacOS273: OnboardingInputs {
            inputs(.hotkey, report(major: 27, minor: 3, microphone: .granted))
        }
        static var hotkeyTypingSkipped: OnboardingInputs {
            inputs(.hotkey, report(microphone: .granted)) { $0.skipped = [.typing] }
        }
        static var hotkeyStale: OnboardingInputs {
            inputs(.hotkey, report(microphone: .granted)) {
                $0.skipped = [.typing]
                $0.stale = true
            }
        }

        static func tryIt(
            _ phase: TryPhase, ledger: [LedgerRow] = ready, report: HealthReport = granted
        ) -> OnboardingInputs {
            inputs(.tryIt, report, ledger: ledger) { $0.tryPhase = phase }
        }

        /// The Microphone step was skipped.
        static var tryMicrophoneNeeded: OnboardingInputs {
            var inputs = tryIt(.ready, report: report(trusted: true))
            inputs.skipped = [.microphone]
            return inputs
        }
        static var tryWaitingForModel: OnboardingInputs {
            tryIt(.waitingForModel(.downloading), ledger: downloading)
        }
        static var tryModelFailed: OnboardingInputs { tryIt(.waitingForModel(.downloadFailed), ledger: failed) }
        /// Download Later on Welcome, then Try it: the primary downloads the models.
        static var tryNotDownloaded: OnboardingInputs {
            tryIt(.waitingForModel(.notDownloaded), ledger: notDownloaded)
        }
        static var tryEngineFailed: OnboardingInputs {
            tryIt(
                .waitingForModel(.engineFailed(engine: ultra.displayName, failure: .couldNotStart)),
                ledger: [ultraEngineFailed, row(s1Mini, .ready(storeFolder))])
        }
        static var tryReady: OnboardingInputs { tryIt(.ready) }
        /// The Microphone is allowed but no input device is connected.
        static var tryNoInputDevice: OnboardingInputs { tryIt(.noInputDevice) }
        /// The Globe key preference is absent, so it keeps its system default.
        static var tryGlobeAdvice: OnboardingInputs {
            tryIt(.ready, report: report(microphone: .granted, trusted: true, fnUsage: nil))
        }
        static var tryListening: OnboardingInputs { tryIt(.listening(level: level, elapsed: 2.4, handsFree: false)) }
        static var tryHandsFree: OnboardingInputs { tryIt(.listening(level: level, elapsed: 2.4, handsFree: true)) }
        /// The plate's own 150 ms re-step runs inside the snapshot's settle, so the PNG shows the streak (D13).
        static var tryWriting: OnboardingInputs { tryIt(.writing) }
        static var tryTooShort: OnboardingInputs { tryIt(.message(TryPhase.tooShortMessage)) }
        static var trySilence: OnboardingInputs { tryIt(.message(TryPhase.silenceMessage)) }
        static var tryError: OnboardingInputs { tryIt(.message(TryPhase.failureMessage)) }
        static var tryResult: OnboardingInputs {
            tryIt(
                .result(
                    text: transcript,
                    hallmark: TryPhase.hallmark(engine: SpeechEngineID.ultra.displayName, seconds: latency),
                    caption: nil))
        }
        /// A result S1-mini cleaned (add-dictation-cleanup D15): the spoken correction applied, the words as spoken
        /// under it, the hallmark naming both models and the time for transcription and cleanup.
        static var tryCleaned: OnboardingInputs {
            tryIt(
                .result(
                    text: "I need to send the report by Thursday.",
                    hallmark: TryPhase.hallmark(
                        engine: SpeechEngineID.ultra.displayName, cleanup: ModelRegistry.s1MiniQ4KM.displayName,
                        seconds: 0.18),
                    caption: nil, spoken: "um so I need to send the report by Wednesday actually Thursday"))
        }
        static var tryFallbackEngine: OnboardingInputs {
            let engine = SpeechEngineID.appleSpeech.displayName
            return tryIt(
                .result(
                    text: transcript, hallmark: TryPhase.hallmark(engine: engine, seconds: latency),
                    caption: TryPhase.fallbackCaption(engine: engine)),
                ledger: [ultraQueued, row(s1Mini, .ready(storeFolder))])
        }

        /// Try it waits while Parakeet Ultra's check runs on the plate (add-model-self-test D9).
        static var tryChecking: OnboardingInputs {
            tryIt(.waitingForModel(.loading(engine: ultra.displayName)), ledger: checking)
        }
        /// Parakeet v2 is chosen in Settings, so Try it waits for its check.
        static var tryWaitingV2: OnboardingInputs {
            tryIt(
                .waitingForModel(.loading(engine: v2.displayName)), ledger: [ultraPassed, s1MiniPassed, v2Checking])
        }
        /// Ultra didn't pass and Apple Speech is offered, so "Use Apple Speech" is Try it's primary action.
        static var tryCheckFailedFallback: OnboardingInputs {
            tryIt(
                .waitingForModel(.engineFailed(engine: ultra.displayName, failure: .didNotPass)),
                ledger: [ultraCheckFailed(.transcriptMismatch, route: .offer(.appleSpeech)), s1MiniPassed])
        }

        /// The ledger's states, shown on the Microphone step.
        static func ledger(_ rows: [LedgerRow]) -> OnboardingInputs { inputs(.microphone, report(), ledger: rows) }

        // MARK: Any app (add-dictation D12, D17)

        /// The fixture end of speech to insertion time in seconds.
        static let anywhereLatency = 0.28
        /// S1-mini cleaned the words, as it does once installed (add-dictation-cleanup D15), so the longest hallmark
        /// is the one reviewed in the step and in the guide panel's narrow column.
        static var anywhereHallmark: String {
            TryPhase.hallmark(
                engine: SpeechEngineID.ultra.displayName, cleanup: ModelRegistry.s1MiniQ4KM.displayName,
                seconds: anywhereLatency)
        }

        static func anywhere(
            _ phase: AnywherePhase, report: HealthReport = granted, ledger: [LedgerRow] = ready
        ) -> OnboardingInputs {
            inputs(.anywhere, report, ledger: ledger) { $0.anywherePhase = phase }
        }

        static var anywhereReady: OnboardingInputs { anywhere(.ready) }
        /// The Globe key keeps its system default, so the key is Control and Option.
        static var anywhereChord: OnboardingInputs {
            anywhere(.ready, report: report(microphone: .granted, trusted: true, fnUsage: nil))
        }
        static var anywhereListening: OnboardingInputs { anywhere(.listening(app: "Notes", elapsed: 2.4)) }
        static var anywhereWriting: OnboardingInputs { anywhere(.writing) }
        static var anywhereTyped: OnboardingInputs {
            var inputs = anywhere(.typed(app: "Notes", verified: true, hallmark: anywhereHallmark))
            inputs.anywhereResult = .tested(seconds: anywhereLatency)
            return inputs
        }
        /// A web editor that cannot be read back: landed, not verified.
        static var anywhereUnverified: OnboardingInputs {
            var inputs = anywhere(.typed(app: "Google Chrome", verified: false, hallmark: anywhereHallmark))
            inputs.anywhereResult = .tested(seconds: anywhereLatency)
            return inputs
        }
        /// Typing skipped, Fn through Input Monitoring: the words went to the clipboard.
        static var anywhereCopied: OnboardingInputs {
            var inputs = anywhere(.copied(app: "Notes"), report: report(microphone: .granted, inputMonitoring: true))
            inputs.skipped = [.typing]
            inputs.anywhereResult = .copied
            return inputs
        }
        /// The longest message: macOS 27.3 with chosen apps only, dictating into an app not on the list.
        static var anywhereMessage: OnboardingInputs {
            anywhere(
                .message(.appNotAllowed(app: "Microsoft Outlook")),
                report: report(
                    major: 27, minor: 3, microphone: .granted, trusted: true, allApps: false, inputMonitoring: true))
        }
        /// Typing and Fn skipped, so nothing hears the key in other apps.
        static var anywhereHotkeyOff: OnboardingInputs {
            var inputs = anywhere(.ready, report: report(microphone: .granted))
            inputs.skipped = [.typing, .hotkey]
            return inputs
        }
        static var anywhereNotNoticed: OnboardingInputs { anywhere(.notNoticed) }
        static var anywhereMicrophoneNeeded: OnboardingInputs {
            var inputs = anywhere(.ready, report: report(trusted: true))
            inputs.skipped = [.microphone]
            return inputs
        }
        static var anywhereWaitingForModel: OnboardingInputs {
            var inputs = anywhere(.ready, ledger: downloading)
            inputs.anywhereWait = .downloading
            return inputs
        }

        /// The real guide panel in its Any app mode, showing what the step's state gives it.
        static func anywherePanel(_ inputs: OnboardingInputs) -> NSWindow {
            let panel = SettingsGuidePanel(anchorWindow: nil)
            if let content = OnboardingModel.makeState(inputs).anywherePanel {
                panel.showAnywhere(content, backToHalo: {})
            }
            return panel
        }

        /// The chosen microphone is not connected, so Automatic's device captures and the line names the missing one.
        static var microphoneDeviceMissing: OnboardingInputs {
            inputs(.microphone, report(microphone: .granted)) {
                $0.microphoneCheck = .heard
                $0.environment = builtInOnly
                $0.microphone = .device(uid: "USBMicrophone:input")
                $0.microphoneName = "USB Microphone"
            }
        }

        static var complete: OnboardingInputs {
            inputs(.complete, granted, ledger: ready) {
                $0.fastestTest = latency
                $0.anywhereResult = .tested(seconds: anywhereLatency)
            }
        }
        /// S1-mini's check still runs when the user reaches Complete.
        static var completeCheckPending: OnboardingInputs {
            inputs(.complete, granted, ledger: [ultraPassed, s1MiniChecking]) {
                $0.fastestTest = latency
                $0.anywhereResult = .tested(seconds: anywhereLatency)
            }
        }
        static var completeClipboardOnly: OnboardingInputs {
            inputs(.complete, report(microphone: .granted), ledger: ready) {
                $0.skipped = [.typing, .hotkey]
                $0.fastestTest = latency
            }
        }
        /// Typing skipped and the Any app step copied instead of typing.
        static var completeCopied: OnboardingInputs {
            inputs(.complete, report(microphone: .granted, inputMonitoring: true), ledger: ready) {
                $0.skipped = [.typing]
                $0.fastestTest = latency
                $0.anywhereResult = .copied
            }
        }

        // MARK: Diagnostics inputs (design.md D11)

        /// 2026-12-03 14:02:31 UTC.
        static let checkedAt = Date(timeIntervalSince1970: 1_796_306_551)

        static var diagnostics: DiagnosticsInputs {
            DiagnosticsInputs(
                report: granted,
                readiness: [ultra.id: .ready(storeFolder), s1Mini.id: .ready(storeFolder)],
                speech: SpeechServiceStatus(
                    engines: [.ultra: .ready, .parakeetV2: .notInstalled], appleLanguages: [.en, .de]),
                speechAnswered: true, checkedAt: checkedAt)
        }

        /// Everything ready except S1-mini, which is verified on disk but the speech service could not load
        /// (add-dictation-cleanup D10): the state Settings' "AI cleanup could not start" row sends the user to.
        static var diagnosticsCleanupFailed: DiagnosticsInputs {
            var inputs = diagnostics
            inputs.speech?.cleanup = .failed(description: "load")
            return inputs
        }

        /// Microphone denied, typing off, Fn off, the Globe key on its default, S1-mini failed and Ultra loading.
        static var diagnosticsAttention: DiagnosticsInputs {
            DiagnosticsInputs(
                report: report(microphone: .denied, fnUsage: nil, secureInputHolder: "1Password"),
                readiness: [
                    ultra.id: .ready(storeFolder), s1Mini.id: .failed(.download(description: "offline")),
                ],
                speech: SpeechServiceStatus(
                    engines: [.ultra: .loading, .parakeetV2: .notInstalled], appleLanguages: [.en, .de]),
                speechAnswered: true, checkedAt: checkedAt)
        }
    }
#endif
