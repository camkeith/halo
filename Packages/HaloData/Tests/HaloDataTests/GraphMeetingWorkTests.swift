import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphMeetingWorkTests {
    @Test func restoresEligibleMeetingRootsWhenUpgradingV30() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v30-calendar-graph-grant")
        try await old.open()
        let done = try await startMeeting(old, at: date, title: "Finalized")
        let trashed = try await startMeeting(old, at: date, title: "In Trash")
        let processing = try await startMeeting(old, at: date, title: "Processing")
        for id in [done, trashed, processing] {
            try await old.setMeetingState(id: id, .processing)
        }
        for id in [done, trashed] {
            try await old.markFinalDone(id: id)
        }
        _ = try await old.trashMeeting(id: trashed, at: date)
        #expect(try await roots(old).isEmpty)
        await old.close()

        let expected = Set([done, trashed, processing].map { "meeting:\($0)" })
        let scope = GraphEvidenceScope(notes: .only([]), meetings: .only([done, trashed, processing]))
        let store = fixture.store()
        for _ in 0..<2 {
            try await store.open()
            #expect(try await store.migrationIdentifiers().last == "v35-meeting-calendar-proof")
            #expect(try await roots(store) == ["meeting:\(done)"])
            await store.close()
        }
        try await store.open()
        _ = try await store.restoreMeeting(id: trashed, at: date)
        try await store.markFinalDone(id: processing)
        #expect(try await roots(store) == expected)
        let key = "meeting:\(done)"
        #expect(try await store.graphNode(id: key, scope: scope, time: .asOf(date))?.kind == .meeting)
        _ = try await store.trashMeeting(id: done, at: date)
        #expect(try await roots(store) == expected)
        #expect(try await store.graphNode(id: key, scope: scope, time: .asOf(date)) == nil)
        try await store.deleteMeetingNow(id: done)
        #expect(try await roots(store) == expected.subtracting([key]))
        await store.close()
    }

    private func roots(_ store: LocalStore) async throws -> Set<String> {
        try await store.withDatabase { db in
            try String.fetchSet(db, sql: "SELECT key FROM graph_node WHERE kind='meeting'")
        }
    }

    @Test func resumesWithinTheSameOriginalBlockAfterReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let name = "Taylor Example"
        let person = try await store.createGraphIdentity(kind: .person, displayName: name, at: date).identity
        let meeting = try await startMeeting(store, at: date, title: "Planning")
        try await store.setMeetingState(id: meeting, .processing)
        let body = String(repeating: "\(name)\n", count: 67)
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 0, endMs: 1000, text: body)],
            engine: "fixture", ms: 5)
        try await store.markFinalDone(id: meeting)
        let indexer = RepeatName(personID: person.id, width: name.utf16.count, stride: name.utf16.count + 1)
        #expect(try await store.seedGraphMeetingWork(mayProceed: { true }))
        #expect(try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true }) == .projected)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM mention WHERE source_kind='meeting'") == 64)
            #expect(try Int.fetchOne(db, sql: "SELECT cursor FROM graph_work WHERE kind='meeting'") == 959)
        }
        await store.close()
        try await store.open()
        #expect(try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true }) == .projected)
        #expect(try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true }) == .projected)
        #expect(try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true }) == .idle)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM mention WHERE source_kind='meeting'") == 67)
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_work WHERE kind='meeting'") == 0)
        }
    }

    private struct RepeatName: GraphMeetingMentionIndexing {
        let personID: String
        let width: Int
        let stride: Int

        func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
            -> [GraphNoteMentionMatch]
        {
            guard mayProceed() else { throw CancellationError() }
            return Swift.stride(from: 0, to: snapshot.text.utf16.count, by: stride)
                .map { .init(personID: personID, range: $0..<($0 + width)) }
        }
    }
}
