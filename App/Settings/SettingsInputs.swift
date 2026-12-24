import AppKit
import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI

/// Everything the Settings window's Dictation pane shows, as values: the stored settings, the health report, the key
/// listener, the input devices, the speech status and the meter (add-dictation design.md D11, D14). `makeState` is
/// pure, so tests and fixtures use it.
struct SettingsInputs: Equatable {
    var report: HealthReport
    var listener: ListenerState = .listening
    /// VoiceOver is running. Control and Option is reserved, so Secure Input must not say that chord still works
    /// (issue #134).
    var voiceOverRunning = false
    var backgroundDelivery: BackgroundDelivery = .unknown
    /// Halo's inactive time in total since the listener started, in seconds (D3 "Delivery evidence").
    var inactiveSeconds: TimeInterval = 0
    var key: DictationKey = .fn
    var keyBehavior: DictationKeyBehavior = .hold
    var controlOption = false
    var keySpace = true
    /// Voice commands, and that no model is installed or on its way for them (add-voice-commands D13).
    var commands = true
    var commandsNeedModel = false
    /// The main language, the ones added to it and the installed apps with a language of their own
    /// (add-writing-styles-and-languages D7).
    var language: DictationLanguage = .en
    var otherLanguages: [DictationLanguage] = []
    var appLanguages: [AppLanguage] = []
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
    /// The Mac can show the notch island (`IslandLiveLink.islandAvailable()`); fixtures keep the section.
    var notchAvailable = true
    // The notch (improve-notch-island D20).
    var openNotch: NotchOpenOn = .hover
    var trackpadFeedback = true
    var showRecentDictations = false
    /// Dictation history keeps dictations (Settings › Privacy).
    var historyOn = true
    var showControlsChord: String?
    var presentingChord: String?
    /// Reduce Motion, read by the Settings window (add-notch-membrane M15).
    var reduceMotion = false
    // Cleanup (add-dictation-cleanup D10).
    var cleanupEnabled = true
    var cleanupLists = true
    var cleanupMatchContext = true
    /// The installed apps of the effective rules-only list; ids that are not installed are kept but not listed.
    var rulesOnlyApps: [InstalledApp] = []
    /// The user changed the rules-only list, so Restore Defaults has an effect.
    var rulesOnlyCustomized = false
    /// S1-mini in the model store; nil reads as missing.
    var cleanupModel: ModelReadiness?
    var lowPower = false

    /// Each kind of writing with its installed apps and its style (add-writing-styles-and-languages D6).
    var styles: [KindOfWriting] = []

    /// An installed app whose language Halo remembers.
    struct AppLanguage: Equatable {
        var app: InstalledApp
        var language: DictationLanguage
    }

    /// One kind of writing as `CleanupSettings` has it.
    struct KindOfWriting: Equatable {
        var kind: WritingKind
        var apps: [InstalledApp]
        /// The apps that are also in "Keep my wording in", which wins.
        var keepingWording: Set<String>
        var style: WritingStyle
        var isCustomized: Bool
        /// Halo keeps signs of this kind's style, which Restore Defaults forgets.
        var hasSigns = false
        /// The habits that decide this kind's style now (D8).
        var learned: [WritingStyleRowsState.Learned] = []
    }

    /// The learning switches (add-personalization D16).
    var learn = true
    var screenNames = true

    /// Reads the stored settings; the rest stays as given. Without `cleanup` the cleanup values are the defaults, and
    /// without `personalization` both learning switches read on, their defaults.
    init(
        settings: DictationSettings, personalization: PersonalizationSettings? = nil, report: HealthReport,
        environment: InputEnvironment,
        listener: ListenerState = .listening, backgroundDelivery: BackgroundDelivery = .unknown,
        inactiveSeconds: TimeInterval = 0, speech: SpeechServiceStatus? = nil, ultraDownloading: Bool = false,
        level: Double = MicrophoneCapture.floor, cleanup: CleanupSettings? = nil, apps: AppLookup = .live,
        cleanupModel: ModelReadiness? = nil, lowPower: Bool = false, historyOn: Bool = true,
        shortcuts: ShortcutLookup = .fixed(), notchAvailable: Bool = true
    ) {
        self.notchAvailable = notchAvailable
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
        commands = settings.commands
        showHaloIn = settings.showHaloIn
        showLatency = settings.showLatency
        showLastDictation = settings.showLastDictation
        openNotch = settings.notchOpenOn
        trackpadFeedback = settings.trackpadFeedback
        showRecentDictations = settings.showRecentDictations
        self.historyOn = historyOn
        showControlsChord = Self.shortcutText(.showHaloControls, lookup: shortcuts)
        presentingChord = Self.shortcutText(.hideWhilePresenting, lookup: shortcuts)
        language = settings.mainLanguage
        otherLanguages = settings.otherLanguages
        appLanguages = settings.appLanguages.compactMap { id, language in
            apps.find(id).map { AppLanguage(app: $0, language: language) }
        }.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        microphone = settings.microphone
        microphoneName = settings.microphoneName
        learn = personalization?.learn ?? true
        screenNames = personalization?.screenNames ?? true
        if let cleanup {
            cleanupEnabled = cleanup.enabled
            cleanupLists = cleanup.lists
            cleanupMatchContext = cleanup.matchContext
        }
        let effective = cleanup?.effectiveRulesOnly ?? CleanupRouting.defaultRulesOnlyBundleIDs
        rulesOnlyApps = Self.installed(effective, apps: apps)
        styles = WritingKind.allCases.map { kind in
            let ids = cleanup?.apps(in: kind) ?? kind.defaultBundleIDs
            return KindOfWriting(
                kind: kind, apps: Self.installed(ids, apps: apps), keepingWording: ids.intersection(effective),
                style: cleanup?.writingStyle(for: kind) ?? .defaults(for: kind),
                isCustomized: cleanup?.isCustomized(kind) ?? false,
                hasSigns: cleanup?.habits.hasSigns(kind) ?? false,
                learned: (cleanup?.habitsInUse(for: kind) ?? []).map {
                    WritingStyleRowsState.Learned(trait: $0.trait, count: $0.habit.count, of: $0.habit.of)
                })
        }
        rulesOnlyCustomized = cleanup.map { !$0.rulesOnlyAdded.isEmpty || !$0.rulesOnlyRemoved.isEmpty } ?? false
        self.cleanupModel = cleanupModel
        self.lowPower = lowPower
    }

    /// The installed apps among `ids`: the terminals first, then by name.
    static func installed(_ ids: Set<String>, apps: AppLookup) -> [InstalledApp] {
        ids.compactMap(apps.find).sorted { left, right in
            let leftFixed = CleanupRouting.terminalBundleIDs.contains(left.id)
            let rightFixed = CleanupRouting.terminalBundleIDs.contains(right.id)
            if leftFixed != rightFixed { return leftFixed }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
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
        var state = S(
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
            voiceOverRunning: inputs.voiceOverRunning,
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
            notchAvailable: inputs.notchAvailable,
            openNotch: DictationSettingsViewState.OpenNotch(rawValue: inputs.openNotch.rawValue) ?? .hover,
            trackpadFeedback: inputs.trackpadFeedback,
            showRecentDictations: inputs.showRecentDictations,
            historyOn: inputs.historyOn,
            reduceMotion: inputs.reduceMotion,
            showControlsChord: inputs.showControlsChord,
            presentingChord: inputs.presentingChord,
            cleanup: cleanup(inputs, locale: locale),
            writingStyle: writingStyle(inputs, locale: locale),
            learn: inputs.learn,
            screenNames: inputs.screenNames,
            addedLanguages: inputs.otherLanguages.map { language in
                S.AddedLanguage(
                    id: language.rawValue, name: language.displayName(locale: locale),
                    beta: languages(locale: locale).first { $0.id == language.rawValue }?.beta ?? false,
                    availability: availability(
                        language, speech: inputs.speech, downloading: inputs.ultraDownloading))
            },
            appLanguages: inputs.appLanguages.map {
                S.AppLanguage(
                    id: $0.app.id, name: $0.app.name, iconKey: $0.app.path, language: $0.language.rawValue)
            }
        )
        state.protectionOverride = report.regime == .protectionOverride
        state.commands = inputs.commands
        state.commandsNeedModel = inputs.commandsNeedModel
        return state
    }

    /// The Writing style section (add-writing-styles-and-languages D6): each kind's apps and style, and what a style
    /// does in the languages the owner dictates in.
    static func writingStyle(_ inputs: SettingsInputs, locale: Locale) -> WritingStyleRowsState {
        typealias S = WritingStyleRowsState
        return S(
            enabled: inputs.cleanupEnabled,
            rows: inputs.styles.map { kind in
                S.Row(
                    kind: kind.kind,
                    apps: kind.apps.map {
                        S.App(
                            id: $0.id, name: $0.name, iconKey: $0.path,
                            keepsWording: kind.keepingWording.contains($0.id))
                    },
                    summary: kind.style.summary, learned: kind.learned, isCustomized: kind.isCustomized,
                    hasSigns: kind.hasSigns, preset: kind.style.preset, finalPeriod: kind.style.finalPeriod,
                    lowercase: kind.style.lowercase)
            },
            languages: ([inputs.language] + inputs.otherLanguages).map {
                S.Language(name: $0.displayName(locale: locale), reach: StyleReach($0))
            })
    }

    /// The Cleanup section (D10): the switches, the installed rules-only apps, S1-mini in the store and in the
    /// service, the dictation language and Low Power Mode.
    static func cleanup(_ inputs: SettingsInputs, locale: Locale) -> CleanupRowsState {
        let language = inputs.language.rawValue
        return CleanupRowsState(
            enabled: inputs.cleanupEnabled,
            lists: inputs.cleanupLists,
            matchContext: inputs.cleanupMatchContext,
            apps: inputs.rulesOnlyApps.map {
                CleanupRowsState.App(
                    id: $0.id, name: $0.name, iconKey: $0.path,
                    isFixed: CleanupRouting.terminalBundleIDs.contains($0.id))
            },
            model: cleanupModel(inputs.cleanupModel),
            service: cleanupService(inputs.speech?.cleanup),
            language: language,
            languageName: languages(locale: locale).first { $0.id == language }?.name ?? language,
            alsoEnglish: inputs.otherLanguages.contains(.en),
            lowPower: inputs.lowPower,
            isCustomized: inputs.rulesOnlyCustomized)
    }

    private static func cleanupModel(_ readiness: ModelReadiness?) -> CleanupRowsState.Model {
        switch readiness {
        // A paused download keeps its bytes; Download S1-mini resumes it (add-llm-service D12).
        case .missing, .paused, nil: .missing
        case .queued: .downloading(percent: 0)
        case .downloading(let completed, let total):
            .downloading(percent: total > 0 ? Int(min(completed, total) * 100 / total) : 0)
        case .verifying: .verifying
        case .ready: .ready
        case .failed: .failed
        }
    }

    /// Nil until the service answers, which reads as starting.
    private static func cleanupService(_ state: SpeechEngineState?) -> CleanupRowsState.Service {
        switch state {
        case .ready: .ready
        case .failed: .failed
        case .notInstalled, .loading, nil: .starting
        }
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

    static func typing(_ scope: ControlScope) -> DictationSettingsViewState.Typing {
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

    /// A "Keep my wording in" row's icon: the app's own icon from its path.
    static func appIcon(_ path: String) -> Image {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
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

/// An installed app as the "Keep my wording in" list shows it.
struct InstalledApp: Equatable {
    var id: String
    var name: String
    var path: String
}

/// Finds an installed app by bundle id. The live lookup asks Launch Services; tests and fixtures pass fixed apps.
struct AppLookup {
    var find: @MainActor (String) -> InstalledApp?

    static let live = AppLookup { id in
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return InstalledApp(id: id, name: displayName(url), path: url.path)
    }

    /// The name Finder shows, without the extension.
    static func displayName(_ url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func fixed(_ apps: [InstalledApp]) -> AppLookup {
        AppLookup { id in apps.first { $0.id == id } }
    }
}

/// Low Power Mode, kept current from `NSProcessInfoPowerStateDidChange` so the Settings Status row follows it with
/// the window open (D10).
@MainActor @Observable final class LowPowerState {
    private(set) var isOn: Bool
    @ObservationIgnored private let read: @MainActor () -> Bool
    @ObservationIgnored private var token: (any NSObjectProtocol)?
    @ObservationIgnored private let center: NotificationCenter

    init(
        center: NotificationCenter = .default,
        read: @escaping @MainActor () -> Bool = {
            ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    ) {
        self.center = center
        self.read = read
        isOn = read()
        // The notification arrives on any thread; the main queue brings it to the main actor.
        token = center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    isolated deinit {
        if let token { center.removeObserver(token) }
    }

    func refresh() {
        let value = read()
        if value != isOn { isOn = value }
    }
}
