import Foundation
import Observation

/// The learning switches of Settings › Dictation › Learning (add-personalization D16) over an injected
/// `UserDefaults`, so tests use a suite. Each value is read once at init and written on every change.
@MainActor @Observable public final class PersonalizationSettings {
    public enum Key {
        public static let learn = "personalization.learn"
        public static let screenNames = "personalization.screenNames"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Learn from my corrections (D11, D12, D13). On by default.
    public var learn: Bool {
        didSet { defaults.set(learn, forKey: Key.learn) }
    }

    /// Use names on screen (D8, D9). On by default.
    public var screenNames: Bool {
        didSet { defaults.set(screenNames, forKey: Key.screenNames) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        learn = defaults.object(forKey: Key.learn) as? Bool ?? true
        screenNames = defaults.object(forKey: Key.screenNames) as? Bool ?? true
    }

    /// Puts both switches back to their defaults (Reset Settings). The dictionary and snippets are library data and
    /// stay.
    public func reset() {
        learn = true
        screenNames = true
    }
}
