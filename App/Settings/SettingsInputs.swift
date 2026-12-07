import AppKit
import Foundation
import HaloCore
import HaloPlatform
import HaloUI

/// Everything the Settings window's Dictation pane shows, as values: the stored settings, the health report, the key
/// listener, the input devices, the speech status and the meter (add-dictation design.md D11, D14). `makeState` is
/// pure, so tests and fixtures use it.
struct SettingsInputs: Equatable {
    var report: HealthReport
    var listener: ListenerState = .listening
    var backgroundDelivery: BackgroundDelivery = .unknown
    /// Halo's inactive time in total since the listener started, in seconds (D3 "Delivery evidence").
    var inactiveSeconds: TimeInterval = 0
    var key: DictationKey = .fn
    var keyBehavior: DictationKeyBehavior = .hold
    var controlOption = false
    var keySpace = true
    var language: DictationLanguage = .en
    var microphone: MicrophoneSelection = .automatic
    /// The chosen device's last known name, for the missing-device line.
    var microphoneName: String?
    var environment: InputEnvironment
    /// The latest speech service status; nil until it answers.
    var speech: SpeechServiceStatus?
    /// Parakeet Ultra's download or verification is running.
    var ultraDownloading = false
    /// The meter's level in dBFS.
    var level: Double = MicrophoneCapture.floor
    var showHaloIn = "automatic"
    var showLatency = true
    var showLastDictation = true
    /// The learning switches (add-personalization D16).
    var learn = true
    var screenNames = true

    /// Reads the stored settings; the rest stays as given. Without `personalization` both learning switches read on,
    /// their defaults.
    init(
        settings: DictationSettings, personalization: PersonalizationSettings? = nil, report: HealthReport,
        environment: InputEnvironment,
        listener: ListenerState = .listening, backgroundDelivery: BackgroundDelivery = .unknown,
        inactiveSeconds: TimeInterval = 0, speech: SpeechServiceStatus? = nil, ultraDownloading: Bool = false,
        level: Double = MicrophoneCapture.floor
    ) {
        self.report = report
        self.environment = environment
        self.listener = listener
        self.backgroundDelivery = backgroundDelivery
        self.inactiveSeconds = inactiveSeconds
        self.speech = speech
        self.ultraDownloading = ultraDownloading
        self.level = level
        key = settings.key
        keyBehavior = settings.keyBehavior
        controlOption = settings.controlOption
        keySpace = settings.keySpace
        showHaloIn = settings.showHaloIn
        showLatency = settings.showLatency
        showLastDictation = settings.showLastDictation
        language = settings.language
        microphone = settings.microphone
        microphoneName = settings.microphoneName
        learn = personalization?.learn ?? true
        screenNames = personalization?.screenNames ?? true
    }

    // MARK: View state

    static func makeState(_ inputs: SettingsInputs, locale: Locale = .current) -> DictationSettingsViewState {
        typealias S = DictationSettingsViewState
        let report = inputs.report
        let environment = inputs.environment
        let automatic = MicrophoneSelection.automatic.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed)
        let resolution = inputs.microphone.resolve(
            defaultInput: environment.defaultInput, devices: environment.devices, lidClosed: environment.lidClosed,
            lastKnownName: inputs.microphoneName)
        let selected: String? =
            switch inputs.microphone {
            case .automatic: nil
            case .device(let uid): uid
            }
        return S(
            hotkeyReady: report.hotkeyReady,
            listener: listener(inputs.listener),
            backgroundSeen: inputs.backgroundDelivery == .seen,
            inactiveSeconds: inputs.inactiveSeconds,
            microphone: microphone(report.microphone),
            typing: typing(report.scope),
            clipboardPolicySkip: !ClipboardPolicy.mayRestore(
                osVersion: osVersion(report.osVersion), accessBehavior: report.clipboard),
            secureInput: report.secureInput,
            secureInputApp: report.secureInputApp,
            key: S.Key(rawValue: inputs.key.rawValue) ?? .fn,
            keyBehavior: S.KeyBehavior(rawValue: inputs.keyBehavior.rawValue) ?? .hold,
            controlOption: inputs.controlOption,
            keySpace: inputs.keySpace,
            globeKey: GlobeKey(rawValue: report.globe.rawValue) ?? .systemDefault,
            languages: languages(locale: locale),
            language: inputs.language.rawValue,
            languageAvailability: availability(
                inputs.language, speech: inputs.speech, downloading: inputs.ultraDownloading),
            devices: devices(environment.devices),
            selectedDevice: selected,
            automaticDevice: automatic.device?.name,
            deviceNote: note(resolution, defaultInput: environment.defaultInput),
            level: inputs.level,
            showHaloIn: DictationSettingsViewState.HaloIn(rawValue: inputs.showHaloIn) ?? .automatic,
            showLatency: inputs.showLatency,
            showLastDictation: inputs.showLastDictation,
            learn: inputs.learn,
            screenNames: inputs.screenNames
        )
    }

    /// The seven full languages, then the 18 other Parakeet Ultra languages, then Japanese and Chinese, with the
    /// names `locale` gives them (D11 "Languages").
    static func languages(locale: Locale) -> [DictationSettingsViewState.Language] {
        let full: Set<DictationLanguage> = [.en, .de, .fr, .es, .pt, .it, .nl]
        let ordered =
            DictationLanguage.allCases.filter(full.contains)
            + DictationLanguage.allCases.filter { !full.contains($0) && $0.isUltraLanguage }
            + DictationLanguage.allCases.filter { !$0.isUltraLanguage }
        return ordered.map { language in
            let name = locale.localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
            return DictationSettingsViewState.Language(
                id: language.rawValue, name: name.capitalized(with: locale), beta: !full.contains(language))
        }
    }

    /// Whether `language` can run now. With no status yet nothing is said.
    static func availability(
        _ language: DictationLanguage, speech: SpeechServiceStatus?, downloading: Bool
    ) -> DictationSettingsViewState.LanguageAvailability {
        guard let speech, !speech.canServe(language) else { return .ready }
        guard language.isUltraLanguage else { return .appleLocaleMissing }
        switch speech.engines[.ultra] ?? .notInstalled {
        case .loading: return .loading
        case .failed: return .engineFailed
        case .notInstalled, .ready: return .notDownloaded(downloading: downloading)
        }
    }

    /// Wired, then built-in, then Bluetooth inputs in CoreAudio's order, then the virtual and aggregate ones.
    static func devices(_ devices: [InputDevice]) -> [DictationSettingsViewState.Device] {
        func rank(_ transport: InputDevice.Transport) -> Int {
            switch transport {
            case .wired: 0
            case .builtIn: 1
            case .bluetooth: 2
            case .virtual: 3
            }
        }
        return devices.enumerated()
            .sorted { (rank($0.element.transport), $0.offset) < (rank($1.element.transport), $1.offset) }
            .map {
                DictationSettingsViewState.Device(
                    id: $0.element.uid, name: $0.element.name, other: $0.element.transport == .virtual)
            }
    }

    /// Why the device in use is not simply the one picked (D6, D14).
    static func note(
        _ resolution: MicrophoneSelection.Resolution, defaultInput: InputDevice?
    ) -> DictationSettingsViewState.DeviceNote {
        switch resolution.reason {
        case .default: return .none
        case .avoidedBluetooth: return defaultInput.map { .avoidedBluetooth(device: $0.name) } ?? .none
        case .lidClosed: return resolution.device.map { .lidClosed(device: $0.name) } ?? .none
        case .avoidedVirtual: return defaultInput.map { .avoidedVirtual(device: $0.name) } ?? .none
        case .missingChosen: return resolution.missingName.map { .missing(device: $0) } ?? .none
        }
    }

    private static func listener(_ state: ListenerState) -> DictationSettingsViewState.Listener {
        switch state {
        case .off: .off
        case .listening: .listening
        case .failed: .failed
        }
    }

    private static func microphone(_ access: MicrophoneAccess) -> DictationSettingsViewState.Microphone {
        switch access {
        case .granted: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        }
    }

    private static func typing(_ scope: ControlScope) -> DictationSettingsViewState.Typing {
        switch scope {
        case .full: .everyApp
        case .chosenAppsOnly: .chosenApps
        case .notGranted: .clipboardOnly
        }
    }

    /// "27.2.1" as an `OperatingSystemVersion`; the report keeps the version as text.
    private static func osVersion(_ text: String) -> OperatingSystemVersion {
        let parts = text.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])
    }

    // MARK: Shortcuts

    /// A recorded shortcut as its symbols, "⌃⌘V" or "⌃⇧Space", nil when none is recorded. Fixtures show it in place
    /// of the live recorder, which reads `UserDefaults.standard` (D4, D17).
    static func shortcutText(_ action: ShortcutAction, lookup: ShortcutLookup) -> String? {
        guard let key = lookup.menuKey(action) else { return nil }
        let modifiers: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
        ]
        let symbols = modifiers.filter { key.modifierMask.contains($0.0) }.map(\.1).joined()
        let name = key.keyEquivalent == " " ? "Space" : key.keyEquivalent.uppercased()
        return symbols + name
    }
}
