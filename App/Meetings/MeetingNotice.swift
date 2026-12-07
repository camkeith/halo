import Foundation

/// Why a meeting stopped (add-meeting-capture D12). The raw values are `meeting.auto_stop_reason` and the
/// `meeting autostop reason=` codes; `owner` is a stop the owner chose and stores no reason.
enum MeetingStopReason: String, Sendable, Equatable {
    case owner
    case callEnded
    case calendarEnded
    case silence
    case sleep
    case diskFull
}

/// A button on a meeting notice.
enum MeetingNoticeAction: String, Sendable, Equatable {
    case record = "Record"
    case notNow = "Not now"
    case resume = "Resume"
    case delete = "Delete"
    case open = "Open"
    case openSettings = "Open Settings"
    case copyMessage = "Copy Message"
}

/// A meeting notice on the floating bar (add-meeting-capture D5, D12, D15): its text and buttons. The bar draws
/// them; the coordinator decides when each one shows.
enum MeetingNotice: Sendable, Equatable {
    /// A call app started using the microphone.
    case offer(appName: String)
    /// An automatic stop; `nobodySpoke` when no speech flag came in the whole meeting.
    case stopped(MeetingStopReason, nobodySpoke: Bool)
    /// The self-probe confirmed that Meeting audio is not allowed.
    case othersSilent
    /// The Others track stopped for good; the Me track keeps recording.
    case othersUnavailable
    /// Each start after the first: tell people you're recording.
    case consentReminder
    case recovered(count: Int)
    /// Free space between 1 and 2 GB at a start.
    case diskLow(freeBytes: Int64)
    /// Less than 1 GB free: the start was refused.
    case diskTooLow
    /// The first call recorded while share detection is manual; nil when no Hide while presenting chord is set.
    case presentingHint(chord: String?)

    /// The text Copy Message puts on the clipboard.
    static let consentMessage = "I'm recording this call on my Mac for my notes."

    var message: String {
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
            case .owner: "Recording stopped."
            }
        case .othersSilent:
            "Halo can't hear the call."
        case .othersUnavailable:
            "Halo lost the call audio. Your side is still recording."
        case .consentReminder:
            "Let everyone know you're recording."
        case .recovered(let count):
            count == 1 ? "Recovered 1 meeting." : "Recovered \(count) meetings."
        case .diskLow(let freeBytes):
            "Only \(Self.gigabytes(freeBytes)) GB free. Halo stops recording at 1 GB."
        case .diskTooLow:
            "Not enough space to record. Free up space and try again."
        case .presentingHint(let chord):
            chord.map { "Presenting? \($0) hides this bar." } ?? "Presenting? Hide this bar from the Halo menu."
        }
    }

    var actions: [MeetingNoticeAction] {
        switch self {
        case .offer: [.record, .notNow]
        case .stopped(let reason, let nobodySpoke):
            switch reason {
            case .diskFull: [.open]
            case .silence where nobodySpoke: [.resume, .delete]
            case .owner: []
            default: [.resume]
            }
        case .othersSilent: [.openSettings]
        case .consentReminder: [.copyMessage]
        case .recovered: [.open]
        case .othersUnavailable, .diskLow, .diskTooLow, .presentingHint: []
        }
    }

    /// Decimal gigabytes rounded down to one digit, as Finder counts free space ("1.5").
    static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f", (Double(bytes) / 100_000_000).rounded(.down) / 10)
    }
}
