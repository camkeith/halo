import Foundation
import HaloUI

/// Meeting outcomes as app toasts (issue #116, add-meeting-capture task 17.5, add-notch-meetings D10). Every meeting
/// notice is a `NoticeCenter.FeatureToast`: the call offer, automatic stops, launch recovery, start and resume
/// refusals, the disk and call audio notices, the consent reminder and the presenting hint. One toast is the only
/// surface for a notice, the same whether the notch or the bar draws Halo. The words are the notice's predefined copy
/// and counts; the coordinator binds each action to the meeting, offer or stop that posted it.
enum MeetingToasts {
    /// One key per kind: a newer toast of a kind replaces the older one and retires its actions.
    static let offerKey = "meeting.offer"
    static let stopKey = "meeting.stop"
    static let recoveredKey = "meeting.recovered"
    static let summaryKey = "meeting.summary"
    static let markKey = "meeting.mark"
    /// How long a stop's toast stays at the Standard setting: 8 s. It never lasts the 2 minute
    /// Resume window, or every later P1 toast (a dictation's outcome among them) would wait behind it in the one
    /// toast slot; the coordinator keeps Resume for the 2 minutes, and the meeting's page offers it.
    static let stopLife: TimeInterval = 8

    /// The toast key for `notice`.
    static func key(for notice: MeetingNotice) -> String {
        switch notice {
        case .offer: offerKey
        case .stopped: stopKey
        case .othersSilent: "meeting.othersSilent"
        case .othersUnavailable: "meeting.othersUnavailable"
        case .consentReminder: "meeting.consentReminder"
        case .recovered: recoveredKey
        case .diskLow: "meeting.diskLow"
        case .diskTooLow: "meeting.diskTooLow"
        case .microphoneUnavailable: "meeting.microphoneUnavailable"
        case .presentingHint: "meeting.presentingHint"
        }
    }

    /// The toast for `notice`. `perform` runs the notice's first action as the toast's primary button and its
    /// second as the secondary; it returns false to refuse and leave the toast.
    static func toast(
        for notice: MeetingNotice, perform: @escaping @MainActor (MeetingNoticeAction) -> Bool
    ) -> NoticeCenter.FeatureToast {
        let actions = notice.actions.map { action in
            NoticeCenter.FeatureToast.Action(action.rawValue, hint: hint(action, for: notice)) { perform(action) }
        }
        // VoiceOver hears stops, silent call audio and a lost microphone at high priority (D15): the center
        // announces a P1 toast at high priority unless its role is info.
        let spoken = MeetingAnnouncer.announcement(for: notice)
        // The offer keeps the announcer's sentence, which names the chord that records (D10); every other notice
        // is spoken from its own title and detail.
        let announcement: String? = if case .offer = notice { spoken.0 } else { nil }
        return NoticeCenter.FeatureToast(
            key: key(for: notice), title: notice.message, tier: .p1, role: spoken.1 == .high ? .warning : .info,
            life: life(notice), primary: actions.first, secondary: actions.dropFirst().first,
            announcement: announcement)
    }

    private static let openHint = "Opens the meeting."

    /// A summary Halo started by itself is ready (add-notch-meetings D11). P2, unlike the meeting's own notices: it
    /// waits while an app is full screen, and shows again to a person who was away. It never names the meeting.
    static func summaryReady(open: @escaping @MainActor () -> Bool) -> NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(
            key: summaryKey, title: "Meeting summary ready", tier: .p2, role: .info,
            primary: .init(MeetingNoticeAction.open.rawValue, hint: openHint, perform: open))
    }

    /// Mark Moment stored a mark (add-notch-meetings D14). P1, so it confirms the press over a full-screen call too.
    static func momentMarked(undo: @escaping @MainActor () -> Bool) -> NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(
            key: markKey, title: "Moment marked", tier: .p1, role: .info,
            primary: .init("Undo", hint: "Removes the mark.", perform: undo))
    }

    /// Seconds on screen at the Standard setting: a stop's `stopLife`, the notice's own duration for the rest.
    static func life(_ notice: MeetingNotice) -> TimeInterval {
        if case .stopped = notice { return stopLife }
        return notice.duration
    }

    /// What VoiceOver says a button does.
    static func hint(_ action: MeetingNoticeAction, for notice: MeetingNotice) -> String? {
        switch action {
        case .resume: "Continues recording this meeting."
        case .delete: "Moves this meeting to Trash."
        case .open: openHint
        case .openSettings: "Opens Meetings settings."
        case .copyMessage:
            if case .consentReminder(tellsSpeakersApart: true) = notice {
                "Copies a message that says you're recording and that Halo tells speakers apart by their voices."
            } else {
                "Copies a message that says you're recording."
            }
        case .record:
            if case .offer(let appName) = notice { "Starts recording the \(appName) call." } else { nil }
        case .notNow: "Stops offering to record this call."
        }
    }
}
