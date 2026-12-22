import Foundation
import HaloUI

/// Meeting outcomes as app toasts (issue #116, add-meeting-capture task 17.5). Every meeting notice except the call
/// offer is a `NoticeCenter.FeatureToast`: automatic stops, launch recovery, start and resume refusals, the disk and
/// call audio notices, the consent reminder and the presenting hint. The offer stays on the floating bar with the
/// recording controls, so each notice shows on exactly one surface. The words are the notice's predefined copy and
/// counts; the coordinator binds each action to the meeting or stop that posted it.
enum MeetingToasts {
    /// One key per kind: a newer toast of a kind replaces the older one and retires its actions.
    static let stopKey = "meeting.stop"
    static let recoveredKey = "meeting.recovered"
    /// How long a stop's toast stays at the Standard setting: the bar's 8 s for a stop. It never lasts the 2 minute
    /// Resume window, or every later P1 toast (a dictation's outcome among them) would wait behind it in the one
    /// toast slot; the coordinator keeps Resume for the 2 minutes, and the meeting's page offers it.
    static let stopLife: TimeInterval = 8

    /// The toast key for `notice`, or nil for the call offer, which stays on the bar.
    static func key(for notice: MeetingNotice) -> String? {
        switch notice {
        case .offer: nil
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

    /// The toast for `notice`, or nil for the call offer. `perform` runs the notice's first action as the toast's
    /// primary button and its second as the secondary; it returns false to refuse and leave the toast.
    static func toast(
        for notice: MeetingNotice, perform: @escaping @MainActor (MeetingNoticeAction) -> Bool
    ) -> NoticeCenter.FeatureToast? {
        guard let key = key(for: notice) else { return nil }
        let actions = notice.actions.map { action in
            NoticeCenter.FeatureToast.Action(action.rawValue, hint: hint(action, for: notice)) { perform(action) }
        }
        // VoiceOver hears stops, silent call audio and a lost microphone at high priority (D15): the center
        // announces a P1 toast at high priority unless its role is info.
        let urgent = MeetingAnnouncer.announcement(for: notice).1 == .high
        return NoticeCenter.FeatureToast(
            key: key, title: title(notice), tier: .p1, role: urgent ? .warning : .info,
            life: life(notice), primary: actions.first, secondary: actions.dropFirst().first)
    }

    /// Seconds on screen at the Standard setting: a stop's `stopLife`, the bar's duration for the rest.
    static func life(_ notice: MeetingNotice) -> TimeInterval {
        if case .stopped = notice { return stopLife }
        return notice.duration
    }

    /// The bar's sentence, except the presenting hint: a toast is not the bar, and the chord hides all of Halo.
    static func title(_ notice: MeetingNotice) -> String {
        guard case .presentingHint(let chord) = notice else { return notice.message }
        return chord.map { "Presenting? \($0) hides Halo while you share." }
            ?? "Presenting? Choose Hide While Presenting in Halo's menu."
    }

    /// What VoiceOver says a button does.
    static func hint(_ action: MeetingNoticeAction, for notice: MeetingNotice) -> String? {
        switch action {
        case .resume: "Continues recording this meeting."
        case .delete: "Moves this meeting to Trash."
        case .open: "Opens the meeting."
        case .openSettings: "Opens Meetings settings."
        case .copyMessage:
            if case .consentReminder(tellsSpeakersApart: true) = notice {
                "Copies a message that says you're recording and that Halo tells speakers apart by their voices."
            } else {
                "Copies a message that says you're recording."
            }
        case .record, .notNow: nil
        }
    }
}
