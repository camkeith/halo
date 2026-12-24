import Foundation
import HaloCore
import Observation

/// Keep meeting audio (add-meeting-capture D6, D17; synthesis section 11), one window per track: the transcript text
/// is always kept.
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
        public static let recognizeCallsFromCalendar = "meetings.recognizeCallsFromCalendar"
        public static let captureAllAppAudio = "meetings.captureAllAppAudio"
        public static let autoStopSilence = "meetings.autoStopSilence"
        public static let consentReminder = "meetings.consentReminder"
        public static let consentShown = "meetings.consentShown"
        public static let firstUseDone = "meetings.firstUseDone"
        public static let presentingHintShown = "meetings.presentingHintShown"
        /// The Me track's window (the key predates the split; it is the owner's side).
        public static let audioRetention = "meetings.audioRetention"
        public static let othersAudioRetention = "meetings.othersAudioRetention"
        public static let lastProbe = "meetings.lastProbe"
        public static let summarizeAutomatically = "meetings.summarizeAutomatically"
        public static let summaryTemplate = "meetings.summaryTemplate"
        public static let unfinishedSummaries = "meetings.unfinishedSummaries"
        public static let cancelledSummaries = "meetings.cancelledSummaries"
        public static let separateSpeakers = "meetings.separateSpeakers"
        public static let showLiveCaptions = "meetings.showLiveCaptions"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Ask to record when a call starts (D12). Default on.
    public var askWhenCallStarts: Bool {
        didSet { defaults.set(askWhenCallStarts, forKey: Key.askWhenCallStarts) }
    }

    /// Calendar permission obtained elsewhere does not opt Meetings into background event reads.
    public var recognizeCallsFromCalendar: Bool {
        didSet { defaults.set(recognizeCallsFromCalendar, forKey: Key.recognizeCallsFromCalendar) }
    }

    public var calendarCallDetectionEnabled: Bool { askWhenCallStarts && recognizeCallsFromCalendar }

    /// A separate, explicit choice for new online meetings. A macOS grant alone does not enable it.
    public var captureAllAppAudio: Bool {
        didSet { defaults.set(captureAllAppAudio, forKey: Key.captureAllAppAudio) }
    }

    /// Stop after 15 minutes without speech (D12). Default on.
    public var autoStopSilence: Bool {
        didSet { defaults.set(autoStopSilence, forKey: Key.autoStopSilence) }
    }

    /// Remind me to tell people I'm recording (D15). Default on.
    public var consentReminder: Bool {
        didSet { defaults.set(consentReminder, forKey: Key.consentReminder) }
    }

    /// Tell speakers apart in new meetings (add-meeting-speakers D11): the final pass compares voices on this Mac
    /// when the speaker model is installed. Default on.
    public var separateSpeakers: Bool {
        didSet { defaults.set(separateSpeakers, forKey: Key.separateSpeakers) }
    }

    /// Show the live captions card while a meeting is open (add-notch-meetings D13). Default off.
    public var showLiveCaptions: Bool {
        didSet { defaults.set(showLiveCaptions, forKey: Key.showLiveCaptions) }
    }

    /// Write a summary when a meeting's final transcript is ready (add-meeting-notes). Default on.
    public var summarizeAutomatically: Bool {
        didSet { defaults.set(summarizeAutomatically, forKey: Key.summarizeAutomatically) }
    }

    /// What a new summary looks for (add-meeting-notes). Default General.
    public var summaryTemplate: MeetingSummaryTemplate {
        didSet { defaults.set(summaryTemplate.rawValue, forKey: Key.summaryTemplate) }
    }

    /// The meetings whose summary was started and never came to an end: ids only. Halo writes one down before the work
    /// and takes it off after, so one that is here at launch ended the app, and Halo does not start it by itself.
    public var unfinishedSummaries: [String] {
        didSet {
            defaults.set(unfinishedSummaries, forKey: Key.unfinishedSummaries)
            // The work that follows may end the process, so the list leaves it first.
            defaults.synchronize()
        }
    }

    /// The meetings whose summary the person cancelled: ids only. Halo writes none for them until it is asked to.
    public var cancelledSummaries: [String] {
        didSet { defaults.set(cancelledSummaries, forKey: Key.cancelledSummaries) }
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

    /// Keep my audio: the Me track. Default 30 days (owner decision 2026-12-07).
    public var audioRetention: MeetingAudioRetention {
        didSet { defaults.set(audioRetention.rawValue, forKey: Key.audioRetention) }
    }

    /// Keep call audio: the Others track, other people's voices. Default 7 days (owner decision 2026-12-07).
    public var othersAudioRetention: MeetingAudioRetention {
        didSet { defaults.set(othersAudioRetention.rawValue, forKey: Key.othersAudioRetention) }
    }

    /// The window of `track`'s audio.
    public func audioRetention(for track: MeetingTrack) -> MeetingAudioRetention {
        track == .me ? audioRetention : othersAudioRetention
    }

    /// Sets the window of `track`'s audio.
    public func setAudioRetention(_ retention: MeetingAudioRetention, for track: MeetingTrack) {
        if track == .me { audioRetention = retention } else { othersAudioRetention = retention }
    }

    /// The last self-probe verdict (D3); nil until the probe has run.
    public var lastProbe: TapProbeVerdict? {
        didSet { defaults.set(lastProbe?.rawValue, forKey: Key.lastProbe) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        askWhenCallStarts = defaults.object(forKey: Key.askWhenCallStarts) as? Bool ?? true
        recognizeCallsFromCalendar = defaults.bool(forKey: Key.recognizeCallsFromCalendar)
        captureAllAppAudio = defaults.bool(forKey: Key.captureAllAppAudio)
        autoStopSilence = defaults.object(forKey: Key.autoStopSilence) as? Bool ?? true
        consentReminder = defaults.object(forKey: Key.consentReminder) as? Bool ?? true
        separateSpeakers = defaults.object(forKey: Key.separateSpeakers) as? Bool ?? true
        showLiveCaptions = defaults.bool(forKey: Key.showLiveCaptions)
        summarizeAutomatically = defaults.object(forKey: Key.summarizeAutomatically) as? Bool ?? true
        summaryTemplate =
            defaults.string(forKey: Key.summaryTemplate).flatMap(MeetingSummaryTemplate.init(rawValue:)) ?? .general
        unfinishedSummaries = defaults.stringArray(forKey: Key.unfinishedSummaries) ?? []
        cancelledSummaries = defaults.stringArray(forKey: Key.cancelledSummaries) ?? []
        consentShown = defaults.bool(forKey: Key.consentShown)
        firstUseDone = defaults.bool(forKey: Key.firstUseDone)
        presentingHintShown = defaults.bool(forKey: Key.presentingHintShown)
        audioRetention =
            defaults.string(forKey: Key.audioRetention).flatMap(MeetingAudioRetention.init(rawValue:)) ?? .thirtyDays
        othersAudioRetention =
            defaults.string(forKey: Key.othersAudioRetention).flatMap(MeetingAudioRetention.init(rawValue:))
            ?? .sevenDays
        lastProbe = defaults.string(forKey: Key.lastProbe).flatMap(TapProbeVerdict.init(rawValue:))
    }
}
