import Foundation
import HaloCore
import Observation

/// How long Always-on keeps audio before crypto-shredding it: a hard limit from each recording's start, whether or not
/// its transcript was written (add-always-on D9).
public enum AlwaysOnAudioRetention: String, Sendable, CaseIterable, Equatable {
    case oneHour
    case sixHours
    case oneDay
    case threeDays
    case sevenDays

    public var seconds: TimeInterval {
        switch self {
        case .oneHour: 3_600
        case .sixHours: 6 * 3_600
        case .oneDay: 86_400
        case .threeDays: 3 * 86_400
        case .sevenDays: 7 * 86_400
        }
    }

    public var title: String {
        switch self {
        case .oneHour: "1 hour"
        case .sixHours: "6 hours"
        case .oneDay: "24 hours"
        case .threeDays: "3 days"
        case .sevenDays: "7 days"
        }
    }
}

/// How long Always-on keeps what it heard (the words) before erasing the conversation (add-always-on D9).
public enum AlwaysOnTextRetention: String, Sendable, CaseIterable, Equatable {
    case thirtyDays
    case ninetyDays
    case oneYear
    case forever

    /// Nil keeps the words with no end date.
    public var seconds: TimeInterval? {
        switch self {
        case .thirtyDays: 30 * 86_400
        case .ninetyDays: 90 * 86_400
        case .oneYear: 365 * 86_400
        case .forever: nil
        }
    }

    public var title: String {
        switch self {
        case .thirtyDays: "30 days"
        case .ninetyDays: "90 days"
        case .oneYear: "1 year"
        case .forever: "Forever"
        }
    }
}

/// Stored Always-on choices (add-always-on D4). Nothing here starts recording: the controller reads the stored
/// intent at launch and writes it only from the owner's own actions. Reset Settings leaves every key alone, since a
/// reset could lengthen what is kept. Reading never writes.
///
/// Every key is read from the app's own persistent domain only. `UserDefaults` also answers from the argument
/// domain (`-alwaysOn.isOn YES` on the command line) and the global domain, which would turn Always-on on or skip
/// consent without the owner's choice (D5).
@MainActor @Observable public final class AlwaysOnSettings {
    public enum Key {
        public static let audioRetention = "alwaysOn.audioRetention"
        public static let textRetention = "alwaysOn.textRetention"
        public static let isOn = "alwaysOn.isOn"
        public static let ownerPaused = "alwaysOn.ownerPaused"
        public static let ranCleanly = "alwaysOn.ranCleanly"
        public static let consentVersion = "alwaysOn.consentVersion"
        public static let consentAt = "alwaysOn.consentAt"

        /// Every key this type reads or writes.
        public static let all = [
            audioRetention, textRetention, isOn, ownerPaused, ranCleanly, consentVersion, consentAt,
        ]
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let domain: String

    /// Rolling window for Always-on audio. Default 24 hours; the longest choice is 7 days.
    public var audioRetention: AlwaysOnAudioRetention {
        didSet { defaults.set(audioRetention.rawValue, forKey: Key.audioRetention) }
    }

    /// How long the words are kept. Default 90 days.
    public var textRetention: AlwaysOnTextRetention {
        didSet { defaults.set(textRetention.rawValue, forKey: Key.textRetention) }
    }

    /// The owner turned Always-on on and has not turned it off.
    public private(set) var isOn: Bool
    /// The owner paused it; only Resume clears this.
    public private(set) var ownerPaused: Bool
    /// The version of `AlwaysOnConsentText` the owner agreed to, nil before the first agreement.
    public private(set) var consentVersion: Int?
    /// When the owner agreed.
    public private(set) var consentAt: Date?

    /// `domain` names the persistent domain `defaults` writes to: the bundle identifier for `.standard`, the suite
    /// name for a suite.
    public init(defaults: UserDefaults, domain: String) {
        self.defaults = defaults
        self.domain = domain
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        audioRetention =
            (stored[Key.audioRetention] as? String).flatMap(AlwaysOnAudioRetention.init(rawValue:)) ?? .oneDay
        textRetention =
            (stored[Key.textRetention] as? String).flatMap(AlwaysOnTextRetention.init(rawValue:)) ?? .ninetyDays
        isOn = stored[Key.isOn] as? Bool ?? false
        ownerPaused = stored[Key.ownerPaused] as? Bool ?? false
        consentVersion = stored[Key.consentVersion] as? Int
        consentAt = stored[Key.consentAt] as? Date
    }

    /// False after a run that did not end cleanly: written false when Always-on turns on or is restored, true only
    /// when it turns off and when Halo quits. Missing reads as true.
    public var ranCleanly: Bool {
        defaults.persistentDomain(forName: domain)?[Key.ranCleanly] as? Bool ?? true
    }

    /// True when the consent sheet must show before Always-on may turn on.
    public var needsConsent: Bool {
        AlwaysOnConsentText.needsSheet(storedVersion: consentVersion)
    }

    /// The consent sheet's text with the current windows and `chord` filled in.
    public func consentText(chord: String?) -> AlwaysOnConsentText {
        AlwaysOnConsentText(
            wordsKept: textRetention.seconds == nil ? nil : textRetention.title, audioKept: audioRetention.title,
            chord: chord)
    }

    /// The owner agreed to the current consent text.
    public func recordConsent(at date: Date) {
        consentVersion = AlwaysOnConsentText.version
        consentAt = date
        defaults.set(AlwaysOnConsentText.version, forKey: Key.consentVersion)
        defaults.set(date, forKey: Key.consentAt)
    }

    /// Always-on turned on, or was restored at launch: from now on an exit before `markCleanExit()` or `markOff()`
    /// is not clean. Written at once, so a crash right after still reads it.
    public func markRunning() {
        isOn = true
        defaults.set(true, forKey: Key.isOn)
        defaults.set(false, forKey: Key.ranCleanly)
        defaults.synchronize()
    }

    /// The owner turned it off: the intent and the owner's pause are gone, and the run ended cleanly.
    public func markOff() {
        isOn = false
        ownerPaused = false
        defaults.set(false, forKey: Key.isOn)
        defaults.set(false, forKey: Key.ownerPaused)
        defaults.set(true, forKey: Key.ranCleanly)
    }

    /// Halo quits normally. The controller leaves this out while a wait for Resume is not answered or a stored On was
    /// not restored, so the next launch still reads how the earlier run ended.
    public func markCleanExit() {
        defaults.set(true, forKey: Key.ranCleanly)
    }

    /// The owner paused (true) or resumed (false).
    public func setOwnerPaused(_ paused: Bool) {
        ownerPaused = paused
        defaults.set(paused, forKey: Key.ownerPaused)
    }
}
