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
    var tryPhase: TryPhase = .ready
    /// Try it's language, in memory only (D10).
    var language: DictationLanguage = .en
    /// The fastest Try it latency in seconds, once a test ran.
    var fastestTest: Double?
    var ledger: [LedgerRow] = []
    var animateTurn = false
}

extension OnboardingModel {
    /// The pure state builder (design.md D12, D13).
    static func makeState(_ inputs: OnboardingInputs) -> OnboardingViewState {
        let report = inputs.report
        let flow = OnboardingFlow.steps(regime: report.regime, scope: report.scope, skipped: inputs.skipped)
        let noDevice = inputs.captureHasNoDevice || report.inputDevice == nil
        return OnboardingViewState(
            currentStep: inputs.step,
            numberedSteps: flow.filter { $0 != .welcome && $0 != .complete },
            skippedSteps: inputs.skipped,
            typingListName: report.regime.typingListName,
            protectionOverride: report.regime == .protectionOverride,
            appName: inputs.appName,
            permission: permission(inputs),
            microphonePhase: noDevice
                ? .noDevice : inputs.captureFailed ? .noSound : microphonePhase(inputs.microphoneCheck),
            deviceName: report.inputDevice?.name,
            bluetoothInput: report.inputDevice?.isBluetooth ?? false,
            level: inputs.level,
            tryPhase: tryPhase(inputs),
            languages: TryItSession.languages.map { LanguageOption(id: $0.language.rawValue, name: $0.name) },
            language: inputs.language.rawValue,
            globeKey: GlobeKey(rawValue: report.globe.rawValue) ?? .systemDefault,
            ledger: inputs.ledger,
            completion: completion(inputs),
            guideLines: guideLines(inputs),
            animateTurn: inputs.animateTurn
        )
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
        case .microphone, .tryIt:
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
        case .welcome, .complete:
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
        guard inputs.step == .tryIt, microphone != .granted else { return inputs.tryPhase }
        return .microphoneNeeded(denied: microphone == .denied || microphone == .restricted)
    }

    /// The written path to the pane the step's primary action opens (D5 "Broken anchors"); empty when the action
    /// opens no pane.
    private static func guideLines(_ inputs: OnboardingInputs) -> [String] {
        let regime = inputs.report.regime
        let name = inputs.appName
        switch (inputs.step, permission(inputs)) {
        case (.microphone, .denied), (.tryIt, .denied):
            return SystemSettingsPane.microphone.guideLines(regime: regime, appName: name)
        case (.typing, .chosenAppsOnly):
            return SystemSettingsPane.allAppsGuideLines(appName: name)
        case (.typing, .granted), (.hotkey, .granted):
            return []
        case (.typing, _):
            return SystemSettingsPane.typing.guideLines(regime: regime, appName: name)
        case (.hotkey, _):
            return SystemSettingsPane.inputMonitoring.guideLines(regime: regime, appName: name)
        default:
            return []
        }
    }

    /// The Complete rows (D13): the permissions, each model's hallmark or state, and the fastest test when one
    /// ran. A skipped typing or Fn step reads as information, not a problem, because it raises no attention later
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
            case .full: CompletionRow(name: "Typing", value: "Every app", kind: .status(.ready))
            case .chosenAppsOnly: CompletionRow(name: "Typing", value: "Chosen apps only", kind: .status(.attention))
            case .notGranted: CompletionRow(name: "Typing", value: "Clipboard only", kind: .status(typingOff))
            }
        let fnOff: HealthStatus = inputs.skipped.contains(.hotkey) ? .info : .attention
        let fnKey =
            report.hotkeyReady
            ? CompletionRow(name: "Fn key", value: "Ready", kind: .status(.ready))
            : CompletionRow(name: "Fn key", value: "Off", kind: .status(fnOff))
        let fastest = inputs.fastestTest.map {
            CompletionRow(name: "Fastest test", value: String(format: "%.2f s", $0), kind: .figure)
        }
        return [microphone, typing, fnKey] + inputs.ledger.map(\.completionRow) + [fastest].compactMap { $0 }
    }
}
