import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The owner's tasks and decisions as suggested relations (add-knowledge-graph 3.3, O5). Off by default, copied from the
/// item's own fields, and never a fact.
@Suite struct GraphLayerCTests {
    private struct Setup {
        let f: GraphNameFixture
        let meeting: String
        var store: LocalStore { f.store }

        init() async throws {
            f = try await GraphNameFixture()
            meeting = try await finishedMeeting(f.store, at: f.start, seconds: 2, title: "Planning")
            try await transcribe("I will send the budget on Friday", "We agreed to launch in March")
        }

        func transcribe(_ mine: String, _ theirs: String) async throws {
            let generation = try #require(try await store.meeting(id: meeting)).redactionGeneration
            for (track, start, text) in [(MeetingTrack.me, 100, mine), (.others, 700, theirs)] {
                try await store.replaceSegments(
                    meetingID: meeting, track: track, with: [.init(startMs: start, endMs: start + 500, text: text)],
                    engine: "ultra", ms: 1, redactionGeneration: generation)
            }
        }

        func summarize(owner: String? = "Jon Reed", due: String? = "2025-12-19") async throws {
            let input = try #require(try await store.meetingSummaryInput(id: meeting))
            let mine = try #require(input.segments.first { $0.track == .me })
            let theirs = try #require(input.segments.first { $0.track == .others })
            _ = try await store.saveMeetingSummary(
                MeetingSummaryDraft(
                    template: "general", modelID: "test-model", milliseconds: 12, droppedLines: 0,
                    lines: [
                        .init(kind: .overview, text: "Budget and launch", segmentIDs: [mine.id]),
                        .init(kind: .decision, text: "Launch in March", segmentIDs: [theirs.id]),
                        .init(
                            kind: .action, text: "Send the budget", owner: owner,
                            duePhrase: due.map { _ in "on Friday" },
                            dueDay: due, segmentIDs: [mine.id, theirs.id]),
                    ]), for: input, at: f.start)
        }

        func line(_ kind: MeetingSummaryLineKind) async throws -> String {
            try #require(try await store.meetingSummary(meetingID: meeting)?.lines.first { $0.kind == kind }).id
        }

        func settle() async throws {
            for _ in 0..<50 where try await store.advanceGraphClaimWork(mayProceed: { true }) == .idle { return }
            Issue.record("the claim pass did not settle")
        }

        /// "PREDICATE value xN", N lines of evidence.
        func claims() async throws -> [String] {
            try await store.withDatabase { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT e.type||' '||coalesce(n.display_name,e.literal,'meeting')||' x'||count(ev.id) FROM edge e
                        JOIN edge_evidence ev ON ev.edge_id=e.id LEFT JOIN entity n ON n.node_key=e.dst_key
                        WHERE e.layer='C' AND e.status='suggested' AND e.author='system' GROUP BY e.id ORDER BY 1
                        """)
            }
        }

        func ids() async throws -> [String] {
            try await store.withDatabase { db in
                try String.fetchAll(
                    db, sql: "SELECT id FROM edge WHERE layer='C' UNION ALL SELECT id FROM edge_evidence ORDER BY 1")
            }
        }

        func leftovers() async throws -> Int {
            try await store.withDatabase { db in
                try Int.fetchOne(
                    db,
                    sql: """
                        SELECT (SELECT count(*) FROM edge WHERE layer='C')
                          +(SELECT count(*) FROM graph_node WHERE key GLOB 'item:*')
                          +(SELECT count(*) FROM graph_membership WHERE kind='meeting')
                          +(SELECT count(*) FROM pragma_foreign_key_check)
                        """) ?? -1
            }
        }
    }

    @Test func nothingIsProjectedUntilItIsSwitchedOn() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.summarize()
        _ = try await s.store.editMeetingSummaryLine(id: s.line(.action), .status(.open), at: s.f.start)
        #expect(try await s.store.advanceGraphClaimWork { true } == .idle)
        #expect(try await s.leftovers() == 0)
        try await s.store.setProjectsGraphClaims(true)
        try await s.settle()
        #expect(try await s.claims() == ["ASSIGNED_TO Jon Reed x2", "DUE_ON 2025-12-19 x2", "STATUS open x2"])
        try await s.store.setProjectsGraphClaims(false)
        #expect(try await s.leftovers() == 0)
        // A new session starts off, whatever the last one did.
        await s.store.close()
        let next = s.f.files.store()
        try await next.open()
        #expect(try await next.advanceGraphClaimWork { true } == .idle)
        await next.close()
    }

    /// A task nobody added and a decision nobody touched are the model's drafts.
    @Test func onlyWhatTheOwnerTookOnCounts() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.setProjectsGraphClaims(true)
        try await s.summarize()
        try await s.settle()
        #expect(try await s.leftovers() == 0)
        let decision = try await s.line(.decision)
        let set = try #require(
            try await s.store.editMeetingSummaryLine(id: decision, .text("Launch on 3 March"), at: s.f.start))
        try await s.settle()
        #expect(try await s.claims() == ["DECIDED_IN meeting x1"])
        // Undo returns the model's words, so the decision is a draft again.
        _ = try await s.store.undoChangeSet(id: set, at: s.f.start)
        try await s.settle()
        #expect(try await s.claims().isEmpty)
        let task = try await s.line(.action)
        _ = try await s.store.editMeetingSummaryLine(id: task, .status(.done), at: s.f.start)
        try await s.settle()
        #expect(try await s.claims().contains("STATUS done x2"))
        _ = try await s.store.editMeetingSummaryLine(id: task, .remove, at: s.f.start)
        try await s.settle()
        #expect(try await s.leftovers() == 0)
        // The summary itself was only read.
        #expect(
            try await s.store.meetingSummary(meetingID: s.meeting)?.lines.first { $0.kind == .decision }?.text
                == "Launch in March")
    }

    @Test func anAssigneeIsAPersonOnlyWhenTheNameIsClear() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.setProjectsGraphClaims(true)
        try await s.summarize(due: nil)
        _ = try await s.store.editMeetingSummaryLine(id: s.line(.action), .status(.open), at: s.f.start)
        try await s.settle()
        func assignee() async throws -> String? {
            try await s.store.withDatabase { db in
                try String.fetchOne(
                    db, sql: "SELECT coalesce(dst_key,'\"'||literal||'\"') FROM edge WHERE type='ASSIGNED_TO'")
            }
        }
        #expect(try await assignee() == "\"Jon Reed\"")
        let jon = try await s.store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: s.f.start).identity
        try await s.settle()
        #expect(try await assignee() == jon.id)
        // Still no fact about Jon: nothing reads a suggestion.
        let query = GraphNeighborQuery(nodeID: jon.id, scope: s.f.scope, time: .during(nil), includeMentions: true)
        #expect(try await s.store.graphNeighbors(query).neighbors.isEmpty)
        #expect(try await s.store.graphViewProjection(scope: s.f.scope, time: .during(nil)).rows.isEmpty)
        let other = try await s.store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: s.f.start)
        try await s.settle()
        #expect(try await assignee() == "\"Jon Reed\"")
        _ = try await s.store.undoChangeSet(id: other.changeSetID, at: s.f.start)
        try await s.settle()
        #expect(try await assignee() == jon.id)
        try await s.store.forgetGraphIdentity(id: jon.id, expectedRevision: jon.revision, at: s.f.start)
        #expect(try await s.f.leftover(String(jon.id.dropFirst("entity:".count))) == nil)
        try await s.settle()
        #expect(try await assignee() == "\"Jon Reed\"")
    }

    /// The same items read again keep their rows, also when the transcript's revision moved under unchanged lines.
    @Test func replayAndRevisionDriftDuplicateNothing() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.setProjectsGraphClaims(true)
        try await s.summarize()
        _ = try await s.store.editMeetingSummaryLine(id: s.line(.action), .status(.open), at: s.f.start)
        try await s.settle()
        let before = try await s.ids()
        #expect(before.count == 9)
        for _ in 0..<2 {
            try await s.store.setProjectsGraphClaims(true)
            try await s.settle()
            #expect(try await s.ids() == before)
        }
        let old = try #require(try await s.store.snapshotGraphMeetingMentions(id: s.meeting)).revision
        _ = try await s.store.trashMeeting(id: s.meeting, at: s.f.start)
        try await s.settle()
        #expect(try await s.leftovers() == 0)
        _ = try await s.store.restoreMeeting(id: s.meeting, at: s.f.start)
        try await s.settle()
        #expect(try await s.claims().count == 3)
        #expect(try #require(try await s.store.snapshotGraphMeetingMentions(id: s.meeting)).revision != old)
        let stale = try await s.store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT count(*) FROM graph_membership g JOIN meeting m ON m.id=g.source_id
                    WHERE g.kind='meeting' AND g.revision<>CAST(m.retrieval_revision AS TEXT)
                    """)
        }
        #expect(stale == 0)
        // A summary with a new version keeps the task, which moves to it.
        try await s.summarize()
        try await s.settle()
        #expect(try await s.claims().count == 3)
    }

    /// The words go with the transcript they were cited from, in the same transaction.
    @Test(arguments: [false, true]) func aRemovedSourceTakesItsClaims(redact: Bool) async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        try await s.store.setProjectsGraphClaims(true)
        try await s.summarize(owner: "Quillfeather")
        _ = try await s.store.editMeetingSummaryLine(id: s.line(.action), .status(.open), at: s.f.start)
        try await s.settle()
        #expect(try await s.claims().contains("ASSIGNED_TO Quillfeather x2"))
        if redact {
            let line = try #require(try await s.store.meetingSegments(id: s.meeting).first)
            try await s.store.redactMeetingSegment(meetingID: s.meeting, segmentID: line.id)
        } else {
            try await s.store.deleteMeetingNow(id: s.meeting)
        }
        #expect(try await s.f.leftover("Quillfeather") == nil)
        #expect(!contains(Data("Quillfeather".utf8), in: try await decryptedPages(s.store)))
        try await s.settle()
        #expect(try await s.claims().isEmpty)
    }
}
