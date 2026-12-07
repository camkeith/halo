import Foundation
import Testing

@testable import HaloUI

@Suite struct LibraryViewStateTests {
    private let zone = TimeZone(secondsFromGMT: 0)!
    private let older = Date(timeIntervalSince1970: 1_700_000_000)
    private let newer = Date(timeIntervalSince1970: 1_700_000_300)

    @Test func homeIsEmptyOnlyWhenAllCountsAreZero() {
        #expect(LibraryViewState(section: .home, snapshot: .empty, timeZone: zone).isEmpty)
        let meetings = LibrarySnapshot(meetings: [item("m", "Standup", older)])
        #expect(!LibraryViewState(section: .home, snapshot: meetings, timeZone: zone).isEmpty)
        let notes = LibrarySnapshot(notes: [item("n", "Shopping", older)])
        #expect(!LibraryViewState(section: .home, snapshot: notes, timeZone: zone).isEmpty)
        let dictations = LibrarySnapshot(dictations: [item("d", "Dictation", older)])
        #expect(!LibraryViewState(section: .home, snapshot: dictations, timeZone: zone).isEmpty)
    }

    @Test func eachSectionIsEmptyOnItsOwnCount() {
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", older)],
            notes: [],
            dictations: [item("d", "Dictation", newer)]
        )
        #expect(!LibraryViewState(section: .meetings, snapshot: snapshot, timeZone: zone).isEmpty)
        #expect(LibraryViewState(section: .notes, snapshot: snapshot, timeZone: zone).isEmpty)
        #expect(!LibraryViewState(section: .dictations, snapshot: snapshot, timeZone: zone).isEmpty)
        #expect(LibraryViewState(section: .meetings, snapshot: .empty, timeZone: zone).isEmpty)
        #expect(LibraryViewState(section: .notes, snapshot: .empty, timeZone: zone).isEmpty)
        #expect(LibraryViewState(section: .dictations, snapshot: .empty, timeZone: zone).isEmpty)
    }

    @Test func nonEmptySectionListsTitleAndTimestampNewestFirst() {
        let middle = Date(timeIntervalSince1970: 1_700_000_100)
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", middle), item("a", "Alpha", older), item("b", "Beta", older)],
            notes: [item("n", "Shopping", newer)],
            dictations: [item("d", "Dictation", older)]
        )
        let home = LibraryViewState(section: .home, snapshot: snapshot, timeZone: zone)
        #expect(home.rows.map(\.title) == ["Shopping", "Standup", "Dictation", "Beta", "Alpha"])
        #expect(
            home.rows.map(\.timestamp) == [
                "2023-11-14 22:18", "2023-11-14 22:15", "2023-11-14 22:13", "2023-11-14 22:13", "2023-11-14 22:13",
            ]
        )
        // Same instant: id "d" before "b" before "a".
        #expect(home.rows.map(\.id) == ["note:n", "meeting:m", "dictation:d", "meeting:b", "meeting:a"])

        let meetings = LibraryViewState(section: .meetings, snapshot: snapshot, timeZone: zone)
        #expect(meetings.rows.map(\.title) == ["Standup", "Beta", "Alpha"])
        #expect(meetings.rows.map(\.id) == ["meeting:m", "meeting:b", "meeting:a"])

        let notes = LibraryViewState(section: .notes, snapshot: snapshot, timeZone: zone)
        #expect(notes.rows.map(\.title) == ["Shopping"])
        #expect(notes.rows.map(\.timestamp) == ["2023-11-14 22:18"])

        let dictations = LibraryViewState(section: .dictations, snapshot: snapshot, timeZone: zone)
        #expect(dictations.rows.map(\.title) == ["Dictation"])
        #expect(dictations.rows.map(\.timestamp) == ["2023-11-14 22:13"])
    }

    @Test func emptyCopyAndSidebarAreTheFourSections() {
        #expect(LibrarySection.allCases.map(\.title) == ["Home", "Meetings", "Notes", "Dictations"])
        let copies: [(LibrarySection, String, String)] = [
            (.home, "Nothing here yet", "Dictations and meetings you record on this Mac appear here."),
            (.meetings, "No meetings yet", "Meetings you record on this Mac appear here."),
            (.notes, "No notes yet", "Notes you keep on this Mac appear here."),
            (.dictations, "No dictations yet", "Hold Fn in another app. The dictation appears here."),
        ]
        for (section, title, sentence) in copies {
            let state = LibraryViewState(section: section, snapshot: .empty, timeZone: zone)
            #expect(state.emptyTitle == title)
            #expect(state.emptySentence == sentence)
            #expect(state.navigationTitle == section.title)
            #expect(state.rows.isEmpty)
        }
    }

    /// A meeting row names its meeting, so the row can open it (add-meeting-capture D16).
    @Test func meetingRowsNameTheirMeeting() {
        let snapshot = LibrarySnapshot(
            meetings: [item("m1", "Standup", older)], dictations: [item("d1", "Dictation", newer)])
        let rows = LibraryViewState(section: .home, snapshot: snapshot, timeZone: zone).rows
        #expect(rows.map(\.meetingID) == [nil, "m1"])
        #expect(rows.map(\.dictationID) == ["d1", nil])
    }

    private func item(_ id: String, _ title: String, _ createdAt: Date) -> LibraryItem {
        LibraryItem(id: id, title: title, createdAt: createdAt)
    }
}
