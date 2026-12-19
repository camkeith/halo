import Foundation

/// The event popover's content for one occurrence and one moment (add-calendar-views D13, D14, D33): which rows show
/// in D13's fixed order, the status caption, the Invitation or Invitees words, the footer, the buttons in visual order and
/// the primary action. Rows with nothing to show are omitted and never reorder between states.
/// Pure; the App maps an occurrence into `Input` and draws the result.
public struct EventPopoverState: Equatable, Sendable {
    /// The user's own reply to an invitation (L7). Other attendees' statuses are never read.
    public enum Reply: Equatable, Sendable {
        case needsReply, tentative, accepted, declined
    }

    /// Why the event cannot be changed here (D13 footer).
    public enum ReadOnly: Equatable, Sendable {
        case subscribed, holidays, birthdays, suggestions, invitation, calendar
    }

    /// D14's live states while the popover is open.
    public enum Live: Equatable, Sendable {
        case none
        /// "Updated just now", for 4 s after a drawn value changed.
        case updated
        /// Moved out of the drawn range: "Moved to Thu, Dec 10, 3:00 PM." with Go There.
        case moved(to: String)
        case deleted
        case accessLost
    }

    /// The actions the router serves (D19). An action it hides is absent everywhere, never disabled.
    public struct Served: Equatable, Sendable {
        public var join: Bool
        public var copyLink: Bool
        public var openInCalendar: Bool
        public var openURL: Bool
        /// A meeting recorded from this event can open (add-small-requests D1).
        public var openMeeting: Bool

        public init(
            join: Bool = true, copyLink: Bool = true, openInCalendar: Bool = true, openURL: Bool = true,
            openMeeting: Bool = false
        ) {
            self.join = join
            self.copyLink = copyLink
            self.openInCalendar = openInCalendar
            self.openURL = openURL
            self.openMeeting = openMeeting
        }
    }

    public struct Input: Equatable, Sendable {
        public var start: Date
        public var end: Date
        public var isAllDay = false
        public var isCanceled = false
        public var isDetached = false
        public var isRepeating = false
        /// "Zoom", "Google Meet": the call provider's name when the event has a call link.
        public var callProvider: String?
        public var location: String?
        /// The location is the call link itself, so it is not shown a second time as a link (review M8).
        public var locationIsCallLink = false
        public var hasURL = false
        public var hasNotes = false
        public var hasAlerts = false
        /// Availability other than Busy ("Free", "Tentative", "Out of office").
        public var showAs: String?
        /// Someone else organizes the event; the user's own reply.
        public var invitation: Reply?
        /// "Sam Lee", read only while the details show.
        public var organizerName: String?
        /// The user organizes the event and it has invitees.
        public var organizesWithInvitees = false
        public var readOnly: ReadOnly?
        public var live: Live = .none
        public var served = Served()

        public init(start: Date, end: Date) {
            self.start = start
            self.end = end
        }
    }

    public enum Row: Equatable, Sendable {
        case header, caption, liveLine, date, repeatRule, calendar, alerts, showAs, invitation, url, notes, halo,
            footer
    }

    public enum Action: Equatable, Sendable {
        case videoCall, copyLink, goThere, replyInCalendar, inviteInCalendar, openURL, join, openMeeting, openInCalendar
        case close, openSystemSettings
    }

    public let rows: [Row]
    /// The one status caption: canceled, a changed occurrence, or D33's time caption.
    public let caption: String?
    public let captionSymbol: String?
    /// The D14 live line, or nil.
    public let liveLine: String?
    /// "Invitation" or "Invitees".
    public let invitationLabel: String?
    /// "From Sam Lee. You haven't replied." or "You're the organizer".
    public let invitationText: String?
    /// "Read only: subscribed calendar", "Invitation: change it in Calendar".
    public let footerReason: String?
    /// "Video call · Zoom", whenever a call link exists and the event has not ended.
    public let callLine: String?
    /// The buttons in visual order.
    public let actions: [Action]
    /// Return's action; nil means Return closes (D12).
    public let primary: Action?
    public let transition: PopoverLiveTransition

    public init(_ input: Input, now: Date) {
        let live = PopoverLiveTransition(
            start: input.start, end: input.end, now: now, isAllDay: input.isAllDay, isCanceled: input.isCanceled,
            hasCallLink: input.callProvider != nil)
        transition = live

        if case .accessLost = input.live {
            rows = [.liveLine]
            caption = nil
            captionSymbol = nil
            liveLine = "Halo can't see your calendar anymore."
            invitationLabel = nil
            invitationText = nil
            footerReason = nil
            callLine = nil
            actions = [.openSystemSettings, .close]
            primary = .openSystemSettings
            return
        }
        let deleted = input.live == .deleted

        if input.isCanceled {
            (caption, captionSymbol) = ("Canceled by the organizer.", "xmark.circle")
        } else if input.isDetached {
            (caption, captionSymbol) = ("This occurrence was changed.", "arrow.triangle.2.circlepath")
        } else if let time = live.caption {
            (caption, captionSymbol) = (time, "clock")
        } else {
            (caption, captionSymbol) = (nil, nil)
        }

        switch input.live {
        case .updated: liveLine = "Updated just now"
        case .moved(let to): liveLine = "Moved to \(to)."
        case .deleted: liveLine = "This event was deleted."
        case .none, .accessLost: liveLine = nil
        }

        if let reply = input.invitation {
            invitationLabel = "Invitation"
            let from = input.organizerName.map { "From \($0). " } ?? ""
            invitationText = from + Self.words(for: reply)
        } else if input.organizesWithInvitees {
            invitationLabel = "Invitees"
            invitationText = "You're the organizer"
        } else {
            invitationLabel = nil
            invitationText = nil
        }

        footerReason = input.readOnly.map(Self.footer)
        let callable = !deleted && live.showsCallLine
        callLine = callable ? input.callProvider.map { "Video call · \($0)" } : nil

        var rows: [Row] = [.header]
        if caption != nil { rows.append(.caption) }
        if liveLine != nil { rows.append(.liveLine) }
        rows.append(.date)
        if input.isRepeating { rows.append(.repeatRule) }
        rows.append(.calendar)
        if input.hasAlerts { rows.append(.alerts) }
        if input.showAs != nil { rows.append(.showAs) }
        if invitationText != nil { rows.append(.invitation) }
        if input.hasURL { rows.append(.url) }
        if input.hasNotes { rows.append(.notes) }
        let joins = !deleted && live.join != .hidden && input.served.join
        let opensMeeting = !deleted && input.served.openMeeting
        if joins || opensMeeting { rows.append(.halo) }
        if footerReason != nil || (!deleted && input.served.openInCalendar) { rows.append(.footer) }
        self.rows = rows

        var actions: [Action] = []
        if callLine != nil {
            actions.append(.videoCall)
            if input.served.copyLink { actions.append(.copyLink) }
        }
        if case .moved = input.live { actions.append(.goThere) }
        if !deleted {
            if input.invitation != nil { actions.append(.replyInCalendar) }
            if input.invitation == nil && input.organizesWithInvitees { actions.append(.inviteInCalendar) }
            if input.hasURL && input.served.openURL { actions.append(.openURL) }
            if input.served.openInCalendar { actions.append(.openInCalendar) }
            if joins { actions.append(.join) }
            if opensMeeting { actions.append(.openMeeting) }
        } else {
            actions = [.close]
        }
        self.actions = actions

        if deleted {
            primary = .close
        } else if case .moved = input.live {
            primary = .goThere
        } else if opensMeeting {
            primary = .openMeeting
        } else if joins && live.join == .primary {
            primary = .join
        } else {
            primary = nil
        }
    }

    static func words(for reply: Reply) -> String {
        switch reply {
        case .needsReply: "You haven't replied."
        case .tentative: "You said maybe."
        case .accepted: "You accepted."
        case .declined: "You declined."
        }
    }

    static func footer(_ reason: ReadOnly) -> String {
        switch reason {
        case .subscribed: "Read only: subscribed calendar"
        case .holidays: "Read only: Holidays"
        case .birthdays: "Read only: Birthdays from Contacts"
        case .suggestions: "Read only: Siri Suggestions"
        case .invitation: "Invitation: change it in Calendar"
        case .calendar: "Read only: calendar"
        }
    }
}
