import Foundation
import Observation

/// How long Always-on keeps audio before crypto-shredding it. Transcripts are always kept.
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

/// Stored Always-on preferences. Capture itself ships in a later change; retention is chosen here so audio can
/// expire as soon as Always-on writes recordings.
@MainActor @Observable public final class AlwaysOnSettings {
    public enum Key {
        public static let audioRetention = "alwaysOn.audioRetention"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Rolling window for Always-on audio. Default 24 hours; the longest choice is 7 days. Transcripts stay.
    public var audioRetention: AlwaysOnAudioRetention {
        didSet { defaults.set(audioRetention.rawValue, forKey: Key.audioRetention) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        audioRetention =
            defaults.string(forKey: Key.audioRetention).flatMap(AlwaysOnAudioRetention.init(rawValue:))
            ?? .oneDay
    }

    /// Restores the default 24-hour audio window.
    public func reset() {
        audioRetention = .oneDay
    }
}
