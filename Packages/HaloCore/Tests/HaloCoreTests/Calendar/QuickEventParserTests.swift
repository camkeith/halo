import Foundation
import HaloCore
import Testing

/// D19: one date phrase and one time, range or length at the end of a typed title, read through `DateResolver`.
@Suite struct QuickEventParserTests {
    private static let zone = TimeZone(identifier: "America/New_York")!

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private static var resolver: DateResolver { DateResolver(calendar: calendar) }

    /// Wednesday 3 February 2027, 10:05 AM in New York.
    private static var now: Date {
        calendar.date(from: DateComponents(year: 2027, month: 2, day: 3, hour: 10, minute: 5))!
    }

    private static func parse(_ text: String) -> QuickEvent? {
        QuickEventParser.parse(text, now: now, resolver: resolver)
    }

    private static func parts(_ date: Date) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    /// The title, start day offset from today, start hour and minute, and the length in minutes.
    private static func read(_ text: String) -> (title: String, day: Int, hour: Int, minute: Int, minutes: Int)? {
        guard let event = Self.parse(text) else { return nil }
        let today = calendar.startOfDay(for: now)
        let day = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: event.start)).day ?? 0
        let parts = Self.parts(event.start)
        let minutes = Int(event.end.timeIntervalSince(event.start) / 60)
        return (event.title, day, parts.hour ?? 0, parts.minute ?? 0, minutes)
    }

    // MARK: Phrases that must not be read as times

    @Test(arguments: [
        "Sprint 4 to 5 review", "Room 12", "Version 2.1", "1:1 with Jon", "May the fourth plan",
    ])
    func theseAreTitles(text: String) {
        #expect(Self.parse(text) == nil, "\(text)")
    }

    @Test(arguments: [
        "Lunch", "", "   ", "Budget 2027 review", "Standup 9", "Call 5", "Q3 planning", "Review 101",
        "Phase 2", "Bug 4210", "Lunch tomorrow at", "for 30 min", "Mail Jon the deck", "Build 7.2.1",
        "Desk 3", "Gym tomorrow for 30 min",
    ])
    func theseReadNothing(text: String) {
        #expect(Self.parse(text) == nil, "\(text)")
    }

    // MARK: A day and a time

    @Test func lunchWithJonTomorrowAtNoon() throws {
        let event = try #require(Self.parse("Lunch with Jon tomorrow at noon"))
        #expect(event.title == "Lunch with Jon")
        #expect(!event.isAllDay)
        let start = Self.parts(event.start)
        #expect(start.day == 4)
        #expect(start.hour == 12)
        #expect(start.minute == 0)
        #expect(Self.parts(event.end).hour == 13)
        #expect(event.phrases.count == 1)
    }

    @Test(arguments: [
        ("Standup tomorrow at 9am", "Standup", 1, 9, 0, 60),
        ("Standup tomorrow at 9 am", "Standup", 1, 9, 0, 60),
        ("Coffee with Cameron tomorrow at 3pm", "Coffee with Cameron", 1, 15, 0, 60),
        ("Call at 3", "Call", 0, 15, 0, 60),
        ("Call 3pm", "Call", 0, 15, 0, 60),
        ("Sync 10:30pm", "Sync", 0, 22, 30, 60),
        ("Walk at midnight", "Walk", 1, 0, 0, 60),
        ("Deep work tomorrow at 9:15am", "Deep work", 1, 9, 15, 60),
        ("Review Q1 numbers tomorrow at 2pm", "Review Q1 numbers", 1, 14, 0, 60),
        ("Check-in tomorrow at 11am", "Check-in", 1, 11, 0, 60),
        ("Lunch with Jon, tomorrow at noon", "Lunch with Jon", 1, 12, 0, 60),
        ("tomorrow at noon", "", 1, 12, 0, 60),
    ])
    func aDayAndATime(text: String, title: String, day: Int, hour: Int, minute: Int, minutes: Int) throws {
        let read = try #require(Self.read(text), "\(text)")
        #expect(read.title == title, "\(text)")
        #expect(read.day == day, "\(text)")
        #expect(read.hour == hour, "\(text)")
        #expect(read.minute == minute, "\(text)")
        #expect(read.minutes == minutes, "\(text)")
    }

    // MARK: Ranges

    @Test(arguments: [
        ("Review 3 to 4:30", "Review", 0, 15, 0, 90),
        ("Review 6-7pm", "Review", 0, 18, 0, 60),
        ("Deep work 9am to 11am", "Deep work", 1, 9, 0, 120),
        ("Retro 2pm-3pm", "Retro", 0, 14, 0, 60),
        ("Hold 11pm to 1am", "Hold", 0, 23, 0, 120),
        ("Workshop tomorrow 9am to 5pm", "Workshop", 1, 9, 0, 480),
        ("Interview tomorrow at 2 to 3", "Interview", 1, 14, 0, 60),
    ])
    func aRange(text: String, title: String, day: Int, hour: Int, minute: Int, minutes: Int) throws {
        let read = try #require(Self.read(text), "\(text)")
        #expect(read.title == title, "\(text)")
        #expect(read.day == day, "\(text)")
        #expect(read.hour == hour, "\(text)")
        #expect(read.minute == minute, "\(text)")
        #expect(read.minutes == minutes, "\(text)")
    }

    /// "6-7am" names one half of the day for both ends. The other half is meant only when it makes the range shorter.
    @Test(arguments: [
        ("Gym 6-7am", "Gym", 1, 6, 0, 60),
        ("Gym 6 to 7 am", "Gym", 1, 6, 0, 60),
        ("Gym tomorrow 6:15-7am", "Gym", 1, 6, 15, 45),
        ("Lunch 11-1pm", "Lunch", 0, 11, 0, 120),
        ("Shift 9-5pm", "Shift", 1, 9, 0, 480),
        ("Rounds 10-12pm", "Rounds", 1, 10, 0, 120),
        ("Party 11-12am", "Party", 0, 23, 0, 60),
        ("Party 9pm to 2am", "Party", 0, 21, 0, 300),
        ("Drive 3pm to 10am", "Drive", 0, 15, 0, 1140),
        ("Lunch noon to 1pm", "Lunch", 0, 12, 0, 60),
    ])
    func aRangeWithOneHalfOfTheDay(text: String, title: String, day: Int, hour: Int, minute: Int, minutes: Int) throws {
        let read = try #require(Self.read(text), "\(text)")
        #expect(read.title == title, "\(text)")
        #expect(read.day == day, "\(text)")
        #expect(read.hour == hour, "\(text)")
        #expect(read.minute == minute, "\(text)")
        #expect(read.minutes == minutes, "\(text)")
    }

    /// A date the title still needs is part of the title: Tab would otherwise make "Prep for", all day Monday.
    @Test(arguments: [
        "Trip Dec 20 to Dec 24", "Offsite Monday to Wednesday", "Prep for Monday", "Prep for next Monday",
        "Offsite Monday and Tuesday", "Finish the report by tomorrow", "Finish the report before 5pm",
        "Drinks after 6pm", "Closed until Monday", "Trip Dec 20 - Dec 24", "Trip Dec 20-Dec 24",
        "Between Monday and Friday", "Leave from Monday",
    ])
    func aDateTheTitleNeedsStaysInIt(text: String) {
        #expect(Self.parse(text) == nil, "\(text)")
    }

    @Test(arguments: ["Meeting from 3 to 4", "Meeting from 3pm to 4pm", "Meeting - 3 to 4"])
    func theWordThatJoinsARangeGoes(text: String) throws {
        let read = try #require(Self.read(text), "\(text)")
        #expect(read.title == "Meeting", "\(text)")
        #expect(read.hour == 15, "\(text)")
        #expect(read.minutes == 60, "\(text)")
    }

    // MARK: Lengths

    @Test(arguments: [
        ("Gym tomorrow at 6am for 30 min", "Gym", 1, 6, 0, 30),
        ("Gym tomorrow at 6am for 30 minutes", "Gym", 1, 6, 0, 30),
        ("Focus tomorrow at 9am for 2 hours", "Focus", 1, 9, 0, 120),
        ("Focus tomorrow at 9am for 1 hour", "Focus", 1, 9, 0, 60),
        ("Stretch at 4pm for 15 mins", "Stretch", 0, 16, 0, 15),
    ])
    func aLength(text: String, title: String, day: Int, hour: Int, minute: Int, minutes: Int) throws {
        let read = try #require(Self.read(text), "\(text)")
        #expect(read.title == title, "\(text)")
        #expect(read.day == day, "\(text)")
        #expect(read.hour == hour, "\(text)")
        #expect(read.minutes == minutes, "\(text)")
    }

    @Test func aLengthIsMarkedAsItsOwnPhrase() throws {
        let text = "Gym tomorrow at 6am for 30 min"
        let event = try #require(Self.parse(text))
        #expect(event.phrases.count == 2)
        #expect(String(text[event.phrases[0]]) == "tomorrow at 6am")
        #expect(String(text[event.phrases[1]]) == "for 30 min")
    }

    // MARK: A day on its own

    @Test(arguments: ["Coffee with Cameron on Monday", "Coffee with Cameron Monday"])
    func aDayAloneIsAllDay(text: String) throws {
        let event = try #require(Self.parse(text), "\(text)")
        #expect(event.title == "Coffee with Cameron", "\(text)")
        #expect(event.isAllDay, "\(text)")
        #expect(Self.parts(event.start).hour == 0, "\(text)")
        #expect(event.end == Self.calendar.date(byAdding: .day, value: 1, to: event.start), "\(text)")
    }

    @Test func aRelativeTimeIsReadFromNow() throws {
        let event = try #require(Self.parse("Call Jon in 30 minutes"))
        #expect(event.title == "Call Jon")
        #expect(!event.isAllDay)
        #expect(Self.parts(event.start).hour == 10)
        #expect(Self.parts(event.start).minute == 35)
    }

    @Test func aPhraseOverSixWordsIsNotSearched() {
        // Seven words after the title: the parser does not look that far back.
        #expect(Self.parse("Plan the whole quarter with every single person tomorrow") != nil)
    }

    @Test func atMostOneDatePhraseIsRead() throws {
        // Only the trailing phrase is read; the earlier one stays in the title.
        let event = try #require(Self.parse("Monday notes tomorrow at 9am"))
        #expect(event.title == "Monday notes")
        #expect(Self.parts(event.start).day == 4)
    }

    @Test func tooLongToRead() {
        #expect(Self.parse(String(repeating: "a", count: 300) + " tomorrow at 9am") == nil)
    }
}
