import Foundation
import HaloCore
import Testing

@testable import Halo

/// `CalendarEventMapper` over copied EventKit fields (add-calendar-views D9, review M8): no EventKit, no real calendar.
@Suite struct CalendarMappingTests {
    let zone = TimeZone(identifier: "America/Los_Angeles")!
    let work = CalendarEventMapper.calendarInfo(FakeCalendar.work)

    private func map(
        _ fields: EventKitEventFields, calendar: CalendarInfo? = nil, participants: EventKitParticipants? = nil,
        notes: String? = nil
    ) -> CalendarOccurrence {
        CalendarEventMapper.occurrence(
            fields, calendar: calendar ?? work, participants: participants, notes: notes, fetchZone: zone)
    }

    private func moment(_ day: Int, _ hour: Int, _ minute: Int = 0, second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(
            from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    @Test func nonRepeatingEventIsKeyedByItemAlone() {
        let start = moment(8, 14)
        let occurrence = map(FakeCalendar.fields("a", start: start, timeZone: zone))
        #expect(occurrence.key == OccurrenceKey(itemID: "a", instance: .single))
        #expect(occurrence.occurrenceDate == start)
        let moved = map(FakeCalendar.fields("a", start: moment(8, 16), timeZone: zone))
        #expect(moved.key == occurrence.key)
    }

    @Test func repeatingEventIsKeyedByOccurrenceDate() {
        let start = moment(15, 9)
        let occurrence = map(FakeCalendar.fields("s", start: start, timeZone: zone, repeats: true))
        #expect(occurrence.key == OccurrenceKey(itemID: "s", instance: .occurrence(start)))
        #expect(occurrence.occurrenceDate == start)
    }

    @Test func detachedOccurrenceKeepsItsOriginalDate() {
        let tuesday = moment(8, 9)
        let wednesday = moment(9, 11)
        let occurrence = map(
            FakeCalendar.fields(
                "s", start: wednesday, timeZone: zone, occurrenceDate: tuesday, repeats: true, detached: true))
        #expect(occurrence.key == OccurrenceKey(itemID: "s", instance: .occurrence(tuesday)))
        #expect(occurrence.occurrenceDate == tuesday)
        #expect(occurrence.start == wednesday)
        #expect(occurrence.isDetached)
    }

    @Test func floatingAndAllDayRepeatingEventsUseWallClockKeys() {
        let start = moment(9, 7, 30)
        let floating = map(FakeCalendar.fields("f", start: start, timeZone: nil, repeats: true))
        let wall = CalendarWallClock(year: 2026, month: 12, day: 9, hour: 7, minute: 30)
        #expect(floating.key == OccurrenceKey(itemID: "f", instance: .wallClock(wall)))
        #expect(floating.timeZone == nil)

        let allDay = map(FakeCalendar.fields("d", start: moment(9, 0), minutes: 1440, allDay: true, repeats: true))
        let midnight = CalendarWallClock(year: 2026, month: 12, day: 9, hour: 0, minute: 0)
        #expect(allDay.key == OccurrenceKey(itemID: "d", instance: .wallClock(midnight)))
        #expect(allDay.isAllDay)
    }

    @Test func bothAllDayEndConventionsGiveTheSameEnd() {
        let start = moment(7, 0)
        let lastSecond = map(FakeCalendar.fields("x", start: start, end: moment(9, 23, 59, second: 59), allDay: true))
        let nextMidnight = map(FakeCalendar.fields("x", start: start, end: moment(10, 0), allDay: true))
        #expect(lastSecond.end == moment(10, 0))
        #expect(nextMidnight.end == moment(10, 0))
        let oneDay = map(FakeCalendar.fields("y", start: start, end: moment(7, 23, 59, second: 59), allDay: true))
        #expect(oneDay.end == moment(8, 0))
    }

    @Test func ownStatusComesFromTheCurrentUserParticipant() {
        let me = FakeCalendar.person("Cam", email: "cam@example.com", me: true, status: .pending)
        let other = FakeCalendar.person("Alex", email: "alex@example.com", status: .accepted)
        let fields = FakeCalendar.fields("m", start: moment(8, 10), hasAttendees: true)
        let mine = map(fields, participants: EventKitParticipants(organizer: me, attendees: [other, me]))
        #expect(mine.ownStatus == .needsReply)
        #expect(!mine.isInvitation)
        #expect(mine.readOnlyReason == nil)
        #expect(mine.hasInvitees)

        let notInvited = map(fields, participants: EventKitParticipants(organizer: nil, attendees: [other]))
        #expect(notInvited.ownStatus == .none)
        #expect(CalendarEventMapper.replyStatus(.accepted) == .accepted)
        #expect(CalendarEventMapper.replyStatus(.tentative) == .tentative)
        #expect(CalendarEventMapper.replyStatus(.declined) == .declined)
        #expect(CalendarEventMapper.replyStatus(.delegated) == .none)
    }

    @Test func organizerIsSomeoneElseMakesAnInvitation() {
        let me = FakeCalendar.person(nil, email: "cam@example.com", me: true, status: .tentative)
        let boss = FakeCalendar.person("Jordan", email: "jordan@example.com")
        let fields = FakeCalendar.fields(
            "i", start: moment(8, 9), timeZone: zone, occurrenceDate: moment(8, 9), repeats: true, detached: true,
            hasAttendees: true)
        let invitation = map(fields, participants: EventKitParticipants(organizer: boss, attendees: [boss, me]))
        #expect(invitation.isInvitation)
        #expect(invitation.ownStatus == .tentative)
        #expect(invitation.readOnlyReason == .invitation)
        #expect(invitation.key == OccurrenceKey(itemID: "i", instance: .occurrence(moment(8, 9))))

        let detail = CalendarEventMapper.detail(
            key: invitation.key, participants: EventKitParticipants(organizer: boss, attendees: [boss, me]),
            notes: nil, alarms: [])
        #expect(detail.organizerName == "Jordan")
        #expect(detail.invitees == [CalendarInvitee(displayName: "Jordan", isOrganizer: true)])
    }

    @Test func eachReadOnlyReason() {
        let fields = FakeCalendar.fields("r", start: moment(8, 9))
        let subscribed = CalendarEventMapper.calendarInfo(
            FakeCalendar.calendar("s", title: "Subscribed", type: .subscription, writable: false))
        let calDAVSubscribed = CalendarEventMapper.calendarInfo(
            FakeCalendar.calendar("c", title: "Shared feed", isSubscribed: true, writable: false))
        let birthdays = CalendarEventMapper.calendarInfo(
            FakeCalendar.calendar("b", title: "Birthdays", type: .birthday, writable: false))
        let readOnly = CalendarEventMapper.calendarInfo(FakeCalendar.calendar("ro", title: "Team", writable: false))
        #expect(map(fields, calendar: subscribed).readOnlyReason == .subscribed)
        #expect(map(fields, calendar: calDAVSubscribed).readOnlyReason == .subscribed)
        #expect(map(fields, calendar: birthdays).readOnlyReason == .birthdays)
        #expect(map(fields, calendar: readOnly).readOnlyReason == .calendar)
        #expect(map(fields).readOnlyReason == nil)

        var holidays = work
        holidays.kind = .holidays
        var suggestions = work
        suggestions.kind = .suggestions
        #expect(CalendarEventMapper.readOnlyReason(calendar: holidays, organizerIsSomeoneElse: false) == .holidays)
        #expect(
            CalendarEventMapper.readOnlyReason(calendar: suggestions, organizerIsSomeoneElse: false) == .suggestions)
        #expect(CalendarEventMapper.readOnlyReason(calendar: work, organizerIsSomeoneElse: true) == .invitation)
        #expect(CalendarEventMapper.readOnlyReason(calendar: subscribed, organizerIsSomeoneElse: true) == .subscribed)
    }

    @Test func callLinkFromURLLocationAndNotes() {
        let url = URL(string: "https://zoom.us/j/111")!
        let fromURL = map(FakeCalendar.fields("u", start: moment(8, 9), url: url))
        #expect(fromURL.callLinkHost == "zoom.us")
        #expect(fromURL.callLinkURL == url)

        let fromLocation = map(FakeCalendar.fields("l", start: moment(8, 9), location: "zoom.us/j/123"))
        #expect(fromLocation.callLinkHost == "zoom.us")
        #expect(fromLocation.callLinkURL == URL(string: "https://zoom.us/j/123"))

        let fromNotes = map(
            FakeCalendar.fields("n", start: moment(8, 9), hasNotes: true),
            notes: "Agenda first.\nJoin: <https://meet.google.com/abc-defg-hij> thanks")
        #expect(fromNotes.callLinkHost == "meet.google.com")
        #expect(fromNotes.callLinkURL == URL(string: "https://meet.google.com/abc-defg-hij"))
        #expect(fromNotes.hasNotes)

        let none = map(FakeCalendar.fields("z", start: moment(8, 9), location: "Room 4"))
        #expect(none.callLinkHost == nil && none.callLinkURL == nil)
    }

    @Test func colorsArePerAppearanceFromTheCalendar() {
        let color = CalendarColor(
            light: CalendarRGBA(red: 1, green: 0.5, blue: 0), dark: CalendarRGBA(red: 1, green: 0.6, blue: 0.2))
        let info = CalendarEventMapper.calendarInfo(FakeCalendar.calendar("o", title: "Orange", color: color))
        let occurrence = map(FakeCalendar.fields("c", calendar: "o", start: moment(8, 9)), calendar: info)
        #expect(occurrence.color.light == color.light)
        #expect(occurrence.color.dark == color.dark)
        #expect(occurrence.calendarID == "o")
    }

    @Test func calendarInfoCopiesAccountAndWritability() {
        let info = CalendarEventMapper.calendarInfo(FakeCalendar.calendar("w", title: "Home", sourceID: "src"))
        #expect(info.id == "w" && info.title == "Home" && info.sourceID == "src" && info.accountTitle == "iCloud")
        #expect(info.accountType == .calDAV && info.kind == .standard && info.isWritable)
    }

    @Test func inviteeNamesFallBackToTheAddressAndSkipTheUser() {
        let me = FakeCalendar.person("Cam", email: "cam@example.com", me: true)
        let unnamed = FakeCalendar.person(nil, email: "sam@example.com")
        let detail = CalendarEventMapper.detail(
            key: OccurrenceKey(itemID: "k", instance: .single),
            participants: EventKitParticipants(organizer: me, attendees: [me, unnamed]), notes: "Bring slides",
            alarms: [.relative(-600)])
        #expect(detail.organizerName == nil)
        #expect(detail.invitees.map(\.displayName) == ["sam@example.com"])
        #expect(detail.notes == "Bring slides")
        #expect(detail.alerts == [.relative(-600)])
    }
}
