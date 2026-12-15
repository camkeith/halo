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

    /// The toast key for `notice`, or nil for the call offer, which stays on the bar.
    static func key(for notice: MeetingNotice) -> String? {
        switch notice {
        case .offer: nil
        case .stopped: stopKey
        case .othersSilent: "meeting.othersSilent"
        case .othersUnavailable: "meeting.othersUnavailable"
        case .consentReminder: "meeting.consentReminder"
        case .recovered: "meeting.recovered"
        case .diskLow: "meeting.diskLow"
        case .diskTooLow: "meeting.diskTooLow"
        case .microphoneUnavailable: "meeting.microphoneUnavailable"
        case .presentingHint: "meeting.presentingHint"
        }
    }

    /// The toast for `notice`, or nil for the call offer. `perform` runs the notice's first action as the toast's
    /// primary button and its second as the secondary; it returns false to refuse and leave the toast. `life`
    /// overrides the notice's own duration (an automatic stop lasts until its Resume deadline).
    static func toast(
        for notice: MeetingNotice, life: TimeInterval? = nil,
        perform: @escaping @MainActor (MeetingNoticeAction) -> Bool
    ) -> NoticeCenter.FeatureToast? {
        guard let key = key(for: notice) else { return nil }
        let actions = notice.actions.map { action in
            NoticeCenter.FeatureToast.Action(action.rawValue, hint: hint(action)) { perform(action) }
        }
        // VoiceOver hears stops, silent call audio and a lost microphone at high priority (D15): the center
        // announces a P1 toast at high priority unless its role is info.
        let urgent = MeetingAnnouncer.announcement(for: notice).1 == .high
        return NoticeCenter.FeatureToast(
            key: key, title: title(notice), tier: .p1, role: urgent ? .warning : .info,
            life: life ?? notice.duration, primary: actions.first, secondary: actions.dropFirst().first)
    }

    /// The bar's sentence, except the presenting hint: a toast is not the bar, and the chord hides all of Halo.
    static func title(_ notice: MeetingNotice) -> String {
        guard case .presentingHint(let chord) = notice else { return notice.message }
        return chord.map { "Presenting? \($0) hides Halo while you share." }
            ?? "Presenting? Choose Hide While Presenting in Halo's menu."
    }

    /// What VoiceOver says a button does.
    static func hint(_ action: MeetingNoticeAction) -> String? {
        switch action {
        case .resume: "Continues recording this meeting."
        case .delete: "Moves this meeting to Trash."
        case .open: "Opens the meeting."
        case .openSettings: "Opens Meetings settings."
        case .copyMessage: "Copies a message that says you're recording."
        case .record, .notNow: nil
        }
    }
}
