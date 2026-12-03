import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

/// A Diagnostics fix, passed through `DiagnosticsActions.fix` as its `id` (design.md D11).
enum DiagnosticsFix: Equatable {
    case requestMicrophone
    case open(SystemSettingsPane)
    case quitAndReopen
    case install(ModelSpec.ID)

    var id: String {
        switch self {
        case .requestMicrophone: "requestMicrophone"
        case .open(let pane): "open.\(pane.rawValue)"
        case .quitAndReopen: "quitAndReopen"
        case .install(let model): "install.\(model)"
        }
    }

    init?(id: String) {
        if id == "requestMicrophone" {
            self = .requestMicrophone
        } else if id == "quitAndReopen" {
            self = .quitAndReopen
        } else if id.hasPrefix("open."), let pane = SystemSettingsPane(rawValue: String(id.dropFirst(5))) {
            self = .open(pane)
        } else if id.hasPrefix("install.") {
            self = .install(String(id.dropFirst(8)))
        } else {
            return nil
        }
    }
}

/// Everything the Diagnostics window shows, as values: the health report, model readiness and the speech
/// service's latest status (design.md D11). `makeState` and `reportText` are pure, so tests and fixtures use them.
struct DiagnosticsInputs: Equatable {
    var report: HealthReport
    var readiness: [ModelSpec.ID: ModelReadiness]
    /// The latest `prepare()` reply; nil until the service answers, or when it failed to.
    var speech: SpeechServiceStatus?
    /// Whether a `prepare()` call has finished, answered or not.
    var speechAnswered = false
    /// Panes Halo opened whose check still read off after Halo came back (D5 "Known caches"): typing and
    /// hotkey only, offered Quit and Reopen.
    var stale: Set<SystemSettingsPane> = []
    var checkedAt: Date

    // MARK: View state

    static func makeState(_ inputs: DiagnosticsInputs) -> DiagnosticsViewState {
        typealias Section = DiagnosticsViewState.Section
        let titles = DiagnosticsViewState.sectionTitles
        return DiagnosticsViewState(
            sections: [
                Section(
                    title: titles[0],
                    rows: [inputs.microphoneRow, inputs.typingRow, inputs.hotkeyRow, inputs.postEventRow]),
                Section(title: titles[1], rows: [inputs.globeRow, inputs.secureInputRow]),
                Section(title: titles[2], rows: ModelRegistry.onboarding.map(inputs.modelRow) + [inputs.speechRow]),
                Section(title: titles[3], rows: [inputs.macOSRow, inputs.clipboardRow, inputs.signatureRow]),
            ],
            checkedAt: inputs.checkedAt
        )
    }

    private typealias Row = DiagnosticsViewState.Row

    private static func fix(_ fix: DiagnosticsFix, _ title: String) -> DiagnosticsViewState.Fix {
        DiagnosticsViewState.Fix(id: fix.id, title: title)
    }

    private static let openSettings = "Open System Settings"
    private static let cannotHear = "Halo can't hear you."

    private var microphoneRow: Row {
        let name = "Microphone"
        switch report.microphone {
        case .granted:
            guard let device = report.inputDevice else {
                return Row(
                    id: "microphone", name: name, status: .attention, words: "No microphone connected",
                    consequence: Self.cannotHear, fix: Self.fix(.open(.sound), "Open Sound Settings"))
            }
            return Row(
                id: "microphone", name: name, status: .ready,
                words: device.name.isEmpty ? "Allowed" : "Allowed · \(device.name)")
        case .notDetermined:
            return Row(
                id: "microphone", name: name, status: .pending, words: PermissionPhase.notRequested.valueText,
                consequence: Self.cannotHear, fix: Self.fix(.requestMicrophone, "Allow Microphone"))
        case .denied, .restricted:
            return Row(
                id: "microphone", name: name, status: .problem, words: PermissionPhase.denied.valueText,
                consequence: Self.cannotHear, fix: Self.fix(.open(.microphone), Self.openSettings))
        }
    }

    /// Open System Settings, or Quit and Reopen once the pane was opened and the check still reads off.
    private func settingsFix(_ pane: SystemSettingsPane) -> DiagnosticsViewState.Fix {
        stale.contains(pane) ? Self.fix(.quitAndReopen, "Quit and Reopen") : Self.fix(.open(pane), Self.openSettings)
    }

    private var typingRow: Row {
        let list = report.regime.typingListName
        let words =
            switch report.scope {
            case .full: "Every app"
            case .chosenAppsOnly: "Chosen apps only"
            case .notGranted: "Clipboard only"
            }
        guard report.scope != .full else {
            return Row(id: "typing", name: "Typing into apps", status: .ready, words: "\(words) · \(list)")
        }
        return Row(
            id: "typing", name: "Typing into apps", status: .attention, words: "\(words) · \(list)",
            consequence: "Halo copies your words; you press ⌘V.", fix: settingsFix(.typing))
    }

    private var hotkeyRow: Row {
        guard !report.hotkeyReady else {
            let source = report.inputMonitoring ? "Input Monitoring" : report.regime.typingListName
            return Row(id: "hotkey", name: "Fn key listening", status: .ready, words: "Ready · \(source)")
        }
        return Row(
            id: "hotkey", name: "Fn key listening", status: .attention, words: "Off",
            consequence: "Holding Fn in other apps won't start dictation.", fix: settingsFix(.inputMonitoring))
    }

    private var postEventRow: Row {
        Row(
            id: "postEvent", name: "Post-event access", status: .info,
            words: report.postEventPreflight ? "Yes (launch-cached)" : "No (launch-cached)")
    }

    private var globeRow: Row {
        let words =
            switch report.globe {
            case .doNothing: "Do Nothing"
            case .changeInputSource: "Change Input Source"
            case .emojiAndSymbols: "Show Emoji & Symbols"
            case .startDictation: "Start Dictation"
            case .systemDefault: "System default"
            }
        guard report.globe != .doNothing else {
            return Row(id: "globe", name: "Globe key", status: .ready, words: words)
        }
        let action = report.globe == .systemDefault ? "its default action" : words
        return Row(
            id: "globe", name: "Globe key", status: .attention, words: words,
            consequence: "The Globe key also triggers \(action).",
            fix: Self.fix(.open(.keyboard), "Open Keyboard Settings"))
    }

    private var secureInputRow: Row {
        guard report.secureInput else {
            return Row(id: "secureInput", name: "Secure input", status: .ready, words: "Off")
        }
        return Row(
            id: "secureInput", name: "Secure input", status: .attention, words: "On",
            consequence: "An app has secure input on, so typing into apps is paused.")
    }

    private func modelRow(_ spec: ModelSpec) -> Row {
        let id = "model.\(spec.id)"
        switch readiness[spec.id] ?? .missing {
        case .ready:
            return Row(id: id, name: spec.displayName, status: .ready, words: "Ready · \(spec.revision.prefix(8))")
        case .downloading(let completed, let total):
            return Row(
                id: id, name: spec.displayName, status: .pending,
                words: "Downloading · \(LedgerRow.megabytes(completed)) / \(LedgerRow.megabytes(total))")
        case .verifying:
            return Row(id: id, name: spec.displayName, status: .pending, words: "Verifying SHA-256")
        case .missing:
            return Row(
                id: id, name: spec.displayName, status: .pending, words: "Not downloaded",
                fix: Self.fix(.install(spec.id), "Download"))
        case .failed(let failure):
            return Row(
                id: id, name: spec.displayName, status: .problem, words: "Didn't download",
                consequence: failure.sentence, fix: Self.fix(.install(spec.id), "Try Again"))
        }
    }

    private var speechRow: Row {
        let name = "Speech engine"
        guard let speech else {
            guard speechAnswered else { return Row(id: "speech", name: name, status: .pending, words: "Checking") }
            return Row(id: "speech", name: name, status: .problem, words: "The speech service didn't answer.")
        }
        let ultra = speech.engines[.ultra] ?? .notInstalled
        if ultra == .ready {
            return Row(id: "speech", name: name, status: .ready, words: SpeechEngineID.ultra.displayName)
        }
        let words =
            switch ultra {
            case .loading: "Parakeet Ultra is starting"
            case .failed: "Parakeet Ultra couldn't start."
            case .notInstalled, .ready: "Parakeet Ultra isn't installed"
            }
        guard let fallback = speech.engine(for: .en) else {
            return Row(id: "speech", name: name, status: ultra == .loading ? .pending : .problem, words: words)
        }
        return Row(
            id: "speech", name: name, status: .attention, words: words,
            consequence: "Dictation uses \(fallback.displayName) until Parakeet Ultra is ready.")
    }

    private var macOSRow: Row {
        Row(id: "macos", name: "macOS", status: .info, words: "\(report.osVersion) · \(report.regime.typingListName)")
    }

    private var clipboardRow: Row {
        let words =
            switch report.clipboard {
            case .alwaysAllow: "Allow"
            case .ask: "Ask"
            case .alwaysDeny: "Deny"
            case .default: "Default"
            }
        return Row(id: "clipboard", name: "Clipboard access", status: .info, words: words)
    }

    private var signatureRow: Row {
        switch report.signature {
        case .certificate:
            Row(id: "signature", name: "Code signature", status: .ready, words: "Signed with a certificate")
        case .adHoc:
            Row(
                id: "signature", name: "Code signature", status: .attention, words: "Ad hoc",
                consequence: "Permissions reset on every build of this copy.")
        }
    }

    // MARK: Report

    /// Copy Report's text: "Halo Diagnostics", then one `<code>=<value>` line per check. Codes and states only:
    /// no transcript, audio, device name, user name or path (design.md D11, D16).
    static func reportText(_ inputs: DiagnosticsInputs) -> String {
        let report = inputs.report
        let device: String =
            switch report.inputDevice {
            case nil: "none"
            case .some(let device): device.isBluetooth ? "bluetooth" : "connected"
            }
        var lines = [
            "Halo Diagnostics",
            "checked=\(inputs.checkedAt.formatted(.iso8601))",
            "macos=\(report.osVersion)",
            "regime=\(report.regime.logCode)",
            "microphone=\(report.microphone.rawValue)",
            "inputDevice=\(device)",
            "typing=\(report.scope.rawValue)",
            "hotkey=\(report.hotkeyReady ? "ready" : "off")",
            "inputMonitoring=\(report.inputMonitoring ? "granted" : "off")",
            "postEvent=\(report.postEventPreflight ? "yes" : "no") (launch-cached)",
            "globe=\(report.globe.rawValue)",
            "secureInput=\(report.secureInput ? "on" : "off")",
            "clipboard=\(report.clipboard.rawValue)",
            "signature=\(report.signature.rawValue)",
        ]
        for spec in ModelRegistry.onboarding {
            lines.append("model.\(spec.id)=\(modelCode(inputs.readiness[spec.id] ?? .missing, spec))")
        }
        for engine in SpeechEngineID.allCases {
            lines.append(
                "speech.\(engine.rawValue)=\(inputs.speech.map { engineCode($0.engines[engine]) } ?? "unknown")")
        }
        if let speech = inputs.speech {
            lines.append("appleLanguages=\(speech.appleLanguages.map(\.rawValue).joined(separator: ","))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func modelCode(_ readiness: ModelReadiness, _ spec: ModelSpec) -> String {
        switch readiness {
        case .missing: "missing"
        case .downloading(let completed, let total): "downloading \(completed)/\(total)"
        case .verifying: "verifying"
        case .ready: "ready \(spec.revision.prefix(8))"
        // The failure's kind only: a file system description can name a path.
        case .failed(.integrity): "failed integrity"
        case .failed(.insufficientSpace(let required, let available)): "failed space \(required)/\(available)"
        case .failed(.download): "failed download"
        case .failed(.fileSystem): "failed fileSystem"
        }
    }

    private static func engineCode(_ state: SpeechEngineState?) -> String {
        switch state ?? .notInstalled {
        case .notInstalled: "notInstalled"
        case .loading: "loading"
        case .ready: "ready"
        case .failed: "failed"
        }
    }
}
