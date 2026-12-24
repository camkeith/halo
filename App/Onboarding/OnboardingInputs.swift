import Foundation
import HaloCore
import HaloPlatform
import HaloUI

/// Everything the onboarding window shows, as values (design.md D12 "Injection"). `OnboardingModel.makeState` maps
/// it to the view state; the model, the snapshot fixtures and the state tests all use that one mapping.
struct OnboardingInputs: Equatable {
    var step: OnboardingStep
    var report: HealthReport
    var skipped: Set<OnboardingStep> = []
    /// The name macOS shows in its lists (D13).
    var appName = "Halo"
    /// The system Microphone alert is up.
    var requestingMicrophone = false
    var typingRequested = false
    /// Halo came back from a pane it opened and the typing or Input Monitoring check still read off `staleDelay`
    /// later (D5 "Known caches").
    var stale = false
    var microphoneCheck: MicrophoneCheck.Result = .listening
    /// The capture found no usable input device (D10).
    var captureHasNoDevice = false
    /// The capture did not start on a present device; the step reads as no sound until a retry succeeds (D10).
    var captureFailed = false
    /// The live input level in dBFS.
    var level = MicrophoneCapture.floor
    /// The Microphone step's level verdict, nil before one exists (onboarding-live-mark D6).
    var levelVerdict: LevelVerdict?
    var tryPhase: TryPhase = .ready
    /// Try it's language, the stored dictation language (add-dictation D12).
    var language: DictationLanguage = .en
    /// The fastest Try it latency in seconds, once a test ran.
    var fastestTest: Double?
    /// The Any app step's phase from its reducer, before the permission and engine checks (add-dictation D12).
    var anywherePhase: AnywherePhase = .ready
    /// Why no engine serves the dictation language now; nil when one does.
    var anywhereWait: WaitReason?
    /// What the Any app step proved, for its primary action and the Complete row.
    var anywhereResult: AnywhereStep.Result?
    /// The key the copy names (add-onboarding-shortcuts D20). While VoiceOver runs this is the available key:
    /// Fn, Right Option or Right Command stay, and a reserved Control and Option key stays here so
    /// `dictationKeyBlockedByVoiceOver` can replace the hold instruction (issue #134).
    var dictationKey: DictationKey = .fn
    var voiceOver = false
    /// The input devices for the Microphone step's picker; nil hides it.
    var environment: InputEnvironment?
    var microphone: MicrophoneSelection = .automatic
    /// The chosen device's last known name, for the missing-device line.
    var microphoneName: String?
    var ledger: [LedgerRow] = []
    /// The engine dictation uses in place of a failed speech model, by model id (add-model-self-test D8, D9).
    var routedAround: [String: String] = [:]
    var modelDownloadsOffline = false
    /// Tier defaults among the models the registry can download. Empty hides the recommendation line.
    var recommendedIDs: Set<String> = []
    /// False when `hw.memsize` could not be read.
    var memoryKnown = true
    var animateTurn = false
    /// The shortcut sheet for the instructed key (add-onboarding-shortcuts D10), read by the Shortcuts step and
    /// Complete's "Your shortcuts" block.
    var sheet: ShortcutSheet?
    /// The Shortcuts step's live values; nil off the step.
    var shortcuts: ShortcutsInputs?
    /// Complete's "Open Halo at login" checkbox (add-startup-setting D2).
    var openAtLogin = false

    var dictationKeyBlockedByVoiceOver: Bool { voiceOver && dictationKey == .controlOption }
}

/// The Shortcuts step's live values (add-onboarding-shortcuts D3, D5 to D8): the stored key, the practice's keys,
/// marks and rehearsal bar, the chord conflicts, VoiceOver and the open recorder.
struct ShortcutsInputs: Equatable {
    /// The stored dictation key: the selected card.
    var selectedKey: DictationKey
    var keysDown: Set<DictationKey> = []
    /// Sheet row ids whose chord is held.
    var chordsDown: Set<String> = []
    var practiced: Set<String> = []
    var emphasized: Set<String> = []
    var conflicts: [ShortcutAction: ShortcutConflict] = [:]
    var voiceOver = false
    /// The action whose recorder is open.
    var recording: ShortcutAction?
    var demo: ShortcutsDemoPhase?
    var bar = FloatingBarModel.hidden
}

extension OnboardingModel {
    /// The pure state builder (design.md D12, D13).
    static func makeState(_ inputs: OnboardingInputs) -> OnboardingViewState {
        let report = inputs.report
        let flow = OnboardingFlow.steps(regime: report.regime, scope: report.scope, skipped: inputs.skipped)
        let noDevice = inputs.captureHasNoDevice || report.inputDevice == nil
        let resolution = resolution(inputs)
        let device = resolution?.device ?? report.inputDevice
        return OnboardingViewState(
            currentStep: inputs.step,
            numberedSteps: flow.filter { $0 != .welcome && $0 != .complete },
            skippedSteps: inputs.skipped,
            typingListName: report.regime.typingListName,
            protectionOverride: report.regime == .protectionOverride, typingScope: SettingsInputs.typing(report.scope),
            appName: inputs.appName,
            permission: permission(inputs),
            microphonePhase: noDevice
                ? .noDevice : inputs.captureFailed ? .noSound : microphonePhase(inputs.microphoneCheck),
            deviceName: device?.name,
            bluetoothInput: device?.isBluetooth ?? false,
            level: inputs.level,
            levelVerdict: inputs.levelVerdict,
            tryPhase: tryPhase(inputs),
            languages: TryItSession.languages.map { LanguageOption(id: $0.language.rawValue, name: $0.name) },
            language: inputs.language.rawValue,
            globeKey: GlobeKey(rawValue: report.globe.rawValue) ?? .systemDefault,
            anywherePhase: anywherePhase(inputs),
            anywhereDone: inputs.anywhereResult != nil,
            dictationKey: inputs.dictationKey.displayName,
            dictationKeyBlockedByVoiceOver: inputs.dictationKeyBlockedByVoiceOver,
            microphoneChoice: microphoneChoice(inputs, resolution: resolution),
            ledger: inputs.ledger,
            modelDownloadsOffline: inputs.modelDownloadsOffline,
            recommendedIDs: inputs.recommendedIDs,
            memoryKnown: inputs.memoryKnown,
            completion: completion(inputs),
            guideLines: guideLines(inputs),
            animateTurn: inputs.animateTurn,
            shortcuts: shortcutsState(inputs),
            completionSheet: inputs.sheet,
            openAtLogin: inputs.openAtLogin
        )
    }

    /// The Shortcuts step (add-onboarding-shortcuts D3, D5 to D8): nil off the step or without a sheet.
    private static func shortcutsState(_ inputs: OnboardingInputs) -> ShortcutsStepState? {
        guard inputs.step == .shortcuts, let sheet = inputs.sheet, let step = inputs.shortcuts else { return nil }
        typealias Key = ShortcutsStepState.Key
        let report = inputs.report
        return ShortcutsStepState(
            selectedKey: Key(rawValue: step.selectedKey.rawValue) ?? .fn,
            instructedKey: Key(rawValue: inputs.dictationKey.rawValue),
            sheet: sheet,
            keysDown: Set(step.keysDown.compactMap { Key(rawValue: $0.rawValue) }),
            chordsDown: step.chordsDown,
            practiced: step.practiced,
            emphasized: step.emphasized,
            chordConflicts: Dictionary(
                uniqueKeysWithValues: step.conflicts.compactMap { action, conflict in
                    ShortcutsStepState.ChordConflict(rawValue: conflict.rawValue).map { (action.rawValue, $0) }
                }),
            globe: GlobeKey(rawValue: report.globe.rawValue) ?? .systemDefault,
            globeGuideLines: SystemSettingsPane.keyboard.guideLines(regime: report.regime, appName: inputs.appName),
            voiceOver: step.voiceOver,
            recording: step.recording?.rawValue,
            demo: step.demo,
            bar: step.bar)
    }

    /// The device the step captures from, by the microphone setting (add-dictation D6, D12); nil without devices.
    private static func resolution(_ inputs: OnboardingInputs) -> MicrophoneSelection.Resolution? {
        guard let environment = inputs.environment else { return nil }
        return inputs.microphone.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed,
            lastKnownName: inputs.microphoneName)
    }

    /// The Microphone step's picker, as Settings shows it (add-dictation D12).
    private static func microphoneChoice(
        _ inputs: OnboardingInputs, resolution: MicrophoneSelection.Resolution?
    ) -> MicrophoneChoice {
        guard let environment = inputs.environment, let resolution else { return MicrophoneChoice() }
        let automatic = MicrophoneSelection.automatic.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed)
        let selected: String? =
            switch inputs.microphone {
            case .automatic: nil
            case .device(let uid): uid
            }
        return MicrophoneChoice(
            devices: SettingsInputs.devices(environment.devices), selected: selected,
            automaticDevice: automatic.device?.name,
            note: SettingsInputs.note(resolution, defaultInput: environment.defaultInput))
    }

    /// The Any app phase after the checks that block a dictation: listening, then the Microphone, then an engine
    /// for the language (add-dictation D12). They replace only ready and not noticed, never an outcome.
    static func anywherePhase(_ inputs: OnboardingInputs) -> AnywherePhase {
        let phase = inputs.anywherePhase
        guard phase == .ready || phase == .notNoticed else { return phase }
        let report = inputs.report
        guard report.hotkeyReady else { return .hotkeyOff }
        switch report.microphone {
        case .granted: break
        case .notDetermined: return .microphoneNeeded(denied: false)
        case .denied, .restricted: return .microphoneNeeded(denied: true)
        }
        if let wait = inputs.anywhereWait { return .waitingForModel(wait) }
        if phase == .notNoticed && inputs.dictationKeyBlockedByVoiceOver { return .ready }
        return phase
    }

    private static func microphonePermission(_ inputs: OnboardingInputs) -> PermissionPhase {
        switch inputs.report.microphone {
        case .granted: .granted
        case .denied, .restricted: .denied
        case .notDetermined: inputs.requestingMicrophone ? .waiting : .notRequested
        }
    }

    private static func permission(_ inputs: OnboardingInputs) -> PermissionPhase {
        let report = inputs.report
        switch inputs.step {
        case .microphone, .tryIt, .anywhere:
            return microphonePermission(inputs)
        case .typing:
            switch report.scope {
            case .full: return .granted
            case .chosenAppsOnly: return .chosenAppsOnly
            case .notGranted: return inputs.stale ? .stale : .notRequested
            }
        case .hotkey:
            if report.hotkeyReady { return .granted }
            return inputs.stale ? .stale : .notRequested
        case .welcome, .shortcuts, .complete:
            return .notRequested
        }
    }

    private static func microphonePhase(_ result: MicrophoneCheck.Result) -> MicrophonePhase {
        switch result {
        case .listening: .listening
        case .heard: .heard
        case .noSound: .noSound
        }
    }

    /// Try it asks for the Microphone itself when it is missing, so the step is never dead (D10 "Readiness").
    private static func tryPhase(_ inputs: OnboardingInputs) -> TryPhase {
        let microphone = inputs.report.microphone
        guard inputs.step == .tryIt else { return inputs.tryPhase }
        if microphone == .granted {
            if inputs.tryPhase == .noInputDevice, inputs.captureFailed, inputs.report.inputDevice != nil {
                return .inputFailed
            }
            return inputs.tryPhase
        }
        return .microphoneNeeded(denied: microphone == .denied || microphone == .restricted)
    }

    /// The written path to the pane the step's primary action opens (D5 "Broken anchors"); empty when the action
    /// opens no pane.
    private static func guideLines(_ inputs: OnboardingInputs) -> [String] {
        let regime = inputs.report.regime
        let name = inputs.appName
        if inputs.step == .anywhere {
            switch anywherePhase(inputs) {
            case .hotkeyOff, .notNoticed:
                return SystemSettingsPane.inputMonitoring.guideLines(regime: regime, appName: name)
            case .microphoneNeeded(denied: true):
                return SystemSettingsPane.microphone.guideLines(regime: regime, appName: name)
            default:
                return []
            }
        }
        switch (inputs.step, permission(inputs)) {
        case (.microphone, .denied), (.tryIt, .denied):
            return SystemSettingsPane.microphone.guideLines(regime: regime, appName: name)
        case (.typing, _) where regime == .protectionOverride && (HaloEdition.isAppStore || !inputs.typingRequested):
            return []
        case (.typing, .chosenAppsOnly), (.typing, .granted), (.hotkey, .granted):
            return []
        case (.typing, _):
            return SystemSettingsPane.typing.guideLines(regime: regime, appName: name)
        case (.hotkey, _):
            return SystemSettingsPane.inputMonitoring.guideLines(regime: regime, appName: name)
        default:
            return []
        }
    }

    /// The Complete rows (D13): the permissions, the "Your shortcuts" block with the key listener's status
    /// (add-onboarding-shortcuts D9), each model's hallmark or state, and the fastest test when one ran. A skipped
    /// typing or Input Monitoring step reads as information, not a problem, because it raises no attention later
    /// (D5 "Skip").
    private static func completion(_ inputs: OnboardingInputs) -> [CompletionRow] {
        let report = inputs.report
        let microphone: CompletionRow =
            switch report.microphone {
            case .granted: CompletionRow(name: "Microphone", value: "Allowed", kind: .status(.ready))
            case .notDetermined:
                CompletionRow(
                    name: "Microphone", value: PermissionPhase.notRequested.valueText, kind: .status(.attention))
            case .denied, .restricted:
                CompletionRow(name: "Microphone", value: PermissionPhase.denied.valueText, kind: .status(.problem))
            }
        let typingOff: HealthStatus = inputs.skipped.contains(.typing) ? .info : .attention
        let typing: CompletionRow =
            switch report.scope {
            case .full where HaloEdition.isAppStore:
                CompletionRow(name: "Pasting", value: PermissionPhase.granted.valueText, kind: .status(.ready))
            case .notGranted where HaloEdition.isAppStore:
                CompletionRow(name: "Pasting", value: "Clipboard only", kind: .status(.info))
            case .full: CompletionRow(name: "Typing", value: "Every app", kind: .status(.ready))
            case .chosenAppsOnly: CompletionRow(name: "Typing", value: "Chosen apps only", kind: .status(.ready))
            case .notGranted: CompletionRow(name: "Typing", value: "Clipboard only", kind: .status(typingOff))
            }
        let listenerOff: HealthStatus = inputs.skipped.contains(.hotkey) ? .info : .attention
        let shortcuts: CompletionRow
        if !report.hotkeyReady {
            shortcuts = CompletionRow(name: ShortcutsSummary.title, value: "Off", kind: .shortcuts(listenerOff))
        } else if inputs.dictationKeyBlockedByVoiceOver {
            shortcuts = CompletionRow(
                name: ShortcutsSummary.title, value: "VoiceOver conflict", kind: .shortcuts(.attention))
        } else {
            shortcuts = CompletionRow(name: ShortcutsSummary.title, value: "Ready", kind: .shortcuts(.ready))
        }
        let fastest = inputs.fastestTest.map {
            CompletionRow(name: "Fastest test", value: String(format: "%.2f s", $0), kind: .figure)
        }
        let anywhere: CompletionRow =
            switch inputs.anywhereResult {
            case .tested(let seconds?):
                CompletionRow(
                    name: "Any app", value: "Tested · \(String(format: "%.2f", seconds)) s", kind: .status(.ready))
            case .tested(nil): CompletionRow(name: "Any app", value: "Tested", kind: .status(.ready))
            case .copied:
                CompletionRow(
                    name: "Any app", value: HaloEdition.isAppStore ? "Copied" : "Copied, not typed",
                    kind: .status(.info))
            case nil: CompletionRow(name: "Any app", value: "Not tried", kind: .status(.info))
            }
        return [microphone, typing, shortcuts]
            + inputs.ledger.map { $0.completionRow(routedTo: inputs.routedAround[$0.id]) } + [fastest].compactMap { $0 }
            + [anywhere]
    }
}
