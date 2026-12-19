import Foundation
import HaloCore
import Testing

@testable import HaloData

/// What a calendar popover can open for one event (add-small-requests D1).
@Suite struct CalendarLinksTests {
    private let first = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var second: Date { first.addingTimeInterval(7 * 86_400) }

    private func meeting(_ store: LocalStore, at date: Date, series: String?) async throws -> String {
        try await store.createMeeting(
            createdAt: date, title: "Standup", sourceApp: nil, inPerson: false, language: nil,
            calendarSeriesKey: series, occurrenceDate: series == nil ? nil : date)
    }

    @Test func aRepeatingEventFindsOnlyItsOwnOccurrenceAndASingleEventFindsEveryRecording() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let one = try await meeting(store, at: first, series: "weekly")
        let two = try await meeting(store, at: second, series: "weekly")
        _ = try await meeting(store, at: first, series: "other")
        _ = try await meeting(store, at: first, series: nil)

        #expect(try await store.calendarLinks(seriesKey: "weekly", occurrence: first).meetings.map(\.id) == [one])
        #expect(try await store.calendarLinks(seriesKey: "weekly", occurrence: nil).meetings.map(\.id) == [two, one])
        #expect(try await store.calendarLinks(seriesKey: "unknown", occurrence: nil).isEmpty)
        let live = try #require(try await store.calendarLinks(seriesKey: "weekly", occurrence: first).meetings.first)
        #expect(live.state == .recording && live.durationMs == nil && live.startedAt == first)
    }

    @Test func onlyAMeetingLinkNamesAMeeting() throws {
        let id = UUID().uuidString
        #expect(LocalStore.meetingID(link: try #require(URL(string: LocalStore.meetingLink(id)))) == id)
        for other in [
            "halo://meeting/", "halo://note/\(id)", "https://meeting/\(id)", "halo://meeting/\(id)/x",
            "halo://meeting/x",
        ] {
            #expect(LocalStore.meetingID(link: try #require(URL(string: other))) == nil, "\(other)")
        }
        #expect(LocalStore.noteID(link: try #require(URL(string: LocalStore.noteLink(id)))) == id)
        #expect(LocalStore.noteID(link: try #require(URL(string: LocalStore.meetingLink(id)))) == nil)
    }

    @Test func notesThatLinkToTheMeetingAreListedOnceAndTrashIsLeftOut() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let one = try await meeting(store, at: first, series: "weekly")
        let two = try await meeting(store, at: first.addingTimeInterval(60), series: "weekly")
        let links = "[Standup](\(LocalStore.meetingLink(one))) and [again](\(LocalStore.meetingLink(two)))"
        let note = try await store.createNote(title: "Follow-ups", body: links, at: first)
        let trashed = try await store.createNote(title: "Old", body: links, at: first)
        _ = try await store.createNote(title: "Unrelated", body: "Standup", at: first)
        _ = try await store.trashNote(id: trashed, at: second)

        let found = try await store.calendarLinks(seriesKey: "weekly", occurrence: nil)
        #expect(found.notes == [.init(id: note, title: "Follow-ups")])

        try await store.setMeetingState(id: one, .processing)
        try await store.setMeetingState(id: two, .processing)
        _ = try await store.trashMeeting(id: two, at: second)
        #expect(try await store.calendarLinks(seriesKey: "weekly", occurrence: nil).meetings.map(\.id) == [one])
        _ = try await store.trashMeeting(id: one, at: second)
        #expect(try await store.calendarLinks(seriesKey: "weekly", occurrence: nil).isEmpty)
    }
}
