import Foundation

/// What the Settings window's Dictation pane shows (add-dictation design.md D11, D14), as values with every string
/// the pane reads. The App's pure builder makes it from the stored settings, the health report, the key listener,
/// the input devices, the speech status and the meter; the view only reads it.
public struct DictationSettingsViewState: Sendable, Equatable {
    /// The key held to dictate; raw values match HaloPlatform's `DictationKey`.
    public enum Key: String, Sendable, Equatable, CaseIterable, Identifiable {
        case fn, rightOption, rightCommand

        public var id: String { rawValue }

        /// The picker's item.
        public var pickerTitle: String {
            switch self {
            case .fn: "Fn (Globe)"
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            }
        }

        /// "<Key>" in copy.
        public var name: String {
            switch self {
            case .fn: "Fn"
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            }
        }
    }

    /// Hold or tap; raw values match HaloPlatform's `DictationKeyBehavior`.
    public enum KeyBehavior: String, Sendable, Equatable, CaseIterable, Identifiable {
        case hold, tap

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .hold: "Hold to talk, double-tap to lock"
            case .tap: "Tap to start, tap again to stop"
            }
        }
    }

    /// A recorded shortcut row; raw values match HaloPlatform's `ShortcutAction`.
    public enum Shortcut: String, Sendable, Equatable, CaseIterable, Identifiable {
        case toggleDictation, pauseDictation, pasteLastTranscript, copyLastTranscript, teachHalo

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .toggleDictation: "Toggle dictation"
            case .pauseDictation: "Pause or resume"
            case .pasteLastTranscript: "Paste last transcript"
            case .copyLastTranscript: "Copy last transcript"
            case .teachHalo: "Teach Halo the selected word"
            }
        }

        /// The line under the title, nil for most rows.
        public var footnote: String? {
            switch self {
            case .pauseDictation: "Works while a hands-free dictation runs."
            case .teachHalo: "Adds the word you selected in any app to your dictionary."
            case .toggleDictation, .pasteLastTranscript, .copyLastTranscript: nil
            }
        }
    }

    /// The key listener's own state (D13).
    public enum Listener: String, Sendable, Equatable, CaseIterable {
        case off, listening, failed
    }

    /// Where Halo may type.
    public enum Typing: String, Sendable, Equatable, CaseIterable {
        case everyApp, chosenApps, clipboardOnly
    }

    /// The Microphone permission.
    public enum Microphone: String, Sendable, Equatable, CaseIterable {
        case granted, notDetermined, denied
    }

    /// Whether the chosen language can run now (D11 "Languages").
    public enum LanguageAvailability: Sendable, Equatable {
        case ready
        /// Parakeet Ultra is loading.
        case loading
        /// Parakeet Ultra is not installed; `downloading` while its download runs.
        case notDownloaded(downloading: Bool)
        /// Parakeet Ultra failed to start.
        case engineFailed
        /// Japanese or Chinese without Apple's on-device model for it.
        case appleLocaleMissing
    }

    /// A language in the picker; `id` is the dictation language code.
    public struct Language: Sendable, Equatable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var beta: Bool

        public init(id: String, name: String, beta: Bool) {
            self.id = id
            self.name = name
            self.beta = beta
        }
    }

    /// An input device in the picker; `id` is its UID.
    public typealias Device = MicrophoneChoice.Device

    /// Why the microphone in use is not simply the one picked (D6, D14).
    public typealias DeviceNote = MicrophoneChoice.Note

    /// A Status row's one action.
    public enum StatusAction: String, Sendable, Equatable, CaseIterable {
        case openInputMonitoring, showDiagnostics, allowMicrophone, openMicrophone, openTyping

        public var title: String {
            switch self {
            case .openInputMonitoring, .openMicrophone, .openTyping: "Open System Settings"
            case .showDiagnostics: "Diagnostics…"
            case .allowMicrophone: "Allow Microphone"
            }
        }
    }

    /// One Status row: a glyph, one sentence and at most one action.
    public struct StatusRow: Sendable, Equatable, Identifiable {
        public var id: String
        public var status: HealthStatus
        public var text: String
        public var action: StatusAction?

        public init(id: String, status: HealthStatus, text: String, action: StatusAction? = nil) {
            self.id = id
            self.status = status
            self.text = text
            self.action = action
        }
    }

    // MARK: Inputs

    public var hotkeyReady: Bool
    public var listener: Listener
    /// A key event arrived from another app since the listener started (D3 "Delivery evidence").
    public var backgroundSeen: Bool
    /// How long Halo has been inactive in total since the listener started, in seconds.
    public var inactiveSeconds: Double
    public var microphone: Microphone
    public var typing: Typing
    /// macOS 27 asks before apps read the clipboard, so Halo leaves the words on it (D8).
    public var clipboardPolicySkip: Bool
    public var secureInput: Bool
    /// The app holding Secure Input; nil when unknown.
    public var secureInputApp: String?

    public var key: Key
    public var keyBehavior: KeyBehavior
    public var controlOption: Bool
    public var keySpace: Bool
    public var globeKey: GlobeKey

    /// Full languages first, then the beta ones.
    public var languages: [Language]
    /// The chosen language's id.
    public var language: String
    public var languageAvailability: LanguageAvailability

    /// Every input device: the wired, built-in and Bluetooth inputs first, then the other ones.
    public var devices: [Device]
    /// The chosen device's UID; nil is Automatic.
    public var selectedDevice: String?
    /// The device Automatic resolves to now.
    public var automaticDevice: String?
    public var deviceNote: DeviceNote
    /// The meter's level in dBFS.
    public var level: Double

    /// Where capture is drawn. Raw values match the stored `dictation.showHaloIn` string.
    public enum HaloIn: String, Sendable, Equatable, CaseIterable, Identifiable {
        case automatic, notch, floatingBar

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .automatic: "Automatic"
            case .notch: "Notch"
            case .floatingBar: "Floating bar"
            }
        }
    }

    public var showHaloIn: HaloIn
    public var showLatency: Bool
    public var showLastDictation: Bool
    /// Learn from my corrections (add-personalization D16).
    public var learn: Bool
    /// Use names on screen (add-personalization D16).
    public var screenNames: Bool

    public init(
        hotkeyReady: Bool = true,
        listener: Listener = .listening,
        backgroundSeen: Bool = false,
        inactiveSeconds: Double = 0,
        microphone: Microphone = .granted,
        typing: Typing = .everyApp,
        clipboardPolicySkip: Bool = false,
        secureInput: Bool = false,
        secureInputApp: String? = nil,
        key: Key = .fn,
        keyBehavior: KeyBehavior = .hold,
        controlOption: Bool = false,
        keySpace: Bool = true,
        globeKey: GlobeKey = .doNothing,
        languages: [Language] = [],
        language: String = "en",
        languageAvailability: LanguageAvailability = .ready,
        devices: [Device] = [],
        selectedDevice: String? = nil,
        automaticDevice: String? = nil,
        deviceNote: DeviceNote = .none,
        level: Double = -.infinity,
        showHaloIn: HaloIn = .automatic,
        showLatency: Bool = true,
        showLastDictation: Bool = true,
        learn: Bool = true,
        screenNames: Bool = true
    ) {
        self.hotkeyReady = hotkeyReady
        self.listener = listener
        self.backgroundSeen = backgroundSeen
        self.inactiveSeconds = inactiveSeconds
        self.microphone = microphone
        self.typing = typing
        self.clipboardPolicySkip = clipboardPolicySkip
        self.secureInput = secureInput
        self.secureInputApp = secureInputApp
        self.key = key
        self.keyBehavior = keyBehavior
        self.controlOption = controlOption
        self.keySpace = keySpace
        self.globeKey = globeKey
        self.languages = languages
        self.language = language
        self.languageAvailability = languageAvailability
        self.devices = devices
        self.selectedDevice = selectedDevice
        self.automaticDevice = automaticDevice
        self.deviceNote = deviceNote
        self.level = level
        self.showHaloIn = showHaloIn
        self.showLatency = showLatency
        self.showLastDictation = showLastDictation
        self.learn = learn
        self.screenNames = screenNames
    }

    // MARK: Status

    public static let statusTitle = "Status"
    /// Inactive time with no key event from another app before "not noticed" shows (Review decisions: 10 minutes,
    /// because every modifier press counts).
    public static let notNoticedAfter: Double = 600

    /// The rows in D11 order; empty when nothing changes what dictation does, and then the section is hidden.
    public var statusRows: [StatusRow] {
        var rows: [StatusRow] = []
        let name = key.name
        if !hotkeyReady {
            rows.append(
                StatusRow(
                    id: "hotkey", status: .attention, text: "Holding \(name) in other apps won't start dictation.",
                    action: .openInputMonitoring))
        } else if listener == .failed {
            rows.append(
                StatusRow(
                    id: "listener", status: .problem,
                    text:
                        "Halo couldn't start its key listener, so holding \(name) in other apps won't start dictation.",
                    action: .showDiagnostics))
        } else if listener == .listening, !backgroundSeen, inactiveSeconds >= Self.notNoticedAfter {
            rows.append(
                StatusRow(
                    id: "notNoticed", status: .attention,
                    text: "Halo hasn't noticed any keys from other apps. Input Monitoring may be off.",
                    action: .openInputMonitoring))
        }
        if microphone != .granted {
            rows.append(
                StatusRow(
                    id: "microphone", status: .problem,
                    text: "Halo can't use the microphone, so dictation can't start.",
                    action: microphone == .notDetermined ? .allowMicrophone : .openMicrophone))
        }
        switch typing {
        case .everyApp:
            break
        case .chosenApps:
            rows.append(
                StatusRow(
                    id: "typing", status: .attention,
                    text: "Halo types only into the apps you chose. In other apps it copies your words.",
                    action: .openTyping))
        case .clipboardOnly:
            rows.append(
                StatusRow(
                    id: "typing", status: .attention,
                    text: "Typing into apps is off, so Halo copies your words instead.",
                    action: .openTyping))
        }
        if clipboardPolicySkip {
            rows.append(
                StatusRow(
                    id: "clipboard", status: .info,
                    text: "macOS asks before apps read the clipboard, so Halo leaves your words on it after pasting."))
        }
        if secureInput {
            rows.append(
                StatusRow(
                    id: "secureInput", status: .attention,
                    text: "\(secureInputApp ?? "An app") has secure input on. Holding \(name) still works; "
                        + "Halo won't type into password fields."))
        }
        return rows
    }

    // MARK: Shortcuts

    public static let shortcutsTitle = "Shortcuts"
    public static let keyTitle = "Hold to dictate"
    public static let controlOptionTitle = "Control and Option also start dictation"
    public static let controlOptionFootnote =
        "For keyboards without Fn. Off while VoiceOver runs, because VoiceOver uses these keys."
    public static let keySpaceTitle = "Fn + Space locks hands-free"
    public static let cancelTitle = "Cancel"
    public static let cancelValue = "Esc, while dictating"
    public static let openKeyboardSettingsTitle = "Open Keyboard Settings"

    /// "Fn key": the behavior picker's label.
    public var keyBehaviorTitle: String { "\(key.name) key" }

    /// Fn + Space is offered only when the key is Fn (D4).
    public var showsKeySpace: Bool { key == .fn }

    /// The Globe advice, while the key is Fn and the Globe key does something else.
    public var globeLine: String? {
        key == .fn ? globeKey.advice : nil
    }

    // MARK: Language

    public static let languageTitle = "Language"
    public static let betaTitle = "Beta"
    public static let languageFooter = "Halo writes in the language you choose. It doesn't guess."
    public static let downloadModelsTitle = "Download Models"

    public var fullLanguages: [Language] { languages.filter { !$0.beta } }
    public var betaLanguages: [Language] { languages.filter(\.beta) }

    /// The chosen language's name.
    public var languageName: String {
        languages.first { $0.id == language }?.name ?? language
    }

    /// The availability line, or the beta line when the language runs; nil for a ready full language.
    public var languageLine: String? {
        let name = languageName
        switch languageAvailability {
        case .loading: return "Parakeet Ultra is starting on this Mac. \(name) works when it's ready."
        case .notDownloaded: return "\(name) needs Parakeet Ultra, which isn't downloaded yet."
        case .engineFailed: return WaitReason.engineFailed.line
        case .appleLocaleMissing:
            return "\(name) needs Apple's on-device speech model for \(name), which isn't on this Mac yet."
        case .ready:
            let beta = languages.first { $0.id == language }?.beta ?? false
            return beta ? "Beta: Halo hasn't measured its accuracy in \(name) yet." : nil
        }
    }

    /// Download Models shows with the not downloaded line, until the download starts.
    public var showsDownloadModels: Bool {
        languageAvailability == .notDownloaded(downloading: false)
    }

    // MARK: Learning

    public static let learningTitle = "Learning"
    public static let learnTitle = "Learn from my corrections"
    public static let learnFootnote =
        "Halo learns when you correct a dictation in Dictations, when you use Teach Halo, and when you dictate into "
        + "the same field again after fixing a word. It never watches you type."
    public static let screenNamesTitle = "Use names on screen"
    public static let screenNamesFootnote =
        "When you start dictating, Halo reads the window title, the text around your cursor and, in Mail, Messages, "
        + "Slack and Teams, the names in the conversation. It uses them to spell names in that dictation. Nothing it "
        + "reads is kept unless it ends up in your dictated text."

    // MARK: Microphone

    public static let microphoneTitle = MicrophoneChoice.title
    public static let otherDevicesTitle = MicrophoneChoice.otherDevicesTitle
    public static let microphoneFooter =
        "Automatic uses your Mac's input, but switches to the built-in mic when a Bluetooth headset is the input, "
        + "so the headset keeps full audio quality."

    /// The picker's values.
    public var microphoneChoice: MicrophoneChoice {
        MicrophoneChoice(
            devices: devices, selected: selectedDevice, automaticDevice: automaticDevice, note: deviceNote)
    }

    /// "Automatic (MacBook Pro Microphone)", or "Automatic" when nothing resolves.
    public var automaticTitle: String { microphoneChoice.automaticTitle }
    public var mainDevices: [Device] { microphoneChoice.mainDevices }
    public var otherDevices: [Device] { microphoneChoice.otherDevices }
    /// The picker's current title: the chosen device, a missing one by its last known name, or Automatic.
    public var selectedTitle: String { microphoneChoice.selectedTitle }
    /// The line under the picker (D14), nil when the device in use is simply the one picked.
    public var microphoneLine: String? { deviceNote.line }

    /// The meter shows while Microphone is allowed. It is an input level, not a listening state.
    public var showsMeter: Bool { microphone == .granted }

    /// Lit ticks stay ink. Gold means Halo is listening, and this pane is not.
    public var meterListens: Bool { false }
}

/// The Dictation pane's actions; defaults do nothing, for fixtures.
public struct DictationSettingsActions: Sendable {
    public var setKey: @MainActor @Sendable (DictationSettingsViewState.Key) -> Void
    public var setKeyBehavior: @MainActor @Sendable (DictationSettingsViewState.KeyBehavior) -> Void
    public var setControlOption: @MainActor @Sendable (Bool) -> Void
    public var setKeySpace: @MainActor @Sendable (Bool) -> Void
    /// A language id.
    public var setLanguage: @MainActor @Sendable (String) -> Void
    /// A device UID, or nil for Automatic.
    public var setMicrophone: @MainActor @Sendable (String?) -> Void
    public var status: @MainActor @Sendable (DictationSettingsViewState.StatusAction) -> Void
    public var openKeyboardSettings: @MainActor @Sendable () -> Void
    public var downloadModels: @MainActor @Sendable () -> Void
    public var setShowHaloIn: @MainActor @Sendable (DictationSettingsViewState.HaloIn) -> Void
    public var setShowLatency: @MainActor @Sendable (Bool) -> Void
    public var setShowLastDictation: @MainActor @Sendable (Bool) -> Void
    public var setLearn: @MainActor @Sendable (Bool) -> Void
    public var setScreenNames: @MainActor @Sendable (Bool) -> Void

    public init(
        setKey: @escaping @MainActor @Sendable (DictationSettingsViewState.Key) -> Void = { _ in },
        setKeyBehavior: @escaping @MainActor @Sendable (DictationSettingsViewState.KeyBehavior) -> Void = { _ in },
        setControlOption: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setKeySpace: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setLanguage: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setMicrophone: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
        status: @escaping @MainActor @Sendable (DictationSettingsViewState.StatusAction) -> Void = { _ in },
        openKeyboardSettings: @escaping @MainActor @Sendable () -> Void = {},
        downloadModels: @escaping @MainActor @Sendable () -> Void = {},
        setShowHaloIn: @escaping @MainActor @Sendable (DictationSettingsViewState.HaloIn) -> Void = { _ in },
        setShowLatency: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setShowLastDictation: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setLearn: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setScreenNames: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }
    ) {
        self.setKey = setKey
        self.setKeyBehavior = setKeyBehavior
        self.setControlOption = setControlOption
        self.setKeySpace = setKeySpace
        self.setLanguage = setLanguage
        self.setMicrophone = setMicrophone
        self.status = status
        self.openKeyboardSettings = openKeyboardSettings
        self.downloadModels = downloadModels
        self.setShowHaloIn = setShowHaloIn
        self.setShowLatency = setShowLatency
        self.setShowLastDictation = setShowLastDictation
        self.setLearn = setLearn
        self.setScreenNames = setScreenNames
    }
}
