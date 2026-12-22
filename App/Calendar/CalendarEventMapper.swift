import Foundation
import HaloCore

/// Turns copied EventKit fields into Halo's calendar values (add-calendar-views D9, review M8). Pure: no EventKit
/// import, so every rule is tested with plain values.
nonisolated enum CalendarEventMapper {
    /// A calendar as the sidebar and the popover show it. EventKit documents no field that marks a holidays or a Siri
    /// Suggestions calendar, so those read as subscribed or as a calendar that allows no changes.
    static func calendarInfo(_ fields: EventKitCalendarFields) -> CalendarInfo {
        let kind: CalendarInfo.Kind
        switch fields.type {
        case .birthday: kind = .birthdays
        case .subscription: kind = .subscribed
        case .local, .calDAV, .exchange: kind = fields.isSubscribed ? .subscribed : .standard
        }
        let account: CalendarInfo.AccountType
        switch fields.sourceType {
        case .local: account = .local
        case .exchange: account = .exchange
        case .calDAV: account = .calDAV
        case .mobileMe: account = .iCloud
        case .subscribed: account = .subscribed
        case .birthdays: account = .birthdays
        }
        return CalendarInfo(
            id: fields.id, title: fields.title, sourceID: fields.sourceID, accountTitle: fields.sourceTitle,
            accountType: account, color: fields.color, isWritable: fields.allowsContentModifications, kind: kind,
            supportedAvailabilities: fields.supportedAvailabilities)
    }

    /// The occurrence key (D9, review E4): the item id plus the occurrence date for a repeating or detached event, the
    /// item id alone otherwise; wall-clock components for a floating or all-day one. `fetchZone` is the default time
    /// zone the fetch ran in.
    static func key(_ fields: EventKitEventFields, fetchZone: TimeZone) -> OccurrenceKey {
        OccurrenceKey.make(
            itemID: fields.itemID, repeats: fields.hasRecurrenceRules, isDetached: fields.isDetached,
            occurrenceDate: fields.occurrenceDate ?? fields.start,
            isFloatingOrAllDay: fields.isAllDay || fields.timeZone == nil, fetchZone: fetchZone)
    }

    /// The graph groups occurrences by a provider item in one account and calendar. An external identifier
    /// alone cannot prove continuity after a provider changes its local item identifier.
    struct GraphIdentity: Hashable, Sendable {
        struct EventID: Hashable, Sendable {
            let sourceID: String
            let calendarID: String
            let itemID: String
        }

        let event: EventID
        let instance: OccurrenceKey.Instance

        /// Resolve a link only when one record in the provider's scoped result proves this identity.
        func uniqueMatch(in records: [EventKitEventFields], calendar: CalendarInfo) -> EventKitEventFields? {
            var match: EventKitEventFields?
            for record in records where CalendarEventMapper.graphIdentity(record, calendar: calendar) == self {
                guard match == nil else { return nil }
                match = record
            }
            return match
        }
    }

    /// Keep the original instant even for floating events. The grid's wall-clock and start fallbacks are lossy.
    static func graphIdentity(_ fields: EventKitEventFields, calendar: CalendarInfo) -> GraphIdentity? {
        guard calendar.id == fields.calendarID else { return nil }
        return graphIdentity(
            scope: CalendarGraphScope(sourceID: calendar.sourceID, calendarID: calendar.id),
            itemID: fields.itemID, repeating: fields.hasRecurrenceRules || fields.isDetached,
            original: fields.occurrenceDate)
    }

    static func graphIdentity(scope: CalendarGraphScope, itemID: String, repeating: Bool, original: Date?)
        -> GraphIdentity?
    {
        guard scope.isValid, !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let event = GraphIdentity.EventID(sourceID: scope.sourceID, calendarID: scope.calendarID, itemID: itemID)
        guard repeating else { return GraphIdentity(event: event, instance: .single) }
        guard let original else { return nil }
        return GraphIdentity(event: event, instance: .occurrence(original))
    }

    static func graphInvitation(
        identity: GraphIdentity, title: String, start: Date, end: Date, timeZone: TimeZone?, names: [String]
    ) -> CalendarGraphInvitation? {
        // EventKit can supply the address as the display name.
        let names = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("@") }
        guard !names.isEmpty, end >= start else { return nil }
        return CalendarGraphInvitation(
            identity: identity, title: title, interval: DateInterval(start: start, end: end),
            timeZone: timeZone, inviteeNames: names)
    }

    /// One occurrence. A light read skips the participant summary and notes. The notes are used only to find the
    /// call link and are not kept (review E8).
    static func occurrence(
        _ fields: EventKitEventFields, calendar: CalendarInfo?, participants: EventKitParticipantSummary?,
        notes: String?, fetchZone: TimeZone, seriesStart: Date? = nil
    ) -> CalendarOccurrence {
        let repeats = fields.hasRecurrenceRules || fields.isDetached
        let organizerIsSomeoneElse = participants?.organizerIsSomeoneElse ?? false
        let ownStatus = participants?.currentUserStatus.map(replyStatus) ?? .none
        let link = CallLinkHost.find(url: fields.url, location: fields.location, notes: notes)
        return CalendarOccurrence(
            key: key(fields, fetchZone: fetchZone),
            occurrenceDate: repeats ? (fields.occurrenceDate ?? fields.start) : fields.start,
            seriesStart: seriesStart, externalID: fields.externalID, calendarID: fields.calendarID,
            color: calendar?.color ?? CalendarColor(light: neutral, dark: neutral), title: fields.title,
            start: fields.start, end: end(fields, fetchZone: fetchZone), isAllDay: fields.isAllDay,
            timeZone: fields.isAllDay ? nil : fields.timeZone, location: fields.location, url: fields.url,
            hasNotes: fields.hasNotes, hasInvitees: fields.hasAttendees, hasAlarms: fields.hasAlarms,
            recurrence: fields.recurrence, isDetached: fields.isDetached, availability: fields.availability,
            status: fields.status, ownStatus: ownStatus, isInvitation: organizerIsSomeoneElse,
            readOnlyReason: readOnlyReason(calendar: calendar, organizerIsSomeoneElse: organizerIsSomeoneElse),
            callLinkHost: link?.host, callLinkURL: link?.url,
            fetchZone: fields.isAllDay || fields.timeZone == nil ? fetchZone : nil)
    }

    /// The popover's extra fields (D13): invitee names (the address when EventKit has no name), every invitee but the
    /// user, the organizer's name for an invitation, the notes and the alerts.
    static func detail(
        key: OccurrenceKey, participants: EventKitParticipants?, notes: String?, alarms: [CalendarAlert]
    ) -> CalendarEventDetail {
        let organizer = participants?.organizer
        let organizerName = organizer.flatMap { $0.isCurrentUser ? nil : displayName($0) }
        let invitees = (participants?.attendees ?? []).filter { !$0.isCurrentUser }.map { attendee in
            CalendarInvitee(
                displayName: displayName(attendee) ?? "",
                isOrganizer: organizer.map { sameParticipant($0, attendee) } ?? false)
        }.filter { !$0.displayName.isEmpty }
        return CalendarEventDetail(
            key: key, notes: notes, organizerName: organizerName, invitees: invitees, alerts: alarms)
    }

    /// Why the event cannot be changed here, or nil. The calendar's kind comes first, then an invitation, then a
    /// calendar that allows no changes.
    static func readOnlyReason(calendar: CalendarInfo?, organizerIsSomeoneElse: Bool) -> CalendarReadOnlyReason? {
        switch calendar?.kind {
        case .subscribed: return .subscribed
        case .holidays: return .holidays
        case .birthdays: return .birthdays
        case .suggestions: return .suggestions
        case .standard, nil: break
        }
        if organizerIsSomeoneElse { return .invitation }
        if let calendar, !calendar.isWritable { return .calendar }
        return nil
    }

    static func replyStatus(_ status: EventKitParticipantSummary.Status) -> CalendarReplyStatus {
        switch status {
        case .pending: return .needsReply
        case .accepted: return .accepted
        case .tentative: return .tentative
        case .declined: return .declined
        case .unknown, .delegated, .completed, .inProcess: return .none
        }
    }

    /// An all-day event's end as the midnight after its last day, whichever convention EventKit used (11:59:59 PM of
    /// the last day or the midnight after it, rule e).
    private static func end(_ fields: EventKitEventFields, fetchZone: TimeZone) -> Date {
        guard fields.isAllDay else { return fields.end }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = fetchZone
        let span = CalendarTimeRules.allDaySpan(start: fields.start, end: fields.end, in: calendar)
        return calendar.date(byAdding: .day, value: span.dayCount, to: span.firstDay) ?? fields.end
    }

    private static func displayName(_ participant: EventKitParticipantFields) -> String? {
        if let name = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        guard let url = participant.url else { return nil }
        let address =
            url.scheme?.lowercased() == "mailto" ? String(url.absoluteString.dropFirst(7)) : url.absoluteString
        return address.removingPercentEncoding ?? address
    }

    private static func sameParticipant(_ lhs: EventKitParticipantFields, _ rhs: EventKitParticipantFields) -> Bool {
        if let left = lhs.url, let right = rhs.url { return left == right }
        return lhs.name != nil && lhs.name == rhs.name
    }

    private static let neutral = CalendarRGBA(red: 0.5, green: 0.5, blue: 0.5)
}
