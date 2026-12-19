import Foundation
import Testing

@testable import HaloUI

/// add-calendar-views D13: one case per state, asserting the rows, caption, footer, actions and primary action.
@Suite struct EventPopoverContentTests {
    typealias State = EventPopoverState
    private let la = CalendarTestSupport.losAngeles
    private var now: Date { CalendarTestSupport.at(la, 2026, 12, 7, 14, 18) }

    private func input(startsIn minutes: Int, length: Int = 60, _ change: (inout State.Input) -> Void = { _ in })
        -> State.Input
    {
        let start = now.addingTimeInterval(TimeInterval(minutes * 60))
        var input = State.Input(start: start, end: start.addingTimeInterval(TimeInterval(length * 60)))
        change(&input)
        return input
    }

    private func state(startsIn minutes: Int, length: Int = 60, _ change: (inout State.Input) -> Void = { _ in })
        -> State
    {
        State(input(startsIn: minutes, length: length, change), now: now)
    }

    @Test func ownEventShowsItsRowsAndOpenInCalendarOnly() {
        let own = state(startsIn: 120) {
            $0.hasAlerts = true
            $0.hasNotes = true
            $0.hasURL = true
        }
        #expect(own.rows == [.header, .date, .calendar, .alerts, .url, .notes, .footer])
        #expect(own.caption == nil && own.footerReason == nil && own.invitationText == nil)
        #expect(own.actions == [.openURL, .openInCalendar])
        #expect(own.primary == nil, "no primary: Return closes")
    }

    @Test func defaultRouterUpcomingCallHasTheCallLineCopyLinkAndAPlainJoin() {
        let call = state(startsIn: 120) { $0.callProvider = "Zoom" }
        #expect(call.callLine == "Video call · Zoom")
        #expect(call.actions == [.videoCall, .copyLink, .openInCalendar, .join])
        #expect(call.rows.contains(.halo))
        #expect(call.transition.join == .plain)
        #expect(call.primary == nil)
    }

    @Test func joinBecomesPrimaryTenMinutesBeforeTheStartAndCaptionCounts() {
        let soon = state(startsIn: 6) { $0.callProvider = "Zoom" }
        #expect(soon.caption == "Starts in 6 min" && soon.captionSymbol == "clock")
        #expect(soon.primary == .join)
        let running = state(startsIn: -42) { $0.callProvider = "Zoom" }
        #expect(running.caption == "In progress · 18 min left")
        #expect(running.primary == .join)
        let ended = state(startsIn: -90) { $0.callProvider = "Zoom" }
        #expect(ended.callLine == nil && !ended.actions.contains(.join) && !ended.actions.contains(.copyLink))
    }

    /// While the call can be joined, a person who dropped out wants back in. After it, the recording is what is left.
    @Test func aRecordedEventLeadsWithJoinUntilItEnds() {
        func recorded(_ startsIn: Int, link: Bool = true) -> EventPopoverState {
            state(startsIn: startsIn) {
                $0.callProvider = link ? "Zoom" : nil
                $0.served.openMeeting = true
            }
        }
        for minutes in [6, -42] {
            #expect(recorded(minutes).rows.contains(.halo))
            #expect(recorded(minutes).actions.suffix(2) == [.openMeeting, .join])
            #expect(recorded(minutes).primary == .join)
        }
        #expect(recorded(-90).actions.last == .openMeeting && recorded(-90).primary == .openMeeting)
        #expect(!recorded(-90).actions.contains(.join))
        #expect(recorded(-42, link: false).primary == .openMeeting)
        let deleted = state(startsIn: -90) {
            $0.served.openMeeting = true
            $0.live = .deleted
        }
        #expect(deleted.actions == [.close] && !deleted.rows.contains(.halo))
    }

    @Test func invitationReadsFromThenReplyThenReplyInCalendarLast() {
        let invited = state(startsIn: 120) {
            $0.invitation = .needsReply
            $0.organizerName = "Sam Lee"
            $0.readOnly = .invitation
        }
        #expect(invited.invitationLabel == "Invitation")
        #expect(invited.invitationText == "From Sam Lee. You haven't replied.")
        #expect(invited.footerReason == "Invitation: change it in Calendar")
        #expect(invited.actions == [.replyInCalendar, .openInCalendar])
        #expect(invited.rows == [.header, .date, .calendar, .invitation, .footer])
        #expect(!invited.actions.contains(.join))
    }

    @Test(arguments: [
        (State.Reply.tentative, "You said maybe."), (.accepted, "You accepted."), (.declined, "You declined."),
    ])
    func eachReplyStatus(reply: State.Reply, words: String) {
        let invited = state(startsIn: 120) {
            $0.invitation = reply
            $0.organizerName = "Sam Lee"
        }
        #expect(invited.invitationText == "From Sam Lee. \(words)")
    }

    @Test func organizedEventSaysYouAreTheOrganizerWithInviteInCalendar() {
        let organized = state(startsIn: 120) { $0.organizesWithInvitees = true }
        #expect(organized.invitationLabel == "Invitees" && organized.invitationText == "You're the organizer")
        #expect(organized.actions == [.inviteInCalendar, .openInCalendar])
    }

    @Test func canceledHasItsCaptionAndNoJoin() {
        let canceled = state(startsIn: 5) {
            $0.isCanceled = true
            $0.callProvider = "Zoom"
        }
        #expect(canceled.caption == "Canceled by the organizer." && canceled.captionSymbol == "xmark.circle")
        #expect(!canceled.actions.contains(.join) && canceled.callLine == nil)
        #expect(canceled.primary == nil)
    }

    @Test func allDayHasNoJoin() {
        let allDay = state(startsIn: -60, length: 24 * 60) {
            $0.isAllDay = true
            $0.callProvider = "Zoom"
        }
        #expect(!allDay.actions.contains(.join) && allDay.caption == nil && !allDay.rows.contains(.halo))
    }

    @Test func repeatingShowsTheRepeatRowAndADetachedOccurrenceSaysSo() {
        let repeating = state(startsIn: 120) { $0.isRepeating = true }
        #expect(repeating.rows == [.header, .date, .repeatRule, .calendar, .footer])
        let detached = state(startsIn: 120) {
            $0.isRepeating = true
            $0.isDetached = true
        }
        #expect(detached.caption == "This occurrence was changed.")
    }

    @Test func readOnlyAndBirthdaysFooters() {
        #expect(state(startsIn: 120) { $0.readOnly = .subscribed }.footerReason == "Read only: subscribed calendar")
        #expect(state(startsIn: 120) { $0.readOnly = .holidays }.footerReason == "Read only: Holidays")
        let birthday = state(startsIn: -60, length: 24 * 60) {
            $0.isAllDay = true
            $0.readOnly = .birthdays
        }
        #expect(birthday.footerReason == "Read only: Birthdays from Contacts")
    }

    @Test func showAsOnlyWhenNotBusy() {
        #expect(state(startsIn: 120) { $0.showAs = "Free" }.rows.contains(.showAs))
        #expect(!state(startsIn: 120).rows.contains(.showAs))
    }

    @Test func updatedAndMovedLiveLines() {
        let updated = state(startsIn: 120) { $0.live = .updated }
        #expect(updated.liveLine == "Updated just now" && updated.rows[1] == .liveLine)
        let moved = state(startsIn: 120) { $0.live = .moved(to: "Thu, Dec 10, 3:00 PM") }
        #expect(moved.liveLine == "Moved to Thu, Dec 10, 3:00 PM.")
        #expect(moved.primary == .goThere)
        #expect(moved.actions.first == .goThere)
    }

    @Test func deletedKeepsTheContentWithCloseAlone() {
        let deleted = state(startsIn: 5) {
            $0.live = .deleted
            $0.callProvider = "Zoom"
        }
        #expect(deleted.liveLine == "This event was deleted.")
        #expect(deleted.actions == [.close] && deleted.primary == .close)
        #expect(!deleted.rows.contains(.halo) && deleted.callLine == nil)
    }

    @Test func accessLostReplacesTheContentWithOpenSystemSettingsPrimary() {
        let lost = state(startsIn: 120) { $0.live = .accessLost }
        #expect(lost.rows == [.liveLine])
        #expect(lost.liveLine == "Halo can't see your calendar anymore.")
        #expect(lost.actions == [.openSystemSettings, .close] && lost.primary == .openSystemSettings)
    }

    @Test func aRouterHiddenActionIsAbsentFromTheButtons() {
        let hidden = state(startsIn: 5) {
            $0.callProvider = "Zoom"
            $0.served = State.Served(join: false, copyLink: false, openInCalendar: false, openURL: true)
        }
        #expect(hidden.actions == [.videoCall])
        #expect(hidden.primary == nil)
    }

    @Test func rowsNeverReorderBetweenStates() {
        let order: [State.Row] = [
            .header, .caption, .liveLine, .date, .repeatRule, .calendar, .alerts, .showAs, .invitation, .url, .notes,
            .halo, .footer,
        ]
        let everything = state(startsIn: 5) {
            $0.callProvider = "Zoom"
            $0.isRepeating = true
            $0.hasAlerts = true
            $0.showAs = "Free"
            $0.invitation = .accepted
            $0.hasURL = true
            $0.hasNotes = true
            $0.readOnly = .invitation
            $0.live = .updated
        }
        #expect(everything.rows == order)
    }
}
