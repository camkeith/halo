import Foundation
import HaloCore

/// What the Settings window's Dictation pane shows (add-dictation design.md D11, D14), as values with every string
/// the pane reads. The App's pure builder makes it from the stored settings, the health report, the key listener,
/// the input devices, the speech status and the meter; the view only reads it.
public struct DictationSettingsViewState: Sendable, Equatable {
    /// The key held to dictate; raw values match HaloPlatform's `DictationKey`.
    public enum Key: String, Sendable, Equatable, CaseIterable, Identifiable {
        case fn, rightOption, rightCommand, controlOption

        public var id: String { rawValue }

        /// The picker's item.
        public var pickerTitle: String {
            switch self {
            case .fn: "Fn (Globe)"
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            case .controlOption: "Control and Option"
            }
        }

        /// "<Key>" in copy.
        public var name: String {
            switch self {
            case .fn: "Fn"
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            case .controlOption: "Control and Option"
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
        case toggleDictation, pauseDictation, pasteLastTranscript, copyLastTranscript
        /// The notch's four (improve-notch-island D20): Show Halo Controls and Hide While Presenting are bound.
        case showHaloControls, hideWhilePresenting, undoAIEdit, openDictations
        case teachHalo

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .toggleDictation: "Toggle dictation"
            case .pauseDictation: "Pause or resume"
            case .pasteLastTranscript: "Paste last transcript"
            case .copyLastTranscript: "Copy last transcript"
            case .teachHalo: HaloEdition.isAppStore ? "Teach Halo the copied word" : "Teach Halo the selected word"
            case .showHaloControls: "Show Halo controls"
            case .hideWhilePresenting: "Hide while presenting"
            case .undoAIEdit: "Undo AI edit"
            case .openDictations: "Open Dictations"
            }
        }

        /// The line under the title, nil for most rows.
        public var footnote: String? {
            switch self {
            case .pauseDictation: "Works while a hands-free dictation runs."
            case .teachHalo:
                HaloEdition.isAppStore
                    ? "Adds the word you copied to your dictionary."
                    : "Adds the word you selected in any app to your dictionary."
            case .showHaloControls: "Opens Paste, Copy and more at the notch. Arrow keys move, Return chooses."
            case .hideWhilePresenting: "Hides the notch and the floating bar until you press it again."
            case .undoAIEdit: "Paste and Copy then use your last dictation as spoken. Press it again to redo."
            case .toggleDictation, .pasteLastTranscript, .copyLastTranscript, .openDictations: nil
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
            case .openInputMonitoring: "Open Input Monitoring Settings"
            case .openMicrophone: "Open Microphone Settings"
            // macOS names this pane differently by version.
            case .openTyping: "Open System Settings"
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
    /// VoiceOver is running. It reserves Control and Option, so status copy must not say that chord still works
    /// (issue #134). The chosen key stays selected.
    public var voiceOverRunning: Bool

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

    /// "Open the notch" (improve-notch-island D20). Raw values match the stored `dictation.notch.openOn` string.
    public enum OpenNotch: String, Sendable, Equatable, CaseIterable, Identifiable {
        case hover, click

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .hover: "On hover"
            case .click: "On click"
            }
        }
    }

    public var showHaloIn: HaloIn
    public var showLatency: Bool
    public var showLastDictation: Bool
    /// The Mac can show the notch island; without it there is nothing for the Notch section to set.
    public var notchAvailable: Bool
    public var openNotch: OpenNotch
    public var trackpadFeedback: Bool
    public var showRecentDictations: Bool
    /// Dictation history keeps dictations: without it there are no recent dictations to show.
    public var historyOn: Bool
    /// Reduce Motion is on: the notch has no membrane, so the On-hover footnote does not describe one
    /// (add-notch-membrane M15).
    public var reduceMotion: Bool
    /// The bound Show Halo Controls and Hide While Presenting chords, "⌃⇧⌘N"; nil when unbound.
    public var showControlsChord: String?
    public var presentingChord: String?
    /// The Cleanup section (add-dictation-cleanup D10).
    public var cleanup: CleanupRowsState
    /// Learn from my corrections (add-personalization D16).
    public var learn: Bool
    /// Use names on screen (add-personalization D16).
    public var screenNames: Bool
    /// "Also add to Today" (add-notes-editor D17); the App sets it from the notes settings.
    public var alsoAddToToday = true
    /// Voice commands (add-voice-commands D13); the App sets both.
    public var commands = true
    /// No language model is installed or on its way, so a command could only say that it needs one.
    public var commandsNeedModel = false

    public static let noFieldTitle = "No text field"
    /// The No text field section's id, a `DictationSettingsView` scroll target.
    public static let noFieldSectionID = "noField"
    public static let alsoAddToTodayTitle = "Also add to Today"
    public static let alsoAddToTodayLine =
        "Words also go into today's note, which keeps them until you delete them, whatever Keep dictations says."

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
        voiceOverRunning: Bool = false,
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
        notchAvailable: Bool = true,
        openNotch: OpenNotch = .hover,
        trackpadFeedback: Bool = true,
        showRecentDictations: Bool = false,
        historyOn: Bool = true,
        reduceMotion: Bool = false,
        showControlsChord: String? = nil,
        presentingChord: String? = nil,
        cleanup: CleanupRowsState = CleanupRowsState(),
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
        self.voiceOverRunning = voiceOverRunning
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
        self.notchAvailable = notchAvailable
        self.openNotch = openNotch
        self.trackpadFeedback = trackpadFeedback
        self.showRecentDictations = showRecentDictations
        self.historyOn = historyOn
        self.reduceMotion = reduceMotion
        self.showControlsChord = showControlsChord
        self.presentingChord = presentingChord
        self.cleanup = cleanup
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
                    text: HaloEdition.isAppStore
                        ? "Pasting is off, so Halo copies your words and you press ⌘V."
                        : "Typing into apps is off, so Halo copies your words instead.",
                    action: .openTyping))
        }
        if clipboardPolicySkip, !HaloEdition.isAppStore {
            rows.append(
                StatusRow(
                    id: "clipboard", status: .info,
                    text: "macOS asks before apps read the clipboard, so Halo leaves your words on it after pasting."))
        }
        if secureInput {
            // VoiceOver swallows Control and Option, so that chord does not still work. Fn, Right Option and
            // Right Command do (issue #134). The chosen key stays selected.
            let reserved = voiceOverRunning && key == .controlOption
            let holding = reserved ? "" : "Holding \(name) still works; "
            rows.append(
                StatusRow(
                    id: "secureInput", status: .attention,
                    text: "\(secureInputApp ?? "An app") has secure input on. \(holding)"
                        + (HaloEdition.isAppStore
                            ? "Halo copies your words and doesn't paste until it's off."
                            : "Halo won't type into password fields.")))
        }
        return rows + cleanup.statusRows
    }

    // MARK: Shortcuts

    public static let shortcutsTitle = "Shortcuts"
    public static let keyTitle = "Hold to dictate"
    public static let controlOptionTitle = "Control and Option also start dictation"
    public static let controlOptionFootnote =
        "For keyboards without Fn. Off while VoiceOver runs, because VoiceOver uses these keys."
    public static let keySpaceTitle = "Fn + Space locks hands-free"
    public static let commandsRowID = "commands"
    public static let commandsTitle = "Voice commands"
    public static let commandsNeedModelLine = "Needs a language model."
    public static let openModelsTitle = "Open Models"
    public static let cancelTitle = "Cancel"
    public static let cancelValue = "Esc, while dictating"
    public static let openKeyboardSettingsTitle = "Open Keyboard Settings"
    /// Opens the Keyboard Shortcuts window (add-onboarding-shortcuts D12).
    public static let showAllShortcutsTitle = "Show All Shortcuts…"

    /// "Fn key": the behavior picker's label; "Control and Option keys" for the pair.
    public var keyBehaviorTitle: String { key == .controlOption ? "\(key.name) keys" : "\(key.name) key" }

    /// Show Halo in shows only on a Mac that can show the island; elsewhere Halo always uses the floating bar.
    public var showsShowHaloIn: Bool { notchAvailable }

    /// "Notch", or "Presenting" on a Mac without the island, where Hide While Presenting is the section's only row.
    public var notchSectionTitle: String { notchAvailable ? Self.notchTitle : Self.presentingSectionTitle }

    /// The rows that act only on the island (Open the notch, Trackpad feedback, latency, last and recent
    /// dictations) hide while Floating bar is chosen; Show Halo in and Hide While Presenting stay.
    public var showsNotchToggles: Bool { notchAvailable && showHaloIn != .floatingBar }

    /// Fn + Space is offered only when the key is Fn (D4).
    public var showsKeySpace: Bool { key == .fn }

    /// The keys of a command, and what VoiceOver takes of them.
    public var commandsFootnote: String {
        let keys =
            switch key {
            case .controlOption: "Control, Option and Command"
            case .fn, .rightOption, .rightCommand: "\(key.name) and Control"
            }
        let reserved = key == .controlOption || key == .rightOption
        let offers = CommandJob.offersDraftsAndQuestions
        // The store edition has no Accessibility API, so its commands stay in notes (add-voice-commands task 2.5).
        let place =
            HaloEdition.isAppStore
            ? "In a note" : offers ? "In a note or any app" : "In a note or on text you select in any app"
        return "\(place), hold \(keys), say what to do, then let go. For example: make a table from this note. "
            + "Halo shows the result before it changes anything"
            + (offers ? ", and a question opens in Quick Ask. " : ". ")
            + "To type a command instead, choose Give a Command\u{2026} in the menu bar."
            + (HaloEdition.isAppStore ? " In this edition voice commands work in Halo's notes." : "")
            + (reserved ? " Off while VoiceOver runs, because VoiceOver uses these keys." : "")
    }

    /// The "also start dictation" toggle would be a dead control while Control and Option is the key itself
    /// (add-onboarding-shortcuts D2).
    public var showsControlOption: Bool { key != .controlOption }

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
        case .engineFailed: return WaitReason.engineFailed(engine: "Parakeet Ultra", failure: .couldNotStart).line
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

    // MARK: Notch (improve-notch-island D20)

    public static let notchTitle = "Notch"
    public static let showHaloInTitle = "Show Halo in"
    public static let showHaloInFootnote =
        "Automatic uses the notch on a notched built-in display, otherwise the "
        + "floating bar."
    public static let presentingTitle = "Hide While Presenting"
    public static let presentingSectionTitle = "Presenting"
    public static let openNotchTitle = "Open the notch"
    public static let trackpadFeedbackTitle = "Trackpad feedback when the notch opens"
    public static let showLatencyTitle = "Show the latency after each dictation"
    public static let showLastDictationTitle = "Show last dictation in the notch"
    public static let showRecentTitle = "Show recent dictations in the notch"
    public static let showRecentOffLine = "Turn on Keep dictations in Privacy"

    /// Hide While Presenting's footer: screen sharing can capture the notch (or the bar), and the chord that hides
    /// Halo.
    public var presentingFootnote: String {
        let surface = notchAvailable ? "the notch" : "the floating bar"
        guard let presentingChord else {
            return "Screen sharing can capture \(surface). Presenting? Choose Hide While Presenting in Halo's menu."
        }
        return "Screen sharing can capture \(surface). Presenting? \(presentingChord) hides Halo."
    }

    /// Open the notch's footer: the T1 tip's words, what the notch does as the pointer approaches (On hover, only
    /// with Reduce Motion off, add-notch-membrane M15), then when the notch always waits for a click.
    public var openNotchFootnote: String {
        let verb = openNotch == .click ? "Click" : "Point at"
        let reach = showControlsChord.map { "\(verb) the notch, or press \($0)," } ?? "\(verb) the notch"
        let first = "\(reach) for Paste, Copy and more."
        guard openNotch == .hover else { return first }
        let approach = reduceMotion ? "" : " As you approach, the notch leans toward the pointer."
        return first + approach + " Full-screen apps and an auto-hiding menu bar always open on click."
    }

    /// Show recent dictations needs dictation history.
    public var showRecentEnabled: Bool { historyOn }

    // MARK: Learning

    public static let learningTitle = "Learning"
    public static let learnTitle = "Learn from my corrections"
    public static let learnFootnote =
        HaloEdition.isAppStore
        ? "Halo learns when you correct a dictation in Dictations and when you use Teach Halo. It never watches you "
            + "type."
        : "Halo learns when you correct a dictation in Dictations, when you use Teach Halo, and when you dictate into "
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

/// The Dictation pane's Cleanup section (add-dictation-cleanup D10): the toggles, the style, the apps that keep the
/// user's wording, the S1-mini profile line, the line for a language other than English and the cleanup Status rows.
public struct CleanupRowsState: Sendable, Equatable {
    /// The cleanup style; raw values match HaloCore's `CleanupStyle`.
    public enum Style: String, Sendable, Equatable, CaseIterable, Identifiable {
        case standard, casual, veryCasual

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .standard: "Standard"
            case .casual: "Casual"
            case .veryCasual: "Very casual"
            }
        }

        public var description: String {
            switch self {
            case .standard: "Full sentences and punctuation."
            case .casual: "Your phrasing, light punctuation."
            case .veryCasual: "Lowercase, no final period."
            }
        }
    }

    /// One installed app in "Keep my wording in". `id` is its bundle id; `iconKey` is what the App's icon builder
    /// reads (the app's path).
    public struct App: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var iconKey: String
        /// A terminal: always in the list, with "Always" in place of a remove button.
        public var isFixed: Bool

        public init(id: String, name: String, iconKey: String, isFixed: Bool) {
            self.id = id
            self.name = name
            self.iconKey = iconKey
            self.isFixed = isFixed
        }

        /// The remove button's accessibility label.
        public var removeLabel: String { "Remove \(name)" }
    }

    /// S1-mini in the model store.
    public enum Model: Sendable, Equatable {
        case missing
        case downloading(percent: Int)
        case verifying
        case failed
        case ready
    }

    /// S1-mini in the speech service: `starting` covers not loaded yet and loading.
    public enum Service: String, Sendable, Equatable, CaseIterable {
        case starting, ready, failed
    }

    public var enabled: Bool
    public var style: Style
    public var lists: Bool
    public var matchContext: Bool
    /// The installed apps of the effective list, fixed rows first.
    public var apps: [App]
    public var model: Model
    public var service: Service
    /// The dictation language's id and name.
    public var language: String
    public var languageName: String
    /// Low Power Mode is on.
    public var lowPower: Bool
    /// The user added or removed an app, so Restore Defaults has an effect.
    public var isCustomized: Bool

    public init(
        enabled: Bool = true, style: Style = .standard, lists: Bool = true, matchContext: Bool = true,
        apps: [App] = [], model: Model = .ready, service: Service = .ready, language: String = "en",
        languageName: String = "English", lowPower: Bool = false, isCustomized: Bool = false
    ) {
        self.enabled = enabled
        self.style = style
        self.lists = lists
        self.matchContext = matchContext
        self.apps = apps
        self.model = model
        self.service = service
        self.language = language
        self.languageName = languageName
        self.lowPower = lowPower
        self.isCustomized = isCustomized
    }

    // MARK: Copy

    /// The Cleanup section's id, for scrolling to it.
    public static let sectionID = "cleanup"
    /// The "Keep my wording in" section's id.
    public static let appsSectionID = "cleanup.apps"
    public static let title = "Cleanup"
    public static let enabledTitle = "Clean up dictation"
    public static let enabledFootnote =
        "Removes filler words, applies spoken corrections like “scratch that”, and formats punctuation. "
        + "“New line” and “new paragraph” work either way. Your exact words stay available: hold Option in the "
        + "Halo menu to paste them as spoken, or choose Undo AI Edit in Dictations."
    public static let styleTitle = "Style"
    public static let listsTitle = "Format lists"
    public static let listsFootnote = "Three or more items become a bulleted list."
    public static let matchContextTitle = "Match the text around the cursor"
    public static let matchContextFootnote =
        "Halo reads a few characters on each side of the cursor when you start dictating, to fit capitals and "
        + "spaces. They stay on this Mac and are not saved."
    public static let appsTitle = "Keep my wording in"
    public static let fixedCaption = "Always"
    public static let addAppTitle = "Add App…"
    public static let restoreDefaultsTitle = "Restore Defaults"
    public static let appsFootnote =
        "In these apps Halo removes filler words and applies spoken punctuation, but never rewrites what you said. "
        + "Terminals always work this way."
    /// The naming clause: the model's name with this exact capitalization.
    public static let profileName = "S1-mini by Superwhisper"
    public static let downloadTitle = "Download S1-mini"

    // MARK: Controls

    /// Style and Match the text around the cursor have an effect whenever cleanup is on: Style applies on the
    /// rules route too, in every language (D3).
    public var controlsEnabled: Bool { enabled }

    /// Format lists shapes only the model's output, which runs only for English. It stays enabled while the model is
    /// not downloaded, because it applies once it is.
    public var listsEnabled: Bool { enabled && language == "en" }

    /// "Keep my wording in" decides the route only while cleanup is on, so its rows and buttons dim with the toggles.
    public var appsEnabled: Bool { enabled }

    /// Restore Defaults has an effect only on a customized list, and only while cleanup is on.
    public var restoreDefaultsEnabled: Bool { appsEnabled && isCustomized }

    // MARK: Profile

    /// S1-mini's real readiness, from the store first and then the service; a ready model says it is off while
    /// cleanup is off.
    public var profileLine: String {
        switch model {
        case .missing: "Not downloaded. Cleanup uses rules until it is."
        case .downloading(let percent): "Downloading, \(percent)%. Cleanup uses rules until it is ready."
        case .verifying: "Checking the download."
        case .failed: "The download did not pass its check. Cleanup uses rules."
        case .ready where !enabled: "Off. Turn on Clean up dictation to use it."
        case .ready:
            switch service {
            case .starting: "Starting on this Mac."
            case .ready:
                if lowPower {
                    "Ready on this Mac. Low Power Mode uses rules for now."
                } else if language != "en" {
                    "Ready on this Mac for English dictation."
                } else {
                    "Runs on this Mac."
                }
            case .failed: "Could not start. Dictation uses rules."
            }
        }
    }

    /// Download S1-mini shows in the profile line while the model is missing or its download failed its check.
    public var offersDownload: Bool { model == .missing || model == .failed }

    // MARK: Language

    /// The languages with their own rule set (D3).
    private static let ruleLanguages: Set<String> = ["de", "fr", "es", "pt", "it", "nl"]
    /// The languages Apple's transcriber serves, which get the spacing pass only.
    private static let spacingLanguages: Set<String> = ["ja", "zh"]

    /// What cleanup does in a language other than English; nil for English.
    public var languageLine: String? {
        guard language != "en" else { return nil }
        let does =
            if Self.ruleLanguages.contains(language) {
                "uses language rules"
            } else if Self.spacingLanguages.contains(language) {
                "fixes spacing"
            } else {
                "removes repeated words and fixes spacing"
            }
        return "Cleanup in \(languageName) \(does). AI cleanup is English only."
    }

    // MARK: Status

    /// The rows the pane's Status section adds: Low Power Mode and a model the service could not start, each only
    /// while cleanup is on, because only then do they change what the next dictation does.
    public var statusRows: [DictationSettingsViewState.StatusRow] {
        guard enabled else { return [] }
        var rows: [DictationSettingsViewState.StatusRow] = []
        if lowPower {
            rows.append(
                .init(id: "cleanupLowPower", status: .info, text: "Low Power Mode is on, so cleanup uses rules only."))
        }
        if model == .ready, service == .failed {
            rows.append(
                .init(
                    id: "cleanupFailed", status: .attention, text: "AI cleanup could not start. Dictation uses rules.",
                    action: .showDiagnostics))
        }
        return rows
    }
}

/// The Dictation pane's actions; defaults do nothing, for fixtures.
public struct DictationSettingsActions: Sendable {
    public var setKey: @MainActor @Sendable (DictationSettingsViewState.Key) -> Void
    public var setKeyBehavior: @MainActor @Sendable (DictationSettingsViewState.KeyBehavior) -> Void
    public var setControlOption: @MainActor @Sendable (Bool) -> Void
    public var setKeySpace: @MainActor @Sendable (Bool) -> Void
    public var setCommands: @MainActor @Sendable (Bool) -> Void
    public var openModels: @MainActor @Sendable () -> Void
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
    public var setOpenNotch: @MainActor @Sendable (DictationSettingsViewState.OpenNotch) -> Void
    public var setTrackpadFeedback: @MainActor @Sendable (Bool) -> Void
    public var setShowRecentDictations: @MainActor @Sendable (Bool) -> Void
    public var setCleanupEnabled: @MainActor @Sendable (Bool) -> Void
    public var setCleanupStyle: @MainActor @Sendable (CleanupRowsState.Style) -> Void
    public var setCleanupLists: @MainActor @Sendable (Bool) -> Void
    public var setCleanupMatchContext: @MainActor @Sendable (Bool) -> Void
    /// Opens the file panel for an application.
    public var addRulesOnlyApp: @MainActor @Sendable () -> Void
    /// A bundle id.
    public var removeRulesOnlyApp: @MainActor @Sendable (String) -> Void
    public var restoreRulesOnlyDefaults: @MainActor @Sendable () -> Void
    public var downloadCleanupModel: @MainActor @Sendable () -> Void
    /// Opens the Keyboard Shortcuts window (add-onboarding-shortcuts D12).
    public var showAllShortcuts: @MainActor @Sendable () -> Void
    public var setLearn: @MainActor @Sendable (Bool) -> Void
    public var setScreenNames: @MainActor @Sendable (Bool) -> Void
    public var setAlsoAddToToday: @MainActor @Sendable (Bool) -> Void

    public init(
        setKey: @escaping @MainActor @Sendable (DictationSettingsViewState.Key) -> Void = { _ in },
        setKeyBehavior: @escaping @MainActor @Sendable (DictationSettingsViewState.KeyBehavior) -> Void = { _ in },
        setControlOption: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setKeySpace: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setCommands: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        openModels: @escaping @MainActor @Sendable () -> Void = {},
        setLanguage: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setMicrophone: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
        status: @escaping @MainActor @Sendable (DictationSettingsViewState.StatusAction) -> Void = { _ in },
        openKeyboardSettings: @escaping @MainActor @Sendable () -> Void = {},
        downloadModels: @escaping @MainActor @Sendable () -> Void = {},
        setShowHaloIn: @escaping @MainActor @Sendable (DictationSettingsViewState.HaloIn) -> Void = { _ in },
        setShowLatency: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setShowLastDictation: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setOpenNotch: @escaping @MainActor @Sendable (DictationSettingsViewState.OpenNotch) -> Void = { _ in },
        setTrackpadFeedback: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setShowRecentDictations: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setCleanupEnabled: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setCleanupStyle: @escaping @MainActor @Sendable (CleanupRowsState.Style) -> Void = { _ in },
        setCleanupLists: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setCleanupMatchContext: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        addRulesOnlyApp: @escaping @MainActor @Sendable () -> Void = {},
        removeRulesOnlyApp: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        restoreRulesOnlyDefaults: @escaping @MainActor @Sendable () -> Void = {},
        downloadCleanupModel: @escaping @MainActor @Sendable () -> Void = {},
        setLearn: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setScreenNames: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setAlsoAddToToday: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        showAllShortcuts: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.setKey = setKey
        self.setKeyBehavior = setKeyBehavior
        self.setControlOption = setControlOption
        self.setKeySpace = setKeySpace
        self.setCommands = setCommands
        self.openModels = openModels
        self.setLanguage = setLanguage
        self.setMicrophone = setMicrophone
        self.status = status
        self.openKeyboardSettings = openKeyboardSettings
        self.downloadModels = downloadModels
        self.setShowHaloIn = setShowHaloIn
        self.setShowLatency = setShowLatency
        self.setShowLastDictation = setShowLastDictation
        self.setOpenNotch = setOpenNotch
        self.setTrackpadFeedback = setTrackpadFeedback
        self.setShowRecentDictations = setShowRecentDictations
        self.setCleanupEnabled = setCleanupEnabled
        self.setCleanupStyle = setCleanupStyle
        self.setCleanupLists = setCleanupLists
        self.setCleanupMatchContext = setCleanupMatchContext
        self.addRulesOnlyApp = addRulesOnlyApp
        self.removeRulesOnlyApp = removeRulesOnlyApp
        self.restoreRulesOnlyDefaults = restoreRulesOnlyDefaults
        self.downloadCleanupModel = downloadCleanupModel
        self.showAllShortcuts = showAllShortcuts
        self.setLearn = setLearn
        self.setScreenNames = setScreenNames
        self.setAlsoAddToToday = setAlsoAddToToday
    }
}
