import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

@Suite struct MeetingPlaybackInvalidationTests {
    private final class Calls: Sendable {
        private let storage = Mutex<[Set<String>?]>([])

        func install(on store: LocalStore) async {
            await store.setMeetingPlaybackInvalidationHandler { ids in
                MainActor.assertIsolated()
                self.storage.withLock { $0.append(ids) }
            }
        }

        var values: [Set<String>?] { storage.withLock { $0 } }
    }

    @Test func retentionStopsOnlyAffectedMeetingsBeforeDeletingRecordings() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let due = try await finishedMeeting(store, at: now, audioExpiresAt: now.addingTimeInterval(60))
        let kept = try await finishedMeeting(store, at: now)
        let expiredTrash = try await finishedMeeting(store, at: now)
        try await store.trashMeeting(id: expiredTrash, at: now.addingTimeInterval(-31 * 86_400))
        let calls = Calls()
        await calls.install(on: store)
        let expected: Set<String> = [due, expiredTrash]
        try await store.withWrite { db in
            db.add(
                function: DatabaseFunction("playback_stopped", argumentCount: 0, pure: false) { _ in
                    calls.values == [expected] ? 1 : 0
                })
            try db.execute(
                sql: """
                    CREATE TEMP TRIGGER require_stopped BEFORE DELETE ON main.recording
                    WHEN NOT playback_stopped() BEGIN SELECT RAISE(ABORT, 'playback still active'); END
                    """)
        }
        try await store.runRetention(at: now.addingTimeInterval(120))
        #expect(try await store.meeting(id: expiredTrash) == nil)
        #expect(try await store.meeting(id: due)?.hasAudio == false)
        #expect(try await store.meeting(id: kept)?.hasAudio == true)
        try await store.runRetention(at: now.addingTimeInterval(180))
        #expect(calls.values == [expected])
        try await store.withWrite { db in try db.execute(sql: "DROP TRIGGER require_stopped") }
        try await store.deleteAllMeetingAudio()
        try await store.deleteAllMeetingAudio()
        await store.close()
        #expect(calls.values == [expected, [kept], nil])
    }

    @Test func trashUndoAndPurgeIgnoreRenamesAndStaleDeletions() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let now = Date()
        let first = try await finishedMeeting(store, at: now)
        let second = try await finishedMeeting(store, at: now)
        let calls = Calls()
        await calls.install(on: store)
        let rename = try #require(try await store.renameMeeting(id: first, title: "Meeting", at: now))
        try await store.undoChangeSet(id: rename, at: now)
        try await store.trashMeeting(id: first, at: now)
        let restore = try await store.restoreMeeting(id: first, at: now)
        #expect(try await !store.deleteTrashedItem(id: first, kind: .meeting))
        try await store.undoChangeSet(id: restore, at: now)
        #expect(calls.values == [[first], [first]])
        #expect(try await store.deleteTrashedItem(id: first, kind: .meeting))
        try await store.trashMeeting(id: second, at: now)
        try await store.emptyTrash()
        try await store.emptyTrash()
        #expect(calls.values == [[first], [first], [first], [second], [second]])
        await store.close()
    }

    @Test func redactionRecordingRemovalResumeAndProcessingInvalidateTheirMeeting() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date())
        try await store.replaceSegments(
            meetingID: id, track: .me, with: [.init(startMs: 50, endMs: 75, text: "Private")], engine: "test", ms: 1)
        let selected = try #require(try await store.meetingSegments(id: id).first)
        let calls = Calls()
        await calls.install(on: store)
        try await store.withWrite { db in
            db.add(
                function: DatabaseFunction("playback_stopped", argumentCount: 0, pure: false) { _ in
                    calls.values == [[id]] ? 1 : 0
                })
            try db.execute(
                sql: """
                    CREATE TEMP TRIGGER require_stopped BEFORE UPDATE OF redaction_generation ON main.meeting
                    WHEN NOT playback_stopped() BEGIN SELECT RAISE(ABORT, 'playback still active'); END
                    """)
        }
        try await store.redactMeetingSegment(meetingID: id, segmentID: selected.id)
        #expect(calls.values == [[id]])
        let track = try #require(try await store.meeting(id: id)?.recordings.first)
        try await store.deleteRecording(id: track.id)
        try await store.prepareFinalTranscript(id: id, language: nil)
        try await store.resumeMeeting(id: id, gapStartMs: 1_000, gapEndMs: 2_000)
        try await store.setMeetingState(id: id, .processing)
        try await store.deleteMeetingNow(id: id)
        #expect(calls.values == Array(repeating: [id], count: 6))
        await store.setMeetingPlaybackInvalidationHandler(nil)
        await store.close()
        #expect(calls.values.count == 6)
    }
}
