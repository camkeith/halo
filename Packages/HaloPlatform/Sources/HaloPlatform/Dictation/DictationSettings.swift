import Foundation
import HaloCore
import Observation

/// The stored dictation settings (add-dictation design.md D11) over an injected `UserDefaults`, so tests use a
/// suite. Each value is read once at init and written on every change; a missing or unknown stored value reads as
/// the default. Recorded shortcuts are not here: KeyboardShortcuts keeps them in `UserDefaults.standard` (D4).
@MainActor @Observable public final class DictationSettings {
    /// The defaults keys (D11).
    public enum Key {
        public static let language = "dictation.language"
        /// The languages the owner added to the main one, in order (add-writing-styles-and-languages D7).
        public static let otherLanguages = "dictation.otherLanguages"
        /// The language remembered for each app, `[bundle id: code]`.
        public static let appLanguages = "dictation.appLanguages"
        public static let key = "dictation.key"
        public static let keyBehavior = "dictation.keyBehavior"
        public static let controlOption = "dictation.controlOption"
        public static let keySpace = "dictation.keySpace"
        public static let commands = "dictation.commands"
        public static let microphone = "dictation.microphone"
        /// The chosen microphone's name as last seen, for the missing-device line (D6, D14).
        public static let microphoneName = "dictation.microphoneName"
        /// A `SpeechEngineID` raw value, or absent for Automatic.
        public static let speechPin = "dictation.speechPin"
        /// `automatic`, `notch` or `floatingBar` (add-notch-island D15).
        public static let showHaloIn = "dictation.showHaloIn"
        public static let showLatency = "dictation.showLatency"
        public static let showLastDictation = "dictation.showLastDictation"
        /// The notch's recent dictations shelf (improve-notch-island D15, O8).
        public static let showRecentDictations = "dictation.notch.showRecent"
        /// "Announce when listening starts" (improve-notch-island D18).
        public static let announceListening = "notices.announceListening"
        /// "Open the notch": `hover` (default) or `click` (improve-notch-island D20).
        public static let notchOpenOn = "dictation.notch.openOn"
        /// "Trackpad feedback when the notch opens" (O12).
        public static let trackpadFeedback = "dictation.notch.trackpadFeedback"
        /// The one-time "Presenting? <chord> hides Halo" hint has shown (D8).
        public static let presentingHintShown = "dictation.notch.presentingHintShown"
        /// The one-time T1 tip has shown (D16).
        public static let tipShown = "dictation.notch.tipShown"
        /// How many "Paste sent." notices the store edition has shown (add-macos-testflight D3).
        public static let pasteNoticesShown = "notices.pasteSentShown"
        /// "Show when Halo needs attention" (the P2 switch, D20).
        public static let showAttentionNotices = "notices.showAttention"
        /// "Show background notices" (the P3 switch, D20).
        public static let showBackgroundNotices = "notices.showBackground"
        /// "Keep notices on screen": `standard`, `longer` or `untilClosed` (D20).
        public static let keepNoticesOnScreen = "notices.keepOnScreen"
    }

    /// The stored value of `dictation.microphone` for Automatic; any other value is a device UID.
    static let automaticValue = "automatic"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let globe: @MainActor () -> GlobeKeyAction

    /// The main dictation language, default English (synthesis D25). Halo never detects it. Meetings, Always-on,
    /// Try it, Teach Halo and calibration use it, and so does every app without a language of its own.
    public private(set) var mainLanguage: DictationLanguage {
        didSet { defaults.set(mainLanguage.rawValue, forKey: Key.language) }
    }

    /// The languages the owner added, in order; never the main one (add-writing-styles-and-languages D7).
    public private(set) var otherLanguages: [DictationLanguage] {
        didSet { defaults.set(otherLanguages.map(\.rawValue), forKey: Key.otherLanguages) }
    }

    /// The language remembered for each app, by bundle id. An app without a row follows the main language.
    public private(set) var appLanguages: [String: DictationLanguage] {
        didSet { defaults.set(appLanguages.mapValues(\.rawValue), forKey: Key.appLanguages) }
    }

    /// The bundle id of the app a dictation started now would go to, Halo's own when its composer has the focus. The
    /// App sets it; without it the main language is the only one.
    @ObservationIgnored public var frontApp: @MainActor () -> String? = { nil }

    /// The language a dictation started now uses: the one remembered for the app in front, else the main one. The
    /// controller reads it once at key-down, so a session keeps its language. Setting it sets the main language.
    public var language: DictationLanguage {
        get { otherLanguages.isEmpty ? mainLanguage : language(for: frontApp()) }
        set { setMainLanguage(newValue) }
    }

    /// Whether a language has been stored (onboarding's Try it stores its default on entry when not, D12).
    public var hasStoredLanguage: Bool { defaults.string(forKey: Key.language) != nil }

    /// The key held to dictate, default Fn.
    public var key: DictationKey {
        didSet { defaults.set(key.rawValue, forKey: Key.key) }
    }

    /// Whether `dictation.key` was ever written (onboarding stores a starting key only when not,
    /// add-onboarding-shortcuts D20).
    public var hasStoredKey: Bool { defaults.object(forKey: Key.key) != nil }

    /// The key Halo tells the user to press (add-onboarding-shortcuts D20): Control and Option while the stored
    /// key is Fn, the fallback chord is on and the Globe key does something; otherwise the stored key.
    public func instructedKey(globeActs: Bool) -> DictationKey {
        key == .fn && controlOption && globeActs ? .controlOption : key
    }

    /// The instructed key with the Globe key's current action (the library, the island, Diagnostics).
    public var instructedKey: DictationKey { instructedKey(globeActs: globe().acts) }

    /// The key to advertise. VoiceOver reserves Control and Option, including when it is the optional Fn fallback.
    /// The configured key remains unchanged and Fn still has its own route.
    public func availableInstructionKey(voiceOverRunning: Bool) -> DictationKey? {
        let instructed = instructedKey
        guard voiceOverRunning else { return instructed }
        return key == .controlOption ? nil : key
    }

    // MARK: Languages (add-writing-styles-and-languages D7)

    /// Every language the owner dictates in, the main one first.
    public var languages: [DictationLanguage] { [mainLanguage] + otherLanguages }

    public var usesSeveralLanguages: Bool { !otherLanguages.isEmpty }

    /// The language to show and say with a dictation started now; nil with one language, which needs no telling.
    public var shownLanguage: DictationLanguage? { usesSeveralLanguages ? language : nil }

    /// The language of one app: the remembered one while the owner still dictates in it, else the main one.
    public func language(for bundleID: String?) -> DictationLanguage {
        guard let bundleID, let remembered = appLanguages[bundleID], languages.contains(remembered) else {
            return mainLanguage
        }
        return remembered
    }

    /// Makes `language` the main one. An added language and the old main one change places, so none is lost.
    public func setMainLanguage(_ language: DictationLanguage) {
        if let index = otherLanguages.firstIndex(of: language) { otherLanguages[index] = mainLanguage }
        // Written even when it is the same: onboarding stores its default this way (`hasStoredLanguage`).
        mainLanguage = language
        forgetUnusedLanguages()
    }

    public func addLanguage(_ language: DictationLanguage) {
        guard !languages.contains(language) else { return }
        otherLanguages.append(language)
    }

    /// Removes an added language. Its apps follow the main one again.
    public func removeLanguage(_ language: DictationLanguage) {
        guard otherLanguages.contains(language) else { return }
        otherLanguages.removeAll { $0 == language }
        forgetUnusedLanguages()
    }

    /// What a choice changed, for Undo.
    public enum LanguageChange: Sendable, Equatable {
        /// The app's earlier row, nil when it followed the main language.
        case app(String, previous: DictationLanguage?)
        case main(previous: DictationLanguage)
    }

    /// Remembers `language` for an app, or makes it the main one with no app in front. The main language keeps no row,
    /// so that app follows it from then on. A language the owner does not dictate in changes nothing.
    @discardableResult
    public func choose(_ language: DictationLanguage, for bundleID: String?) -> LanguageChange {
        guard let bundleID else {
            let previous = mainLanguage
            if languages.contains(language) { setMainLanguage(language) }
            return .main(previous: previous)
        }
        let previous = appLanguages[bundleID]
        if languages.contains(language) { appLanguages[bundleID] = language == mainLanguage ? nil : language }
        return .app(bundleID, previous: previous)
    }

    /// Undoes a `choose`.
    public func restore(_ change: LanguageChange) {
        switch change {
        case .app(let bundleID, let previous):
            appLanguages[bundleID] = previous.flatMap { languages.contains($0) ? $0 : nil }
        case .main(let previous): setMainLanguage(previous)
        }
    }

    /// The app follows the main language again.
    public func forgetLanguage(of bundleID: String) { appLanguages[bundleID] = nil }

    /// The language after `language` in the owner's list, for the Switch language shortcut; nil with one language.
    public func languageAfter(_ language: DictationLanguage) -> DictationLanguage? {
        guard usesSeveralLanguages else { return nil }
        let index = languages.firstIndex(of: language) ?? languages.count - 1
        return languages[(index + 1) % languages.count]
    }

    /// Rows for a language the owner no longer dictates in are gone for good, so adding it again starts fresh.
    private func forgetUnusedLanguages() {
        let kept = appLanguages.filter { languages.contains($0.value) }
        if kept.count != appLanguages.count { appLanguages = kept }
    }

    /// Hold to talk (default) or tap to toggle.
    public var keyBehavior: DictationKeyBehavior {
        didSet { defaults.set(keyBehavior.rawValue, forKey: Key.keyBehavior) }
    }

    /// The user's explicit Control and Option choice; nil until they make one.
    private var controlOptionChoice: Bool? {
        didSet { defaults.set(controlOptionChoice, forKey: Key.controlOption) }
    }

    /// The Control and Option chord also starts dictation. Without an explicit choice it is on when the Globe key
    /// does something other than Do Nothing, or is not read (then onboarding already leads with the chord), else off (D4). It
    /// reads true while the key is Control and Option (add-onboarding-shortcuts D2); the setter still stores the
    /// explicit choice, which applies again when another key is chosen.
    public var controlOption: Bool {
        get { key == .controlOption || (controlOptionChoice ?? (globe() != .doNothing)) }
        set { controlOptionChoice = newValue }
    }

    /// The stored Fn + Space choice, default on (spike S1).
    private var keySpaceChoice: Bool {
        didSet { defaults.set(keySpaceChoice, forKey: Key.keySpace) }
    }

    /// Fn + Space locks hands-free. Effective only when the key is Fn, so it reads false for the other keys (D4).
    public var keySpace: Bool {
        get { key == .fn && keySpaceChoice }
        set { keySpaceChoice = newValue }
    }

    /// Voice commands: the dictation key with Control (add-voice-commands D13).
    public var commands: Bool {
        didSet { defaults.set(commands, forKey: Key.commands) }
    }

    /// Automatic, or one input device by its UID (D6).
    public var microphone: MicrophoneSelection {
        didSet {
            switch microphone {
            case .automatic: defaults.set(Self.automaticValue, forKey: Key.microphone)
            case .device(let uid): defaults.set(uid, forKey: Key.microphone)
            }
        }
    }

    /// The chosen device's name as last seen; set it with the UID when the user picks a device.
    public var microphoneName: String? {
        didSet { defaults.set(microphoneName, forKey: Key.microphoneName) }
    }

    /// Where Halo draws capture: `automatic`, `notch` or `floatingBar`. Stored as a string so this package
    /// does not import HaloUI.
    public var showHaloIn: String {
        didSet { defaults.set(showHaloIn, forKey: Key.showHaloIn) }
    }

    /// Shows the struck latency figure. On by default.
    public var showLatency: Bool {
        didSet { defaults.set(showLatency, forKey: Key.showLatency) }
    }

    /// Shows the last dictation in the notch dial. On by default.
    public var showLastDictation: Bool {
        didSet { defaults.set(showLastDictation, forKey: Key.showLastDictation) }
    }

    /// Shows the recent dictations shelf in the notch. Off by default (improve-notch-island O8).
    public var showRecentDictations: Bool {
        didSet { defaults.set(showRecentDictations, forKey: Key.showRecentDictations) }
    }

    /// "Announce when listening starts": speak on headphones and play a tone on speakers by default (O18).
    public var announceListening: AnnounceListening {
        didSet { defaults.set(announceListening.rawValue, forKey: Key.announceListening) }
    }

    /// "Open the notch": on hover (default) or on click (improve-notch-island D20).
    public var notchOpenOn: NotchOpenOn {
        didSet { defaults.set(notchOpenOn.rawValue, forKey: Key.notchOpenOn) }
    }

    /// One trackpad haptic when a hover opens the notch's dial. On by default (O12).
    public var trackpadFeedback: Bool {
        didSet { defaults.set(trackpadFeedback, forKey: Key.trackpadFeedback) }
    }

    /// The dial's one-time "Presenting? <chord> hides Halo" hint has shown (D8).
    public var presentingHintShown: Bool {
        didSet { defaults.set(presentingHintShown, forKey: Key.presentingHintShown) }
    }

    /// The one-time T1 tip has shown (D16).
    public var tipShown: Bool {
        didSet { defaults.set(tipShown, forKey: Key.tipShown) }
    }

    /// How many of the store edition's "Paste sent." notices have shown (add-macos-testflight D3); it stops at
    /// `pasteNoticeLimit`.
    public var pasteNoticesShown: Int {
        didSet { defaults.set(pasteNoticesShown, forKey: Key.pasteNoticesShown) }
    }
    public static let pasteNoticeLimit = 3

    /// "Show when Halo needs attention": P2 notices draw. On by default.
    public var showAttentionNotices: Bool {
        didSet { defaults.set(showAttentionNotices, forKey: Key.showAttentionNotices) }
    }

    /// "Show background notices": P3 notices draw. On by default.
    public var showBackgroundNotices: Bool {
        didSet { defaults.set(showBackgroundNotices, forKey: Key.showBackgroundNotices) }
    }

    /// "Keep notices on screen": Standard by default.
    public var keepNoticesOnScreen: KeepNoticesOnScreen {
        didSet { defaults.set(keepNoticesOnScreen.rawValue, forKey: Key.keepNoticesOnScreen) }
    }

    /// The speech engine to prefer, or nil for the automatic table. A pin the service cannot serve falls back.
    public var speechPin: SpeechEngineID? {
        didSet {
            if let speechPin {
                defaults.set(speechPin.rawValue, forKey: Key.speechPin)
            } else {
                defaults.removeObject(forKey: Key.speechPin)
            }
        }
    }

    /// - Parameter globe: what the Globe key does now, read each time `controlOption` has no stored choice.
    public init(defaults: UserDefaults, globe: @escaping @MainActor () -> GlobeKeyAction) {
        self.defaults = defaults
        self.globe = globe
        let main = defaults.string(forKey: Key.language).flatMap(DictationLanguage.init(rawValue:)) ?? .en
        var others: [DictationLanguage] = []
        for code in defaults.stringArray(forKey: Key.otherLanguages) ?? [] {
            guard let language = DictationLanguage(rawValue: code), language != main, !others.contains(language) else {
                continue
            }
            others.append(language)
        }
        mainLanguage = main
        otherLanguages = others
        appLanguages = (defaults.dictionary(forKey: Key.appLanguages) as? [String: String] ?? [:])
            .compactMapValues(DictationLanguage.init(rawValue:))
            .filter { $0.value == main || others.contains($0.value) }
        key = defaults.string(forKey: Key.key).flatMap(DictationKey.init(rawValue:)) ?? .fn
        keyBehavior = defaults.string(forKey: Key.keyBehavior).flatMap(DictationKeyBehavior.init(rawValue:)) ?? .hold
        controlOptionChoice = defaults.object(forKey: Key.controlOption) as? Bool
        keySpaceChoice = defaults.object(forKey: Key.keySpace) as? Bool ?? true
        commands = defaults.object(forKey: Key.commands) as? Bool ?? true
        microphone =
            switch defaults.string(forKey: Key.microphone) {
            case nil, Self.automaticValue?, ""?: .automatic
            case let uid?: .device(uid: uid)
            }
        microphoneName = defaults.string(forKey: Key.microphoneName)
        speechPin = defaults.string(forKey: Key.speechPin).flatMap(SpeechEngineID.init(rawValue:))
        showHaloIn = defaults.string(forKey: Key.showHaloIn) ?? "automatic"
        showLatency = defaults.object(forKey: Key.showLatency) as? Bool ?? true
        showLastDictation = defaults.object(forKey: Key.showLastDictation) as? Bool ?? true
        showRecentDictations = defaults.object(forKey: Key.showRecentDictations) as? Bool ?? false
        announceListening =
            defaults.string(forKey: Key.announceListening).flatMap(AnnounceListening.init(rawValue:))
            ?? .headphonesElseTone
        notchOpenOn = defaults.string(forKey: Key.notchOpenOn).flatMap(NotchOpenOn.init(rawValue:)) ?? .hover
        trackpadFeedback = defaults.object(forKey: Key.trackpadFeedback) as? Bool ?? true
        presentingHintShown = defaults.object(forKey: Key.presentingHintShown) as? Bool ?? false
        tipShown = defaults.object(forKey: Key.tipShown) as? Bool ?? false
        pasteNoticesShown = defaults.integer(forKey: Key.pasteNoticesShown)
        showAttentionNotices = defaults.object(forKey: Key.showAttentionNotices) as? Bool ?? true
        showBackgroundNotices = defaults.object(forKey: Key.showBackgroundNotices) as? Bool ?? true
        keepNoticesOnScreen =
            defaults.string(forKey: Key.keepNoticesOnScreen).flatMap(KeepNoticesOnScreen.init(rawValue:)) ?? .standard
    }

    /// Puts the dictation choices back to their defaults. The login item registration is left as it is.
    public func resetDictation() {
        otherLanguages = []
        appLanguages = [:]
        mainLanguage = .en
        key = .fn
        keyBehavior = .hold
        controlOptionChoice = nil
        defaults.removeObject(forKey: Key.controlOption)
        keySpaceChoice = true
        commands = true
        microphone = .automatic
        microphoneName = nil
        speechPin = nil
        showHaloIn = "automatic"
        showLatency = true
        showLastDictation = true
        showRecentDictations = false
        announceListening = .headphonesElseTone
        notchOpenOn = .hover
        trackpadFeedback = true
        presentingHintShown = false
        tipShown = false
        pasteNoticesShown = 0
        showAttentionNotices = true
        showBackgroundNotices = true
        keepNoticesOnScreen = .standard
    }
}

/// "Open the notch" (improve-notch-island D20).
public enum NotchOpenOn: String, Sendable, CaseIterable {
    case hover, click
}

/// "Keep notices on screen" (improve-notch-island D20): Longer doubles every life; Until I close them keeps P0 and P1
/// until closed.
public enum KeepNoticesOnScreen: String, Sendable, CaseIterable {
    case standard, longer, untilClosed
}
