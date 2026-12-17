import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct GraphMeetingWorkTests {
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
