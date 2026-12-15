import Foundation
import Observation

/// How long Halo keeps a dictation (add-dictation-history D5), shortest to longest, then Don't keep.
public enum DictationKeep: String, Sendable, CaseIterable, Equatable {
    case oneDay
    case sevenDays
    case thirtyDays
    case forever
    case off

    public var title: String {
        switch self {
        case .oneDay: "24 hours"
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        case .forever: "Forever"
        case .off: "Don't keep"
        }
    }

    /// The dictation window; nil for Forever. Don't keep is the journal's 24-hour crash-safety window.
    public var seconds: TimeInterval? {
        switch self {
        case .oneDay, .off: 86_400
        case .sevenDays: 7 * 86_400
        case .thirtyDays: 30 * 86_400
        case .forever: nil
        }
    }

    /// The audio choices that are not dead with this window: fixed windows shorter than it, plus Until transcribed
    /// and Same as dictations, in picker order.
    public var audioChoices: [DictationAudioKeep] {
        DictationAudioKeep.allCases.filter { choice in
            guard let audio = choice.seconds, audio > 0 else { return true }
            guard let keep = seconds else { return true }
            return audio < keep
        }
    }
}

/// How long Halo keeps a dictation's audio, shortest to longest. Audio never outlives its dictation.
public enum DictationAudioKeep: String, Sendable, CaseIterable, Equatable {
    case untilTranscribed
    case oneDay
    case sevenDays
    case thirtyDays
    case sameAsDictations

    public var title: String {
        switch self {
        case .untilTranscribed: "Until transcribed"
        case .oneDay: "24 hours"
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        case .sameAsDictations: "Same as dictations"
        }
    }

    /// The audio window: 0 until transcribed, nil for the dictation's own window.
    public var seconds: TimeInterval? {
        switch self {
        case .untilTranscribed: 0
        case .oneDay: 86_400
        case .sevenDays: 7 * 86_400
        case .thirtyDays: 30 * 86_400
        case .sameAsDictations: nil
        }
    }
}

/// Stored dictation history preferences (add-dictation-history D5): the dictation and audio windows and the
/// fineness line. Defaults are 30 days (synthesis section 11), audio for 7 days (owner decision, update-legal-terms),
/// and the line shown.
@MainActor @Observable public final class DictationHistorySettings {
    public enum Key {
        public static let keep = "history.keep"
        public static let audio = "history.audio"
        public static let showFineness = "history.showFineness"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// A window too short for the stored audio choice keeps that choice: `effectiveAudioSeconds` clamps it to the
    /// window, and the pane shows Same as dictations. A longer window later brings the chosen audio time back, so audio
    /// never grows past what the user chose (update-legal-terms, audit round 5).
    public var keep: DictationKeep {
        didSet { defaults.set(keep.rawValue, forKey: Key.keep) }
    }

    public var audio: DictationAudioKeep {
        didSet { defaults.set(audio.rawValue, forKey: Key.audio) }
    }

    public var showFineness: Bool {
        didSet { defaults.set(showFineness, forKey: Key.showFineness) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        keep = defaults.string(forKey: Key.keep).flatMap(DictationKeep.init(rawValue:)) ?? .thirtyDays
        audio = defaults.string(forKey: Key.audio).flatMap(DictationAudioKeep.init(rawValue:)) ?? .sevenDays
        showFineness = defaults.object(forKey: Key.showFineness) as? Bool ?? true
    }

    /// The audio choices the picker offers for the current window.
    public var audioChoices: [DictationAudioKeep] { keep.audioChoices }

    /// The audio window, never longer than the dictation window: nil for Forever, 0 until transcribed.
    public var effectiveAudioSeconds: TimeInterval? {
        guard let audioSeconds = audio.seconds else { return keep.seconds }
        guard let keepSeconds = keep.seconds else { return audioSeconds }
        return min(audioSeconds, keepSeconds)
    }

    /// Restores 30 days, audio for 7 days and the fineness line.
    public func reset() {
        keep = .thirtyDays
        audio = .sevenDays
        showFineness = true
    }
}
