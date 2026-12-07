import Foundation
import Observation

/// Keep meeting audio (add-meeting-capture D6, D17; synthesis section 11): the transcript text is always kept.
public enum MeetingAudioRetention: String, Sendable, CaseIterable, Equatable {
    case sevenDays
    case thirtyDays
    case ninetyDays
    case untilTranscribed
    case forever

    public var title: String {
        switch self {
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        case .ninetyDays: "90 days"
        case .untilTranscribed: "Until transcribed"
        case .forever: "Forever"
        }
    }

    /// The audio window: 0 until the final transcript is written, nil for Forever.
    public var seconds: TimeInterval? {
        switch self {
        case .sevenDays: 7 * 86_400
        case .thirtyDays: 30 * 86_400
        case .ninetyDays: 90 * 86_400
        case .untilTranscribed: 0
        case .forever: nil
        }
    }
}

/// Stored meeting preferences (add-meeting-capture D17) in an injected `UserDefaults`, so tests use a suite.
@MainActor @Observable public final class MeetingSettings {
    public enum Key {
        public static let askWhenCallStarts = "meetings.askWhenCallStarts"
        public static let autoStopSilence = "meetings.autoStopSilence"
        public static let consentReminder = "meetings.consentReminder"
        public static let consentShown = "meetings.consentShown"
        public static let firstUseDone = "meetings.firstUseDone"
        public static let presentingHintShown = "meetings.presentingHintShown"
        public static let audioRetention = "meetings.audioRetention"
        public static let lastProbe = "meetings.lastProbe"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Ask to record when a call starts (D12). Default on.
    public var askWhenCallStarts: Bool {
        didSet { defaults.set(askWhenCallStarts, forKey: Key.askWhenCallStarts) }
    }

    /// Stop after 15 minutes without speech (D12). Default on.
    public var autoStopSilence: Bool {
        didSet { defaults.set(autoStopSilence, forKey: Key.autoStopSilence) }
    }

    /// Remind me to tell people I'm recording (D15). Default on.
    public var consentReminder: Bool {
        didSet { defaults.set(consentReminder, forKey: Key.consentReminder) }
    }

    /// The first-use consent was continued (D14).
    public var consentShown: Bool {
        didSet { defaults.set(consentShown, forKey: Key.consentShown) }
    }

    /// The first-use window was completed (D14).
    public var firstUseDone: Bool {
        didSet { defaults.set(firstUseDone, forKey: Key.firstUseDone) }
    }

    /// The presenting hint was shown once (D15).
    public var presentingHintShown: Bool {
        didSet { defaults.set(presentingHintShown, forKey: Key.presentingHintShown) }
    }

    /// Keep meeting audio. Default 30 days.
    public var audioRetention: MeetingAudioRetention {
        didSet { defaults.set(audioRetention.rawValue, forKey: Key.audioRetention) }
    }

    /// The last self-probe verdict (D3); nil until the probe has run.
    public var lastProbe: TapProbeVerdict? {
        didSet { defaults.set(lastProbe?.rawValue, forKey: Key.lastProbe) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        askWhenCallStarts = defaults.object(forKey: Key.askWhenCallStarts) as? Bool ?? true
        autoStopSilence = defaults.object(forKey: Key.autoStopSilence) as? Bool ?? true
        consentReminder = defaults.object(forKey: Key.consentReminder) as? Bool ?? true
        consentShown = defaults.bool(forKey: Key.consentShown)
        firstUseDone = defaults.bool(forKey: Key.firstUseDone)
        presentingHintShown = defaults.bool(forKey: Key.presentingHintShown)
        audioRetention =
            defaults.string(forKey: Key.audioRetention).flatMap(MeetingAudioRetention.init(rawValue:)) ?? .thirtyDays
        lastProbe = defaults.string(forKey: Key.lastProbe).flatMap(TapProbeVerdict.init(rawValue:))
    }
}
