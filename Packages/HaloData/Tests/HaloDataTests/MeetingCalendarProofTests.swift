import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct MeetingCalendarProofTests {
    private let work = CalendarGraphScope(sourceID: "A", calendarID: "1")
    private let home = CalendarGraphScope(sourceID: "B", calendarID: "1")
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func create(_ store: LocalStore, proof: MeetingCalendarProof?) async throws -> String {
        try await store.createMeeting(
            createdAt: now, title: "Planning", sourceApp: nil, inPerson: false, language: nil,
            calendarSeriesKey: "series", occurrenceDate: now, calendarProof: proof)
    }

    private func stored(_ store: LocalStore) async throws -> [String] {
        try await store.read { db in
            try String.fetchAll(db, sql: "SELECT meeting_id FROM meeting_calendar_proof")
        }
    }

    @Test func exactActiveIdentityAndMeetingScope() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        #expect(try await store.meetingCalendarPermit() == nil)
        let grant = try await store.grantCalendarGraphAccess(scopes: [work, home], endingAt: now, calendar: .current)
        let permit = try #require(try await store.meetingCalendarPermit())
        let original = grant.interval.start.addingTimeInterval(1)
        let proof = try #require(MeetingCalendarProof(permit: permit, scope: work, itemID: "item", original: original))
        let id = try await create(store, proof: proof)
        let legacy = try await create(store, proof: nil)
        for meeting in [id, legacy] {
            try await store.setMeetingState(id: meeting, .processing)
            try await store.markFinalDone(id: meeting)
        }
        let refresh = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        for calendar in grant.scopes {
            var start = grant.interval.start
            while start < now {
                let end = min(start.addingTimeInterval(31 * 86_400), now)
                let page = try await store.admitCalendarGraphPage(
                    refresh: refresh, scope: calendar, interval: DateInterval(start: start, end: end))
                let originals: [Date?] = start == grant.interval.start ? [nil, original, start] : []
                let events = originals.map {
                    CalendarGraphOccurrence(
                        itemID: "item", original: $0, title: "Planning",
                        interval: DateInterval(start: start.addingTimeInterval(3600), duration: 60),
                        timeZone: nil, inviteeNames: ["Sam"])
                }
                try await store.stageCalendarGraph(events, page: page, refresh: refresh) { true }
                start = end
            }
        }
        try await store.publishGraphSource(refresh) { true }
        let generation = try #require(try await store.activeGraphGeneration(.calendar))
        let scope = GraphEvidenceScope(notes: .only([]), meetings: .all)
        let excluded = GraphEvidenceScope(notes: .only([]), meetings: .only([legacy]))
        for calendar in grant.scopes {
            let rows = try await store.calendarGraphOccurrences(generation: generation, scope: calendar)
            #expect(rows.count == 3)
            for row in rows {
                let expected = calendar == work && row.event.original == original ? [id] : []
                let ids = try await store.recordedMeetingIDs(
                    generation: generation, occurrenceID: row.id, scope: scope, limit: 20
                ) { true }
                #expect(ids == expected)
                let hidden = try await store.recordedMeetingIDs(
                    generation: generation, occurrenceID: row.id, scope: excluded, limit: 20
                ) { true }
                #expect(hidden.isEmpty)
            }
        }
        let published = try await store.calendarGraphOccurrences(generation: generation, scope: work)
        let occurrenceID = try #require(published.first { $0.event.original == original }?.id)
        await #expect(throws: CancellationError.self) {
            try await store.recordedMeetingIDs(
                generation: generation, occurrenceID: occurrenceID, scope: scope, limit: 20
            ) {
                false
            }
        }
        // A conversation Always-on heard is no recording of an event (add-always-on D8).
        for (origin, expected) in [("heard", []), ("meeting", [id])] {
            try await store.withWrite { db in
                try db.execute(sql: "UPDATE meeting SET origin = ? WHERE id = ?", arguments: [origin, id])
            }
            let ids = try await store.recordedMeetingIDs(
                generation: generation, occurrenceID: occurrenceID, scope: scope, limit: 20
            ) { true }
            #expect(ids == expected)
        }
        _ = try await store.trashMeeting(id: id, at: now)
        let hidden = try await store.recordedMeetingIDs(
            generation: generation, occurrenceID: occurrenceID, scope: scope, limit: 20
        ) {
            true
        }
        #expect(hidden.isEmpty)
        try await store.quarantineCalendarGraph(revision: grant.revision)
        await #expect(throws: StoreError.conflict) {
            try await store.recordedMeetingIDs(
                generation: generation, occurrenceID: occurrenceID, scope: scope, limit: 20
            ) {
                true
            }
        }
        try await store.deleteMeetingNow(id: id)
        #expect(try await stored(store).isEmpty)
        await store.close()
    }

    @Test func forgetAndRecoveryLossLeaveMeetingIntact() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let grant = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: now, calendar: .current)
        let permit = try #require(try await store.meetingCalendarPermit())
        #expect(MeetingCalendarProof(permit: permit, scope: home, itemID: "item", original: nil) == nil)
        let proof = try #require(MeetingCalendarProof(permit: permit, scope: work, itemID: "item", original: nil))
        let id = try await create(store, proof: proof)
        #expect(try await stored(store) == [id])
        try await store.revokeCalendarGraphAccess(revision: grant.revision)
        #expect(try await stored(store).isEmpty)
        #expect(try await store.meeting(id: id)?.title == "Planning")
        _ = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: now, calendar: .current)
        _ = try await create(store, proof: proof)
        #expect(try await stored(store).isEmpty)
        await store.close()
        let pending = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await pending.open()
        await #expect(throws: StoreError.recoveryRequired) { try await pending.meetingCalendarPermit() }
        let recording = try await create(pending, proof: proof)
        #expect(try await pending.meeting(id: recording)?.title == "Planning")
        #expect(try await stored(pending).isEmpty)
        await pending.close()
    }
}
