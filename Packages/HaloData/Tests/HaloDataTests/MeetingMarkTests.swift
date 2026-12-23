import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Mark Moment's stored times (add-notch-meetings D14).
@Suite struct MeetingMarkTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func withStore(_ body: (LocalStore) async throws -> Void) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await body(store)
        await store.close()
    }

    private func marks(_ store: LocalStore) async throws -> Int {
        try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting_mark") ?? -1 }
    }

    @Test func aMarkIsStoredWhileTheMeetingRecords() async throws {
        try await withStore { store in
            let id = try await startMeeting(store, at: date)
            let mark = try #require(try await store.addMeetingMark(meetingID: id, atMs: 724_000, at: date))
            #expect(mark.atMs == 724_000 && mark.meetingID == id)
            let earlier = try #require(try await store.addMeetingMark(meetingID: id, atMs: 0, at: date))
            #expect(try await store.meetingMarks(meetingID: id) == [earlier, mark], "in time order")
            // The page reads marks with the meeting, and each other meeting keeps its own.
            #expect(try await store.meetingPlaybackSnapshot(id: id)?.marks == [earlier, mark])
            let other = try await startMeeting(store, at: date)
            #expect(try await store.meetingMarks(meetingID: other).isEmpty)
            #expect(try await store.addMeetingMark(meetingID: other, atMs: 724_500, at: date) != nil)
        }
    }

    /// A double press is one mark, on either side of the first; from 2 s on it is a new one.
    @Test func aSecondPressWithinTwoSecondsStoresNothing() async throws {
        try await withStore { store in
            let id = try await startMeeting(store, at: date)
            #expect(try await store.addMeetingMark(meetingID: id, atMs: 10_000, at: date) != nil)
            for near in [10_000, 10_001, 11_999, 8_001] {
                #expect(try await store.addMeetingMark(meetingID: id, atMs: near, at: date) == nil, "\(near)")
            }
            for far in [12_000, 8_000] {
                #expect(try await store.addMeetingMark(meetingID: id, atMs: far, at: date) != nil, "\(far)")
            }
            #expect(try await store.meetingMarks(meetingID: id).map(\.atMs) == [8_000, 10_000, 12_000])
            // Two presses that reach the store together are still one mark.
            async let first = store.addMeetingMark(meetingID: id, atMs: 60_000, at: date)
            async let second = store.addMeetingMark(meetingID: id, atMs: 60_300, at: date)
            #expect(try await [first, second].compactMap { $0 }.count == 1)
        }
    }

    @Test func nothingIsMarkedUnlessTheMeetingRecords() async throws {
        try await withStore { store in
            let id = try await startMeeting(store, at: date)
            for state in MeetingState.allCases where state != .recording {
                try await store.setMeetingState(id: id, state, endedAt: nil, durationMs: nil)
                #expect(try await store.addMeetingMark(meetingID: id, atMs: 5_000, at: date) == nil, "\(state)")
            }
            #expect(try await store.addMeetingMark(meetingID: "no such meeting", atMs: 5_000, at: date) == nil)
            #expect(try await marks(store) == 0)
            // A time before the start is refused, never clamped.
            try await store.setMeetingState(id: id, .recording, endedAt: nil, durationMs: nil)
            await #expect(throws: (any Error).self) {
                try await store.addMeetingMark(meetingID: id, atMs: -1, at: date)
            }
        }
    }

    @Test func removeAndUndoPutTheSameMarkBack() async throws {
        try await withStore { store in
            let id = try await startMeeting(store, at: date)
            let mark = try #require(try await store.addMeetingMark(meetingID: id, atMs: 5_000, at: date))
            try await store.removeMeetingMark(id: mark.id)
            #expect(try await store.meetingMarks(meetingID: id).isEmpty)
            try await store.removeMeetingMark(id: mark.id)
            // Undo works after the meeting ended too, and twice is once.
            try await store.setMeetingState(id: id, .done, endedAt: date, durationMs: 9_000)
            #expect(try await store.restoreMeetingMark(mark))
            #expect(try await store.restoreMeetingMark(mark))
            #expect(try await store.meetingMarks(meetingID: id) == [mark])
            // Nothing to put it back into.
            try await store.deleteMeetingNow(id: id)
            #expect(try await !store.restoreMeetingMark(mark))
            #expect(try await marks(store) == 0)
        }
    }

    /// Trash keeps the marks for Restore; Delete Now, Empty Trash and the 30-day purge erase them with the meeting.
    @Test func marksGoWithTheirMeeting() async throws {
        try await withStore { store in
            var ids: [String] = []
            for _ in 0..<4 {
                let id = try await startMeeting(store, at: date)
                #expect(try await store.addMeetingMark(meetingID: id, atMs: 1_000, at: date) != nil)
                try await store.setMeetingState(id: id, .done, endedAt: date, durationMs: 9_000)
                ids.append(id)
            }
            try await store.trashMeeting(id: ids[0], at: date)
            #expect(try await store.meetingMarks(meetingID: ids[0]).count == 1)
            #expect(try await store.addMeetingMark(meetingID: ids[0], atMs: 8_000, at: date) == nil)
            try await store.restoreMeeting(id: ids[0], at: date)
            #expect(try await store.meetingPlaybackSnapshot(id: ids[0])?.marks.count == 1)

            try await store.deleteMeetingNow(id: ids[1])
            #expect(try await marks(store) == 3)
            try await store.trashMeeting(id: ids[2], at: date)
            try await store.emptyTrash()
            #expect(try await marks(store) == 2)
            try await store.trashMeeting(id: ids[3], at: date)
            try await store.runRetention(at: date.addingTimeInterval(30 * 86_400))
            #expect(try await store.meetingMarks(meetingID: ids[3]).isEmpty)
            #expect(try await store.meetingMarks(meetingID: ids[0]).count == 1)
            #expect(try await marks(store) == 1)
        }
    }

    /// A mark holds no words, so redacting what was said around it leaves it where it is.
    @Test func redactionLeavesMarksAlone() async throws {
        try await withStore { store in
            let id = try await finishedMeeting(store, at: date, seconds: 2)
            try await store.setMeetingState(id: id, .recording, endedAt: nil, durationMs: nil)
            let mark = try #require(try await store.addMeetingMark(meetingID: id, atMs: 500, at: date))
            try await store.setMeetingState(id: id, .done, endedAt: date, durationMs: 2_000)
            try await store.replaceSegments(
                meetingID: id, track: .me, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: "a secret")],
                engine: "parakeetUltra", ms: 1)
            let segment = try #require(try await store.meetingSegments(id: id).first)
            try await store.redactMeetingSegment(meetingID: id, segmentID: segment.id)
            #expect(try await store.meetingMarks(meetingID: id) == [mark])
        }
    }

    /// The page follows one observation, so a new mark reaches it without a second one.
    @Test func aNewMarkReachesThePagesObservation() async throws {
        try await withStore { store in
            let id = try await startMeeting(store, at: date)
            var updates = try await store.observeMeetingPlayback(id).makeAsyncIterator()
            #expect(try await updates.next()??.marks.isEmpty == true)
            let mark = try #require(try await store.addMeetingMark(meetingID: id, atMs: 1_000, at: date))
            #expect(try await updates.next()??.marks == [mark])
            try await store.removeMeetingMark(id: mark.id)
            #expect(try await updates.next()??.marks.isEmpty == true)
        }
    }

    /// A library from before marks opens with its meetings and an empty table.
    @Test func anOlderLibraryGainsTheTable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        // By name, not number: a merge may renumber it.
        let plan = try LocalStore.migrationPlan().migrations
        let marks = try #require(plan.firstIndex { $0.hasSuffix("-meeting-marks") })
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: plan[marks - 1])
        try await old.open()
        let id = try await old.insertMeeting(title: "Planning", createdAt: date)
        await old.close()
        let store = fixture.store()
        try await store.open()
        #expect(try await store.migrationIdentifiers() == plan)
        #expect(try await store.meeting(id: id)?.title == "Planning")
        #expect(try await store.meetingMarks(meetingID: id).isEmpty)
        try await store.setMeetingState(id: id, .recording, endedAt: nil, durationMs: nil)
        #expect(try await store.addMeetingMark(meetingID: id, atMs: 1_000, at: date) != nil)
        await store.close()
    }
}
