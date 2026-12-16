import Foundation
import HaloCore
import Testing

@Suite struct DateDefaultsTests {
    private let now = DateFixture.now  // Monday, December 7, 2026, 6:44:31 PM, New York
    private let calendar = DateFixture.calendar()

    @Test func roundedDownToFiveMinutes() {
        #expect(DateDefaults.roundedDown(now, calendar: calendar) == DateFixture.date(2026, 12, 7, 18, 40))
        let boundary = DateFixture.date(2026, 12, 7, 18, 45)
        #expect(DateDefaults.roundedDown(boundary, calendar: calendar) == boundary)
        let fraction = DateFixture.date(2026, 12, 7, 18, 44).addingTimeInterval(59.75)
        #expect(DateDefaults.roundedDown(fraction, calendar: calendar) == DateFixture.date(2026, 12, 7, 18, 40))
        #expect(
            DateDefaults.roundedDown(now, toMinutes: 15, calendar: calendar) == DateFixture.date(2026, 12, 7, 18, 30))
    }

    @Test(arguments: [-7, 0, 7, 61])
    func unsupportedMinuteIntervalsUseTheFiveMinuteDefault(_ minutes: Int) {
        #expect(
            DateDefaults.roundedDown(now, toMinutes: minutes, calendar: calendar)
                == DateFixture.date(2026, 12, 7, 18, 40))
    }

    @Test func roundedDownOnAQuarterHourOffset() {
        let kathmandu = DateFixture.calendar("Asia/Kathmandu")
        let local = DateFixture.date(2026, 12, 7, 10, 3, in: "Asia/Kathmandu")
        let rounded = DateDefaults.roundedDown(local, calendar: kathmandu)
        #expect(rounded == DateFixture.date(2026, 12, 7, 10, 0, in: "Asia/Kathmandu"))
        #expect(kathmandu.dateComponents([.hour, .minute], from: rounded) == DateComponents(hour: 10, minute: 0))
    }

    @Test func meetingStart() {
        let event = DateFixture.date(2026, 12, 7, 15)
        let shortlyAfter = DateFixture.date(2026, 12, 7, 15, 2)
        #expect(DateDefaults.meetingStart(now: shortlyAfter, linkedEventStart: event, calendar: calendar) == event)
        #expect(
            DateDefaults.meetingStart(now: now, linkedEventStart: nil, calendar: calendar)
                == DateFixture.date(2026, 12, 7, 18, 40))
    }

    @Test func recordedDate() {
        let recording = DateFixture.date(2026, 11, 2, 9, 15)
        let file = DateFixture.date(2026, 11, 3, 8)
        let fromFile = DateDefaults.recordedDate(recordingCreated: nil, fileCreated: file)
        #expect(fromFile?.date == file)
        #expect(fromFile?.source == .file)
        let fromRecording = DateDefaults.recordedDate(recordingCreated: recording, fileCreated: file)
        #expect(fromRecording?.date == recording)
        #expect(fromRecording?.source == .recording)
        #expect(DateDefaults.recordedDate(recordingCreated: nil, fileCreated: nil) == nil)
    }

    @Test func dueDate() {
        let resolver = DateResolver(calendar: calendar)
        #expect(DateDefaults.dueDate(phrase: nil, now: now, resolver: resolver) == nil)
        #expect(DateDefaults.dueDate(phrase: "", now: now, resolver: resolver) == nil)
        #expect(DateDefaults.dueDate(phrase: "soonish", now: now, resolver: resolver) == nil)
        #expect(
            DateDefaults.dueDate(phrase: "next fri", now: now, resolver: resolver)?.date
                == DateFixture.date(2026, 12, 11))
        // Upcoming, whatever the resolver is later asked with.
        #expect(
            DateDefaults.dueDate(phrase: "fri", now: now, resolver: resolver)?.date == DateFixture.date(2026, 12, 11))
    }

    @Test func reminderNeverInThePast() {
        let today = DateFixture.date(2026, 12, 7)
        #expect(
            DateDefaults.reminder(dueDay: today, now: now, calendar: calendar) == DateFixture.date(2026, 12, 7, 18, 50))
        let onBoundary = DateFixture.date(2026, 12, 7, 18, 45)
        #expect(
            DateDefaults.reminder(dueDay: DateFixture.date(2026, 12, 6), now: onBoundary, calendar: calendar)
                == DateFixture.date(2026, 12, 7, 18, 50))
        let yesterday = DateFixture.date(2026, 12, 6)
        let reminder = DateDefaults.reminder(dueDay: yesterday, now: now, calendar: calendar)
        #expect(reminder >= now.addingTimeInterval(5 * 60))
        #expect(reminder == DateFixture.date(2026, 12, 7, 18, 50))
        let beforeNine = DateFixture.date(2026, 12, 7, 8, 55)
        #expect(
            DateDefaults.reminder(dueDay: today, now: beforeNine, calendar: calendar)
                == DateFixture.date(2026, 12, 7, 9))
        let atNine = DateFixture.date(2026, 12, 7, 9)
        #expect(
            DateDefaults.reminder(dueDay: today, now: atNine, calendar: calendar)
                == DateFixture.date(2026, 12, 7, 9, 5))
    }

    @Test func reminderOnAFutureDay() {
        let friday = DateFixture.date(2026, 12, 11, 15, 30)
        #expect(
            DateDefaults.reminder(dueDay: friday, now: now, calendar: calendar) == DateFixture.date(2026, 12, 11, 9))
        let tokyo = DateFixture.calendar("Asia/Tokyo", locale: "ja_JP")
        let fridayInTokyo = DateFixture.date(2026, 12, 11, in: "Asia/Tokyo")
        #expect(
            DateDefaults.reminder(dueDay: fridayInTokyo, now: now, calendar: tokyo)
                == DateFixture.date(2026, 12, 11, 9, in: "Asia/Tokyo"))
    }

    @Test func rangeOpening() {
        #expect(
            DateDefaults.rangeOpening(current: nil, now: now, calendar: calendar)
                == DateFixture.interval(DateFixture.date(2026, 12, 1), DateFixture.date(2026, 12, 8)))
        let current = DateFixture.interval(DateFixture.date(2026, 11, 2), DateFixture.date(2026, 11, 9))
        #expect(DateDefaults.rangeOpening(current: current, now: now, calendar: calendar) == current)
    }
}
