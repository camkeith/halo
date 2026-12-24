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
    /// System Settings › Menu Bar, for Halo's icon parked behind the camera (improve-notch-island D7).
    case openMenuBar

    var id: String {
        switch self {
        case .requestMicrophone: "requestMicrophone"
        case .open(let pane): "open.\(pane.rawValue)"
        case .quitAndReopen: "quitAndReopen"
        case .install(let model): "install.\(model)"
        case .openMenuBar: "openMenuBar"
        }
    }

    init?(id: String) {
        if id == "requestMicrophone" {
            self = .requestMicrophone
        } else if id == "quitAndReopen" {
            self = .quitAndReopen
        } else if id == "openMenuBar" {
            self = .openMenuBar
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
    /// The service's latest status; nil until it answers, or when it failed to.
    var speech: SpeechServiceStatus?
    /// Whether the service answered or failed to.
    var speechAnswered = false
    /// The engine dictation uses (add-model-self-test D9); nil with no model checks, when the table's English answer
    /// stands in.
    var route: SpeechRoute?
    /// Panes Halo opened whose check still read off after Halo came back (D5 "Known caches"): typing and
    /// hotkey only, offered Quit and Reopen.
    var stale: Set<SystemSettingsPane> = []
    var checkedAt: Date
    /// The available key, named in the hotkey and Secure Input rows. Nil means VoiceOver reserves the selected chord.
    var key: DictationKey? = .fn
    /// The key listener's own state (add-dictation D13).
    var listener: ListenerState = .off
    /// Halo's status item is parked behind the camera housing (improve-notch-island D7).
    var menuBarIconHidden = false
    /// Copy Report just copied the report (QA DIAG-9).
    var copied = false

    // MARK: View state

    static func makeState(_ inputs: DiagnosticsInputs) -> DiagnosticsViewState {
        typealias Section = DiagnosticsViewState.Section
        let titles = DiagnosticsViewState.sectionTitles
        return DiagnosticsViewState(
            sections: [
                Section(
                    title: titles[0],
                    rows: [inputs.microphoneRow, inputs.typingRow, inputs.hotkeyRow]),
                Section(title: titles[1], rows: [inputs.globeRow, inputs.secureInputRow]),
                Section(title: titles[2], rows: ModelRegistry.onboarding.map(inputs.modelRow) + [inputs.speechRow]),
                Section(
                    title: titles[3],
                    rows: [inputs.macOSRow, inputs.clipboardRow, inputs.signatureRow]
                        + [inputs.menuBarRow].compactMap {
                            $0
                        }),
            ],
            checkedAt: inputs.checkedAt, copied: inputs.copied
        )
    }

    private typealias Row = DiagnosticsViewState.Row

    private static func fix(_ fix: DiagnosticsFix, _ title: String) -> DiagnosticsViewState.Fix {
        DiagnosticsViewState.Fix(id: fix.id, title: title)
    }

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
                consequence: Self.cannotHear, fix: Self.fix(.open(.microphone), "Open Microphone Settings"))
        }
    }

    /// The pane's button, named as Settings › Privacy names it, or Quit and Reopen once the pane was opened and the
    /// check still reads off.
    private func settingsFix(_ pane: SystemSettingsPane) -> DiagnosticsViewState.Fix {
        if stale.contains(pane), Self.needsRelaunchCheck(pane, report) {
            return Self.fix(.quitAndReopen, "Quit and Reopen")
        }
        let title =
            switch pane {
            case .inputMonitoring: "Open Input Monitoring Settings"
            case .typing where report.regime == .protectionOverride && !HaloEdition.isAppStore: "Choose an App…"
            case .typing where !HaloEdition.isAppStore: "Open \(report.regime.typingListName) Settings"
            default: "Open System Settings"
            }
        return Self.fix(.open(pane), title)
    }

    /// Only a missing grant can be stale after returning from Settings.
    static func needsRelaunchCheck(_ pane: SystemSettingsPane, _ report: HealthReport) -> Bool {
        switch pane {
        case .typing: report.scope == .notGranted
        case .inputMonitoring: !report.hotkeyReady
        default: false
        }
    }

    private var typingRow: Row {
        let list = report.regime.typingListName
        if HaloEdition.isAppStore {
            let allowed = report.scope == .full
            return Row(
                id: "typing", name: "Pasting into apps", status: allowed ? .ready : .info,
                words: "\(allowed ? "Allowed" : "Clipboard only") · \(list)",
                consequence: allowed ? nil : "Halo copies your words; you press ⌘V.",
                fix: allowed || report.regime == .protectionOverride ? nil : settingsFix(.typing))
        }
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
            id: "typing", name: "Typing into apps", status: report.scope == .chosenAppsOnly ? .ready : .attention,
            words: "\(words) · \(list)",
            consequence: report.scope == .chosenAppsOnly
                ? "Halo types into chosen apps. In other apps, Halo copies your words for you to paste."
                : "Halo copies your words; you press ⌘V.",
            fix: settingsFix(.typing))
    }

    /// "Fn key listening", "Right Option key listening" or "Control and Option keys listening" (D19).
    private var hotkeyName: String {
        guard let key else { return "Dictation shortcut listener" }
        return key == .controlOption ? "\(key.displayName) keys listening" : "\(key.displayName) key listening"
    }

    private var shortcutConflict: String? {
        guard key == nil else { return nil }
        return "VoiceOver uses Control and Option. Choose another key in Halo Settings › Dictation."
    }

    /// The permission, then the listener's own state: listening, off, or a tap macOS refused while the permission
    /// reads granted (add-dictation D13), which a relaunch retries.
    private var hotkeyRow: Row {
        guard !report.hotkeyReady else {
            let source = report.inputMonitoring ? "Input Monitoring" : report.regime.typingListName
            let status: HealthStatus = key == nil ? .attention : .ready
            switch listener {
            case .listening:
                return Row(
                    id: "hotkey", name: hotkeyName, status: status, words: "Ready · \(source) · Listening",
                    consequence: shortcutConflict)
            case .off:
                // Allowed, but nothing listens: never a green check.
                return Row(
                    id: "hotkey", name: hotkeyName, status: key == nil ? .attention : .pending,
                    words: "Allowed · \(source) · Not listening", consequence: shortcutConflict)
            case .failed:
                return Row(
                    id: "hotkey", name: hotkeyName, status: .problem, words: "Ready · \(source)",
                    consequence: ["Halo couldn't start its key listener.", shortcutConflict].compactMap { $0 }
                        .joined(separator: " "),
                    fix: Self.fix(.quitAndReopen, "Quit and Reopen"))
            }
        }
        let consequence =
            key.map { "Holding \($0.displayName) in other apps won't start dictation." }
            ?? shortcutConflict
        return Row(
            id: "hotkey", name: hotkeyName, status: .attention, words: "Off", consequence: consequence,
            fix: settingsFix(.inputMonitoring))
    }

    /// Needs attention only while the key Halo tells the user to press is Fn (D19); with another key the Globe key
    /// is not Halo's.
    private var globeRow: Row {
        let words =
            switch report.globe {
            case .doNothing: "Do Nothing"
            case .changeInputSource: "Change Input Source"
            case .emojiAndSymbols: "Show Emoji & Symbols"
            case .startDictation: "Start Dictation"
            case .systemDefault: "System default"
            case .notRead: "Not checked"
            }
        guard key == .fn else {
            return Row(id: "globe", name: "Globe key", status: .ready, words: "\(words) · Not used by Halo")
        }
        // The store edition does not read this setting (add-macos-testflight D10), so it has nothing to warn about.
        guard report.globe.acts else {
            return Row(
                id: "globe", name: "Globe key", status: report.globe == .doNothing ? .ready : .info, words: words)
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
        // Holding the key still works under Secure Input: it is a modifier change, and the session keys are Carbon
        // hotkeys. Only the focused password field is refused (add-dictation D13).
        let holder = report.secureInputApp ?? "An app"
        let holding = key.map { "Holding \($0.displayName) still works; " } ?? ""
        let effect =
            HaloEdition.isAppStore
            ? "Halo copies your words and doesn't paste until it's off." : "Halo won't type into password fields."
        return Row(
            id: "secureInput", name: "Secure input", status: .attention, words: "On",
            consequence: "\(holder) has secure input on. \(holding)\(effect)")
    }

    private func modelRow(_ spec: ModelSpec) -> Row {
        let id = "model.\(spec.id)"
        switch readiness[spec.id] ?? .missing {
        case .ready:
            let hallmark = LedgerRow.hallmark(for: spec)
            // A verified S1-mini the speech service could not load (add-dictation-cleanup D10) is not ready to use.
            if spec.id == ModelRegistry.s1MiniQ4KM.id, let cleanup = speech?.cleanup {
                switch cleanup {
                case .loading:
                    return Row(id: id, name: spec.displayName, status: .pending, words: "Starting", hallmark: hallmark)
                case .failed:
                    // No hallmark: the row has room for the words and the way out, not for the file's proof too.
                    return Row(
                        id: id, name: spec.displayName, status: .problem, words: "Couldn't start",
                        consequence: "Dictation uses rules.", fix: Self.fix(.quitAndReopen, "Quit and Reopen"))
                case .ready, .notInstalled:
                    break
                }
            }
            return Row(id: id, name: spec.displayName, status: .ready, words: "Ready", hallmark: hallmark)
        case .downloading(let completed, let total):
            return Row(
                id: id, name: spec.displayName, status: .pending,
                words: "Downloading · \(LedgerRow.megabytes(completed)) / \(LedgerRow.megabytes(total))")
        case .verifying:
            return Row(id: id, name: spec.displayName, status: .pending, words: "Verifying SHA-256")
        case .queued:
            return Row(id: id, name: spec.displayName, status: .pending, words: "Queued")
        case .paused(let completed, let total):
            return Row(
                id: id, name: spec.displayName, status: .pending,
                words: "Paused · \(LedgerRow.megabytes(completed)) / \(LedgerRow.megabytes(total))")
        case .missing:
            return Row(
                id: id, name: spec.displayName, status: .pending, words: "Not downloaded",
                consequence: "Download fetches \(LedgerRow.megabytes(spec.totalBytes)) from Hugging Face.",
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
        let serving = if let route { route.engine } else { speech.engine(for: .en) }
        if ultra == .ready, route?.around == .ultra, let serving, serving != .ultra {
            return Row(
                id: "speech", name: name, status: .attention,
                words: "Parakeet Ultra didn't pass its check on this Mac.",
                consequence: "Dictation uses \(serving.displayName) until it does.")
        }
        if ultra == .ready {
            return Row(id: "speech", name: name, status: .ready, words: SpeechEngineID.ultra.displayName)
        }
        let words =
            switch ultra {
            case .loading: "Parakeet Ultra is starting"
            case .failed: "Parakeet Ultra couldn't start."
            case .notInstalled, .ready: "Parakeet Ultra isn't installed"
            }
        var restart: DiagnosticsViewState.Fix?
        if case .failed = ultra { restart = Self.fix(.quitAndReopen, "Quit and Reopen") }
        guard let fallback = serving else {
            return Row(
                id: "speech", name: name, status: ultra == .loading ? .pending : .problem, words: words, fix: restart)
        }
        return Row(
            id: "speech", name: name, status: .attention, words: words,
            consequence: "Dictation uses \(fallback.displayName) until Parakeet Ultra is ready.", fix: restart)
    }

    private var macOSRow: Row {
        Row(id: "macos", name: "macOS", status: .info, words: "\(report.osVersion) · \(report.regime.typingListName)")
    }

    /// Only while the status item is hidden behind the camera (D7 (3)).
    private var menuBarRow: Row? {
        guard menuBarIconHidden else { return nil }
        return Row(
            id: "menuBarIcon", name: "Menu bar icon", status: .attention, words: "Hidden",
            consequence: StatusItemPlacement.hiddenLine,
            fix: .init(
                id: DiagnosticsFix.openMenuBar.id, title: StatusItemPlacement.linkTitle,
                symbol: StatusItemPlacement.linkSymbol))
    }

    private var clipboardRow: Row {
        let words =
            switch report.clipboard {
            case .alwaysAllow: "Allow"
            case .ask: "Ask"
            case .alwaysDeny: "Deny"
            case .default: "Default"
            }
        return Row(
            id: "clipboard", name: "Clipboard access", status: .info, words: words,
            consequence: Self.clipboardConsequence(osVersion: report.osVersion, access: report.clipboard))
    }

    /// From macOS 27 Halo reads the clipboard only with Allow, so it can neither put it back after a paste nor paste
    /// a voice command's original for Undo (add-voice-commands round 2, note 6). Names the setting; nil before 27 and
    /// with Allow.
    static func clipboardConsequence(osVersion: String, access: PasteboardAccess) -> String? {
        let major = Int(osVersion.split(separator: ".").first ?? "") ?? 0
        guard
            !ClipboardPolicy.mayRestore(
                osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: 0, patchVersion: 0),
                accessBehavior: access)
        else { return nil }
        return
            "Halo can't put your clipboard back after it pastes, or paste your original when you undo a voice command. To allow it, turn on Halo in Privacy & Security, Paste from Other Apps."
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
            // The key listener's own state, which can fail while the permission reads granted (add-dictation D13).
            "listener=\(inputs.listener.reportCode)",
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
        // Word boosting's state in the service (add-personalization D16): a code, never a word.
        lines.append("boosting=\(inputs.speech.map { engineCode($0.boosting) } ?? "unknown")")
        if let speech = inputs.speech {
            lines.append("appleLanguages=\(speech.appleLanguages.map(\.rawValue).joined(separator: ","))")
            // S1-mini's load in the service (add-dictation-cleanup D10): `cleanup=failed` when it could not start.
            lines.append("cleanup=\(engineCode(speech.cleanup))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func modelCode(_ readiness: ModelReadiness, _ spec: ModelSpec) -> String {
        switch readiness {
        case .missing: "missing"
        case .queued(let position): "queued \(position)"
        case .downloading(let completed, let total): "downloading \(completed)/\(total)"
        case .paused(let completed, let total): "paused \(completed)/\(total)"
        case .verifying: "verifying"
        case .ready: "ready \(spec.revision.prefix(8))"
        // The failure's kind only: a file system description can name a path, and the byte counts of a space
        // failure include the volume's free space, which the Privacy Policy says Halo never stores or copies out.
        case .failed(.integrity): "failed integrity"
        case .failed(.insufficientSpace): "failed space"
        case .failed(.offline): "failed offline"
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

extension ListenerState {
    /// Copy Report's `listener=` value.
    fileprivate var reportCode: String {
        switch self {
        case .off: "off"
        case .listening: "listening"
        case .failed: "failed"
        }
    }
}
