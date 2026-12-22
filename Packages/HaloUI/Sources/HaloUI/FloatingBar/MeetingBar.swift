import CoreGraphics
import Foundation

/// The floating bar's Meeting recording state (add-meeting-capture D15, DESIGN.md states table): the thick hourglass
/// with the Listening fill, a solid gold dot, the Recording or Paused label, the meeting timer, Pause or Resume, and
/// Stop.
public enum MeetingBarState: Equatable, Sendable {
    /// `level` is the louder track's smoothed level in dBFS, filled as dictation fills it.
    case recording(elapsed: TimeInterval, level: Double)
    /// The glyph freezes in ink-3; the timer stops.
    case paused(elapsed: TimeInterval)

    public var elapsed: TimeInterval {
        switch self {
        case .recording(let elapsed, _), .paused(let elapsed): elapsed
        }
    }

    public var isPaused: Bool {
        if case .paused = self { true } else { false }
    }

    /// `h:mm:ss` in Martian Mono (DESIGN.md 2026-12-05): "0:12:04", "1:02:03".
    public var timerText: String { TimerFormat.meeting(Int(elapsed.rounded(.down))) }

    /// The visible label; explicit, so consent is never ambiguous (DESIGN.md wins over motion-only here).
    public var label: String { isPaused ? "Paused" : "Recording" }

    public var accessibilityLabel: String { isPaused ? "Meeting paused" : "Recording meeting" }
    public var pauseAccessibilityLabel: String { isPaused ? "Resume recording" : "Pause recording" }
    public static let stopAccessibilityLabel = "Stop recording"

    /// The solid 8 pt dot: gold means listening, so it is ink-3 while paused. It never animates.
    public var dotToken: ColorToken { isPaused ? HaloTokens.Color.ink3 : HaloTokens.Color.goldInk }
    public static let dotSize: CGFloat = 8
}

/// Why a meeting stopped (add-meeting-capture D12). The raw values are `meeting.auto_stop_reason` and the
/// `meeting autostop reason=` codes; `owner` is a stop the owner chose and stores no reason.
public enum MeetingStopReason: String, Sendable, Equatable {
    case owner
    case callEnded
    case calendarEnded
    case silence
    case sleep
    case diskFull
    /// The encrypted journal stopped taking audio (add-meeting-capture D6).
    case saveFailed
}

/// A button on a meeting notice.
public enum MeetingNoticeAction: String, Sendable, Equatable {
    case record = "Record"
    case notNow = "Not now"
    case resume = "Resume"
    case delete = "Delete"
    case open = "Open"
    case openSettings = "Open Settings"
    case copyMessage = "Copy Message"
}

/// A meeting notice on the floating bar (add-meeting-capture D5, D12, D15): its text, buttons and how long it
/// stays. The bar draws them; the meeting coordinator decides when each one shows.
public enum MeetingNotice: Sendable, Equatable {
    /// A call app started using the microphone.
    case offer(appName: String)
    /// An automatic stop; `nobodySpoke` when no speech flag came in the whole meeting.
    case stopped(MeetingStopReason, nobodySpoke: Bool)
    /// The self-probe confirmed that Meeting audio is not allowed.
    case othersSilent
    /// The Others track stopped for good; the Me track keeps recording.
    case othersUnavailable
    /// Each start after the first: tell people you're recording, and that Halo tells their voices apart when the
    /// meeting will be separated (add-meeting-speakers D11).
    case consentReminder(tellsSpeakersApart: Bool)
    case recovered(count: Int)
    /// Free space between 1 and 2 GB at a start.
    case diskLow(freeBytes: Int64)
    /// Less than 1 GB free: the start was refused.
    case diskTooLow
    /// The microphone could not start (no input, or access was turned off): nothing records.
    case microphoneUnavailable
    /// The first call recorded while share detection is manual; nil when no Hide while presenting chord is set.
    case presentingHint(chord: String?)

    /// The text Copy Message puts on the clipboard.
    public static let consentMessage = "I'm recording this call on my Mac for my notes."
    /// Copy Message for a meeting whose speakers will be told apart.
    public static let consentMessageSpeakers =
        "I'm recording this call on my Mac for my notes. The app tells speakers apart by their voices."

    public static func consentMessage(tellsSpeakersApart: Bool) -> String {
        tellsSpeakersApart ? consentMessageSpeakers : consentMessage
    }

    public var message: String {
        switch self {
        case .offer(let appName):
            "\(appName) is using your mic."
        case .stopped(let reason, let nobodySpoke):
            switch reason {
            case .callEnded: "Recording stopped: the call ended."
            case .calendarEnded: "Recording stopped: the calendar event ended."
            case .silence:
                nobodySpoke ? "Recording stopped: no one spoke." : "Recording stopped: 15 minutes without speech."
            case .sleep: "Recording stopped: your Mac went to sleep."
            case .diskFull: "Recording stopped: your Mac is almost out of space."
            case .saveFailed: "Recording stopped: Halo couldn't save the audio."
            case .owner: "Recording stopped."
            }
        case .othersSilent:
            "Halo can't hear the call."
        case .othersUnavailable:
            "Halo lost the call audio. Your side is still recording."
        case .consentReminder(let tellsSpeakersApart):
            tellsSpeakersApart
                ? "Let everyone know you're recording and that Halo tells speakers apart by their voices."
                : "Let everyone know you're recording."
        case .recovered(let count):
            count == 1 ? "Recovered 1 meeting." : "Recovered \(count) meetings."
        case .diskLow(let freeBytes):
            "Only \(Self.gigabytes(freeBytes)) GB free. Halo stops recording at 1 GB."
        case .diskTooLow:
            "Not enough space to record. Free up space and try again."
        case .microphoneUnavailable:
            "Microphone unavailable."
        case .presentingHint(let chord):
            chord.map { "Presenting? \($0) hides this bar." } ?? "Presenting? Hide this bar from the Halo menu."
        }
    }

    public var actions: [MeetingNoticeAction] {
        switch self {
        case .offer: [.record, .notNow]
        case .stopped(let reason, let nobodySpoke):
            switch reason {
            case .diskFull, .saveFailed: [.open]
            case .silence where nobodySpoke: [.resume, .delete]
            case .owner: []
            default: [.resume]
            }
        case .othersSilent: [.openSettings]
        case .consentReminder: [.copyMessage]
        case .recovered: [.open]
        case .othersUnavailable, .diskLow, .diskTooLow, .microphoneUnavailable, .presentingHint: []
        }
    }

    /// The consent reminder leads with the recording dot and "Recording" (the only gold on a notice); the rest lead
    /// with a status glyph.
    public var showsRecordingDot: Bool { if case .consentReminder = self { true } else { false } }

    /// What VoiceOver reads for the notice on the bar; the reminder says the recording state its dot shows.
    public var accessibilityLabel: String { showsRecordingDot ? "Recording. \(message)" : message }

    public var status: HealthStatus {
        switch self {
        case .offer, .consentReminder, .recovered, .presentingHint: .info
        case .stopped(.diskFull, _), .othersUnavailable, .diskLow: .attention
        case .stopped(.saveFailed, _), .othersSilent, .diskTooLow, .microphoneUnavailable: .problem
        case .stopped: .info
        }
    }

    /// How long the notice stays on the bar: the offer 20 s and the reminder 6 s (D12, D15); a stop with Resume for
    /// as long as Resume is offered (2 minutes); the rest long enough to read and reach their button.
    public var duration: TimeInterval {
        switch self {
        case .offer: 20
        case .consentReminder: 6
        case .stopped: actions.contains(.resume) ? 120 : 8
        case .othersSilent: 8
        case .recovered: 4
        case .othersUnavailable, .diskLow, .diskTooLow, .microphoneUnavailable, .presentingHint: 6
        }
    }

    /// Decimal gigabytes rounded down to one digit, as Finder counts free space ("1.5").
    public static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f", (Double(bytes) / 100_000_000).rounded(.down) / 10)
    }
}
