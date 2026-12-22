import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The graph's background work as the app runs it (add-knowledge-graph 3.3, D4): one step at a time over notes,
/// meetings, invitations, the owner's items and counts, stopped anywhere, and finished after a restart.
@Suite struct GraphBackfillTests {
    private func advance(_ store: LocalStore, _ mayProceed: @escaping @Sendable () -> Bool = { true }) async throws
        -> RetrievalBackfillStep
    {
        try await store.advanceGraphBackfill(
            noteIndexer: GraphWordIndexer(), meetingIndexer: GraphWordIndexer(), mayProceed: mayProceed)
    }

    private func settle(_ store: LocalStore) async throws {
        for _ in 0..<600 where try await advance(store) == .idle { return }
        Issue.record("the graph pass did not settle")
    }

    /// What the passes produced, without the identifiers they made up.
    private func result(_ store: LocalStore) async throws -> [String] {
        try await store.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT 'edge '||e.type||' '||coalesce(a.display_name,substr(e.src_key,1,5))||' '||b.display_name
                      ||' '||ev.observed_at||' '||coalesce(ev.span_start,'') AS line
                    FROM edge e JOIN edge_evidence ev ON ev.edge_id=e.id
                    LEFT JOIN entity a ON a.node_key=e.src_key JOIN entity b ON b.node_key=e.dst_key
                    UNION ALL SELECT 'pair '||c.kind||' '||min(a.display_name,b.display_name)||' '||max(a.display_name,b.display_name)
                    FROM cooccur_event c JOIN entity a ON a.id=c.lhs JOIN entity b ON b.id=c.rhs
                    UNION ALL SELECT 'day '||n.display_name||' '||d.source_kind||' '||d.day||' '||d.evidence_count
                    FROM activity_day d JOIN entity n ON n.node_key=d.node_key ORDER BY line
                    """)
        }
    }

    private func seed() async throws -> GraphCalendarFixture {
        let c = try await GraphCalendarFixture()
        for name in ["Jon Reed", "Cameron Park"] { _ = try await c.person(name) }
        for index in 0..<4 {
            _ = try await c.store.createNote(
                title: "Plan \(index)", body: "Jon Reed met Cameron Park. Jon Reed left.",
                at: c.f.start.addingTimeInterval(Double(index) * 90_000))
        }
        _ = try await c.f.meeting("Cameron Park called Jon Reed.")
        _ = try await c.recording("standup", original: 10)
        try await c.publish([
            c.event("standup", at: 10, original: 10, "Jon Reed", "Cameron Park"),
            c.event("standup", at: 34, original: 34, "Jon Reed"),
        ])
        return c
    }

    /// Closing the library after any number of steps, with steps refused part way, ends like one undisturbed run.
    @Test func aRestartAnywhereEndsTheSame() async throws {
        let whole = try await seed()
        defer { whole.f.files.remove() }
        try await settle(whole.store)
        let expected = try await result(whole.store)
        #expect(expected.contains { $0.hasPrefix("edge ATTENDED") })
        #expect(expected.contains { $0.hasPrefix("edge OCCURRENCE_OF") })
        #expect(
            expected.filter { $0.hasPrefix("pair") } == ["pair meeting Cameron Park Jon Reed"]
                + Array(repeating: "pair note Cameron Park Jon Reed", count: 4))
        #expect(expected.contains("day Jon Reed calendar \(StoreTime.string(from: whole.hour(10)).prefix(10)) 1"))

        var random = SeededGenerator(seed: 5)
        for round in 0..<5 {
            let c = try await seed()
            defer { c.f.files.remove() }
            var store = c.store
            for _ in 0..<4 {
                for _ in 0..<Int.random(in: 0...5, using: &random) {
                    let calls = Counter()
                    let stop = Int.random(in: 1...20, using: &random)
                    do {
                        _ = try await advance(store) { calls.next() < stop }
                    } catch is CancellationError {}
                }
                await store.close()
                store = c.f.files.store()
                try await store.open()
            }
            try await settle(store)
            #expect(try await result(store) == expected, "round \(round)")
            await store.close()
        }
    }

    /// Nothing starts, and nothing is written, once the gate is closed.
    @Test func aClosedGateWritesNothing() async throws {
        let c = try await seed()
        defer { c.f.files.remove() }
        let before = try await c.store.read { db in try VaultRows.all(db) }
        for _ in 0..<3 {
            do {
                _ = try await advance(c.store) { false }
                Issue.record("a closed gate parks the pass")
            } catch is CancellationError {}
        }
        #expect(try await c.store.read { db in try VaultRows.all(db) } == before)
        try await settle(c.store)
        #expect(try await advance(c.store) == .idle)
    }

    /// The app's own runner takes these steps once the word index is idle, and only when it was given the matchers.
    @MainActor @Test(arguments: [true, false]) func theAppsRunnerReachesEveryPass(matching: Bool) async throws {
        let c = try await seed()
        defer { c.f.files.remove() }
        let runner = RetrievalBackfillRunner(
            store: c.store, mayRun: { true }, shouldPause: { false },
            graphNoteIndexer: matching ? GraphWordIndexer() : nil,
            graphMeetingIndexer: matching ? GraphWordIndexer() : nil, onError: { Issue.record($0) })
        let run = Task { await runner.run() }
        let deadline = ContinuousClock.now + waitLimit(.seconds(60))
        // Counts come last. Without matchers, wait for the word index and look for what should not be there.
        while ContinuousClock.now < deadline {
            let done =
                matching
                ? try await result(c.store).contains { $0.hasPrefix("day Jon Reed calendar") }
                : try await c.store.read { db in
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM retrieval_work") == 0
                }
            if done { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        run.cancel()
        await run.value
        #expect(try await result(c.store).isEmpty != matching)
    }

    private enum VaultRows {
        /// Rows in each graph table, the queue's cursors included.
        static func all(_ db: Database) throws -> [String] {
            try ["graph_membership", "edge", "mention", "cooccur_event", "activity_day", "graph_event_series"].map {
                "\($0) \(try Int.fetchOne(db, sql: "SELECT count(*) FROM \($0)") ?? -1)"
            }
                + String.fetchAll(
                    db, sql: "SELECT kind||source_id||generation||cursor||block_id FROM graph_work ORDER BY 1")
        }
    }
}
