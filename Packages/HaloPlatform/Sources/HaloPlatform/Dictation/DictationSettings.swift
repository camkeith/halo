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
        public static let key = "dictation.key"
        public static let keyBehavior = "dictation.keyBehavior"
        public static let controlOption = "dictation.controlOption"
        public static let keySpace = "dictation.keySpace"
        public static let microphone = "dictation.microphone"
        /// The chosen microphone's name as last seen, for the missing-device line (D6, D14).
        public static let microphoneName = "dictation.microphoneName"
        public static let loginItemOffered = "general.loginItemOffered"
        /// A `SpeechEngineID` raw value, or absent for Automatic.
        public static let speechPin = "dictation.speechPin"
        /// `automatic`, `notch` or `floatingBar` (add-notch-island D15).
        public static let showHaloIn = "dictation.showHaloIn"
        public static let showLatency = "dictation.showLatency"
        public static let showLastDictation = "dictation.showLastDictation"
    }

    /// The stored value of `dictation.microphone` for Automatic; any other value is a device UID.
    static let automaticValue = "automatic"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let globe: @MainActor () -> GlobeKeyAction

    /// The explicit dictation language, default English (synthesis D25). Halo never detects it.
    public var language: DictationLanguage {
        didSet { defaults.set(language.rawValue, forKey: Key.language) }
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
    public var instructedKey: DictationKey { instructedKey(globeActs: globe() != .doNothing) }

    /// The key to advertise. VoiceOver reserves Control and Option, including when it is the optional Fn fallback.
    /// The configured key remains unchanged and Fn still has its own route.
    public func availableInstructionKey(voiceOverRunning: Bool) -> DictationKey? {
        let instructed = instructedKey
        guard voiceOverRunning else { return instructed }
        return key == .controlOption ? nil : key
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
    /// does something other than Do Nothing (then onboarding already leads with the chord), else off (D4). It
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

    /// Onboarding has registered Halo to open at login once (D11 General).
    public var loginItemOffered: Bool {
        didSet { defaults.set(loginItemOffered, forKey: Key.loginItemOffered) }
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
        language = defaults.string(forKey: Key.language).flatMap(DictationLanguage.init(rawValue:)) ?? .en
        key = defaults.string(forKey: Key.key).flatMap(DictationKey.init(rawValue:)) ?? .fn
        keyBehavior = defaults.string(forKey: Key.keyBehavior).flatMap(DictationKeyBehavior.init(rawValue:)) ?? .hold
        controlOptionChoice = defaults.object(forKey: Key.controlOption) as? Bool
        keySpaceChoice = defaults.object(forKey: Key.keySpace) as? Bool ?? true
        microphone =
            switch defaults.string(forKey: Key.microphone) {
            case nil, Self.automaticValue?, ""?: .automatic
            case let uid?: .device(uid: uid)
            }
        microphoneName = defaults.string(forKey: Key.microphoneName)
        loginItemOffered = defaults.object(forKey: Key.loginItemOffered) as? Bool ?? false
        speechPin = defaults.string(forKey: Key.speechPin).flatMap(SpeechEngineID.init(rawValue:))
        showHaloIn = defaults.string(forKey: Key.showHaloIn) ?? "automatic"
        showLatency = defaults.object(forKey: Key.showLatency) as? Bool ?? true
        showLastDictation = defaults.object(forKey: Key.showLastDictation) as? Bool ?? true
    }

    /// Puts the dictation choices back to their defaults. The login item registration is left as it is.
    public func resetDictation() {
        language = .en
        key = .fn
        keyBehavior = .hold
        controlOptionChoice = nil
        defaults.removeObject(forKey: Key.controlOption)
        keySpaceChoice = true
        microphone = .automatic
        microphoneName = nil
        speechPin = nil
        showHaloIn = "automatic"
        showLatency = true
        showLastDictation = true
    }
}
