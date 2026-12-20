import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

@Suite(.timeLimit(.minutes(1))) @MainActor struct GraphSnapshotTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let all = GraphEvidenceScope(notes: .all, meetings: .all)

    @Test func emptyPageWithContinuationRetainsTheLaterEligibleProof() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let target = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let visible = try await store.createNote(title: "Visible", body: "[[Plan]]", at: start)
        _ = try await store.createNote(title: "Private", body: String(repeating: "[[Plan]] ", count: 64), at: start)
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE edge_evidence SET id='z-visible' WHERE edge_id IN (SELECT id FROM edge WHERE src_key=?)",
                arguments: [NoteGraph.noteKey(visible)])
        }
        let scope = GraphEvidenceScope(notes: .only([target, visible]), meetings: .only([]))
        let first = try await store.graphViewProjection(scope: scope, time: .during(nil))
        #expect(first.rows.isEmpty && first.next != nil)
        let snapshot = try await GraphStore(store: store).load(scope: scope, time: .during(nil))
        #expect(snapshot.generation == first.generation)
        #expect(snapshot.proofs.map(\.id) == ["z-visible"])
        #expect(Set(snapshot.nodes.map(\.title)) == ["Plan", "Visible"])
    }

    @Test func proofDatesPreserveGapsAndDeduplicateAdjacency() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let cutoff = start.addingTimeInterval(60)
        let resume = start.addingTimeInterval(120)
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]] and [[Plan]]", at: start)
        try await store.commitNote(id: source, title: "Journal", body: "Revised", author: .owner, at: cutoff)
        let later = try await store.createNote(title: "Follow-up", body: "[[Plan]]", at: resume)
        let snapshot = try await GraphStore(store: store).load(scope: all, time: .during(nil))
        #expect(snapshot.edges.count == 2)
        #expect(snapshot.proofs.count == 3)
        #expect(Set(snapshot.proofs.map(\.id)).count == 3)
        let authored = try #require(snapshot.edges.firstIndex { snapshot.nodes[$0.source].title == "Journal" })
        let edge = snapshot.edges[authored]
        #expect(snapshot.nodes[edge.target].title == "Plan")
        #expect(Array(snapshot.incidentEdges(at: edge.source)) == [authored])
        #expect(Set(snapshot.incidentEdges(at: edge.target)) == Set(snapshot.edges.indices))
        #expect(snapshot.acceptedDegrees[edge.source] == 1)
        #expect(snapshot.acceptedDegrees[edge.target] == 2)
        #expect(snapshot.proofs.prefix(2).allSatisfy { $0.edge == authored && $0.taint == .firstParty })
        #expect(snapshot.proofs.first?.time == .interval(start: start, end: cutoff))
        let detail = try #require(snapshot.edgeDetail(at: authored))
        #expect(detail.source.title == "Journal")
        #expect(detail.target.title == "Plan")
        #expect(detail.predicate == .linksTo)
        #expect(detail.status == edge.status)
        #expect(detail.proofCount == 2)
        #expect(detail.proof.id == snapshot.proofs.first?.id)
        #expect(detail.proof.time == .interval(start: start, end: cutoff))
        #expect(snapshot.edgeDetail(at: snapshot.edges.count) == nil)
        let endBoundary = snapshot.preview(.asOf(cutoff))
        #expect(!endBoundary.nodes.contains(true) && !endBoundary.edges.contains(true))
        let gap = snapshot.preview(.during(DateInterval(start: cutoff, end: resume)))
        #expect(!gap.nodes.contains(true) && !gap.edges.contains(true))
        let resumed = snapshot.preview(.asOf(resume))
        #expect(
            snapshot.edges.indices.filter { resumed.edges[$0] }.map { snapshot.nodes[snapshot.edges[$0].source].id }
                == [NoteGraph.noteKey(later)])
        #expect(resumed.nodes.filter { $0 }.count == 2)
    }

    @Test func localRankingUsesOnlyProjectedPathsAndExcludesHubsBeforeTraversal() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let focus = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let distant = try await store.createNote(title: "Distant", body: "Private content", at: start)
        let hub = try await store.createNote(title: "Hub", body: "[[Distant]]", at: start)
        let nearby = try await store.createNote(title: "Nearby", body: "[[Plan]] and [[Hub]]", at: start)
        let target = NoteGraph.noteKey(focus)
        let graph = GraphStore(store: store)

        let wide = try await graph.localRanking(
            focusID: target, depth: .three, excluding: [], scope: all, time: .during(nil))
        #expect(Set(try #require(wide).nodeIDs) == Set([focus, nearby, hub, distant].map(NoteGraph.noteKey)))
        let withoutHub = try await graph.localRanking(
            focusID: target, depth: .three, excluding: [NoteGraph.noteKey(hub)], scope: all, time: .during(nil))
        #expect(Set(try #require(withoutHub).nodeIDs) == Set([focus, nearby].map(NoteGraph.noteKey)))

        let narrow = GraphEvidenceScope(notes: .only([focus, nearby]), meetings: .only([]))
        let narrowSnapshot = try await graph.load(scope: narrow, time: .during(nil))
        #expect(narrowSnapshot.connectedIDs(to: NoteGraph.noteKey(nearby)) == [target])
        #expect(narrowSnapshot.connectedIDs(to: NoteGraph.noteKey(hub)).isEmpty)
        #expect(narrowSnapshot.acceptedDegrees == [1, 1])
        let beforeEvidence = try await graph.load(scope: all, time: .asOf(start.addingTimeInterval(-1)))
        #expect(beforeEvidence.acceptedDegrees.isEmpty)
        let scoped = try await graph.localRanking(
            focusID: target, depth: .three, excluding: [], scope: narrow, time: .during(nil))
        #expect(scoped == withoutHub)
        #expect(
            try await graph.localRanking(
                focusID: NoteGraph.noteKey(distant), depth: .one, excluding: [], scope: narrow, time: .during(nil))
                == nil)
    }

    @Test func localNeighborhoodReindexesProofsAndKeepsLinksBetweenNeighbors() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let nearby = try await store.createNote(title: "Nearby", body: "[[Plan]] and [[Plan]]", at: start)
        let other = try await store.createNote(title: "Other", body: "[[Plan]] and [[Nearby]]", at: start)
        let distant = try await store.createNote(title: "Distant", body: "[[Nearby]]", at: start)
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE edge_evidence SET id='!first' WHERE edge_id IN (SELECT id FROM edge WHERE src_key=?)",
                arguments: [NoteGraph.noteKey(distant)])
        }

        let graph = GraphStore(store: store)
        let full = try await graph.load(scope: all, time: .during(nil))
        #expect(full.proofs.first?.id == "!first")
        let target = NoteGraph.noteKey(plan)
        let result = try await graph.localNeighborhood(
            focusID: target, depth: .one, excluding: [], scope: all, time: .during(nil))
        let local = try #require(result)
        #expect(local.focusID == target)
        let snapshot = local.snapshot
        #expect(snapshot.generation == full.generation)
        #expect(snapshot.time == full.time)
        #expect(Set(snapshot.nodes.map(\.id)) == Set([plan, nearby, other].map(NoteGraph.noteKey)))
        #expect(Set(snapshot.nodes.map(\.id)) == Set(local.ranking.nodeIDs))
        #expect(snapshot.acceptedDegrees == [2, 2, 2])
        #expect(snapshot.edges.count == 3)
        #expect(snapshot.proofs.map(\.id) == Array(full.proofs.dropFirst().map(\.id)))
        for (index, edge) in snapshot.edges.enumerated() {
            let detail = try #require(snapshot.edgeDetail(at: index))
            #expect(snapshot.incidentEdges(at: edge.source).contains(index))
            #expect(snapshot.incidentEdges(at: edge.target).contains(index))
            let original = try #require(full.edges.firstIndex { $0.id == edge.id })
            let expected = try #require(full.edgeDetail(at: original))
            #expect(detail.source == expected.source && detail.target == expected.target)
            #expect(detail.proofCount == expected.proofCount)
            #expect(detail.proof.id == expected.proof.id)
            #expect(
                snapshot.proofs.filter { $0.edge == index }.map(\.id)
                    == full.proofs.filter { $0.edge == original }.map(\.id))
        }
    }

    @Test func localNeighborhoodRequiresExactScopedFocusAndKeepsSingleton() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let nearby = try await store.createNote(title: "Nearby", body: "[[Plan]]", at: start)
        let graph = GraphStore(store: store)
        let target = NoteGraph.noteKey(plan)
        let result = try await graph.localNeighborhood(
            focusID: target, depth: .one, excluding: [NoteGraph.noteKey(nearby)], scope: all, time: .asOf(start))
        let local = try #require(result)
        #expect(local.snapshot.nodes.map(\.id) == [target])
        #expect(local.snapshot.acceptedDegrees == [0])
        #expect(local.snapshot.incidentEdges(at: 0).isEmpty)
        #expect(local.snapshot.proofs.isEmpty && local.snapshot.edges.isEmpty)
        let narrow = GraphEvidenceScope(notes: .only([nearby]), meetings: .only([]))
        #expect(
            try await graph.localNeighborhood(
                focusID: target, depth: .one, excluding: [], scope: narrow, time: .asOf(start)) == nil)
        #expect(
            try await graph.localNeighborhood(
                focusID: "Plan", depth: .one, excluding: [], scope: all, time: .asOf(start)) == nil)
        #expect(
            try await graph.localNeighborhood(
                focusID: target, depth: .one, excluding: [target], scope: all, time: .asOf(start)) == nil)
        #expect(
            try await graph.localNeighborhood(
                focusID: target, depth: .one, excluding: [], scope: all, time: .asOf(start.addingTimeInterval(-1)))
                == nil)
    }

    @Test func finalizedMeetingWithoutEdgesIsOnlyVisibleInItsExactScope() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let id = try await store.createMeeting(
            createdAt: start, title: "Planning", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        let key = "meeting:\(id)"
        let scope = GraphEvidenceScope(notes: .only([]), meetings: .only([id]))
        let excluded = GraphEvidenceScope(notes: .only([]), meetings: .only([]))
        let graph = GraphStore(store: store)
        func lookup(_ scope: GraphEvidenceScope, _ time: GraphTimeFilter) async throws -> GraphStore.Neighborhood? {
            try await graph.localNeighborhood(focusID: key, depth: .one, excluding: [], scope: scope, time: time)
        }
        var updates = try await graph.snapshotUpdates().makeAsyncIterator()
        try #require(try await updates.next() != nil)
        #expect(try await lookup(scope, .asOf(start)) == nil)
        // Wait for each observation to retire the previous snapshot before checking the new state.
        try await store.setMeetingState(id: id, .processing)
        try #require(try await updates.next() != nil)
        try await store.markFinalDone(id: id)
        try #require(try await updates.next() != nil)
        #expect(try await store.graphNode(id: key, scope: scope, time: .asOf(start))?.kind == .meeting)
        let retained = try #require(try await lookup(scope, .asOf(start)))
        #expect(retained.snapshot.nodes.map(\.id) == [key])
        #expect(retained.snapshot.edges.isEmpty && retained.snapshot.proofs.isEmpty)
        #expect(try await lookup(scope, .asOf(start.addingTimeInterval(-1))) == nil)
        #expect(try await lookup(excluded, .asOf(start)) == nil)
        _ = try await store.trashMeeting(id: id, at: start.addingTimeInterval(1))
        try #require(try await updates.next() != nil)
        #expect(try await lookup(scope, .asOf(start)) == nil)
    }

    @Test func localNeighborhoodPropagatesResultCapAndDropsUnrankedProofs() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: start)
        for index in 1...150 {
            _ = try await store.createNote(title: "Leaf \(index)", body: "[[Plan]]", at: start)
        }
        let result = try await GraphStore(store: store).localNeighborhood(
            focusID: NoteGraph.noteKey(plan), depth: .one, excluding: [], scope: all, time: .during(nil))
        let local = try #require(result)
        #expect(local.ranking.resultsTruncated)
        #expect(!local.ranking.edgeVisitsTruncated && !local.ranking.inspectionsTruncated)
        #expect(local.snapshot.nodes.count == 150)
        #expect(local.snapshot.edges.count == 149)
        #expect(local.snapshot.proofs.count == 149)
        #expect(local.snapshot.connectedIDs(to: local.focusID).count == 149)
    }

    @Test func changeAfterReadingFinalPageRejectsTheSnapshot() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        let graph = GraphStore(store: store)
        _ = try await graph.load(scope: all, time: .asOf(start))
        let removedAt = start.addingTimeInterval(60)
        await #expect(throws: StoreError.conflict) {
            try await graph.load(scope: all, time: .during(nil)) {
                _ = try await store.trashNote(id: source, at: removedAt)
            }
        }
        try await waitForGraphState { !(await graph.hasResidentSnapshot) }
        #expect(try await graph.load(scope: all, time: .during(nil)).edges.isEmpty)
    }

    @Test func invalidationAndCancellationRejectInFlightSnapshots() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let graph = GraphStore(store: fixture.store)
        await #expect(throws: StoreError.conflict) {
            try await graph.load(scope: all, time: .during(nil)) { await graph.invalidate() }
        }
        let scope = all
        let cancelled = Task {
            try await graph.load(scope: scope, time: .during(nil)) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await graph.load(scope: scope, time: .during(nil)).nodes.isEmpty)
    }

    /// A dictation that starts during a long read stops it before the next page, and the read then finishes.
    @Test func aLongReadStopsBetweenPagesWhileSomeoneDictates() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        _ = try await store.createNote(title: "Links", body: String(repeating: "[[Plan]] ", count: 100), at: start)
        let pause = BuildPause()
        let pages = Mutex(0)
        let graph = GraphStore(store: store) {
            if pages.withLock({ count in
                count += 1
                return count
            }) == 2 {
                await pause.suspend()
            }
        }
        let scope = all
        let finished = Mutex(false)
        let read = Task {
            let snapshot = try await graph.load(scope: scope, time: .during(nil))
            finished.withLock { $0 = true }
            return snapshot
        }
        await pause.waitForArrival()
        try await Task.sleep(for: .milliseconds(50))
        #expect(pages.withLock { $0 } == 2 && !finished.withLock { $0 })
        await pause.release()
        #expect(try await read.value.proofs.count == 100)
    }

    @Test func identicalReadsShareABuildAndReuseTheResidentSnapshot() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let graph = GraphStore(store: fixture.store)
        let scope = all
        let pause = BuildPause()
        let (joins, join) = AsyncStream<Void>.makeStream()
        defer { join.finish() }
        let first = Task {
            try await graph.load(scope: scope, time: .during(nil)) { await pause.suspend() }
        }
        await pause.waitForArrival()
        let second = Task {
            try await graph.load(
                scope: scope, time: .during(nil),
                beforeValidation: {
                    Issue.record("A matching request started another build")
                    join.finish()
                },
                didJoin: { join.yield(()) })
        }
        var events = joins.makeAsyncIterator()
        let joined = await events.next() != nil
        first.cancel()
        await pause.release()
        #expect(joined)
        await #expect(throws: CancellationError.self) { try await first.value }
        let snapshot = try await second.value
        #expect(await graph.hasResidentSnapshot)
        let cached = try await graph.load(scope: scope, time: .during(nil)) {
            Issue.record("An unchanged resident request rebuilt")
        }
        #expect(cached.generation == snapshot.generation)
    }

    @Test func residentMatchingIncludesScopeAndTime() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let target = try await store.createNote(title: "Plan", body: "Outline", at: start)
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        let graph = GraphStore(store: store)
        #expect(try await graph.load(scope: all, time: .during(nil)).edges.count == 1)
        let limited = GraphEvidenceScope(notes: .only([target]), meetings: .all)
        #expect(try await graph.load(scope: limited, time: .during(nil)).edges.isEmpty)
        let before = GraphTimeFilter.asOf(start.addingTimeInterval(-1))
        let historical = try await graph.load(scope: limited, time: before)
        #expect(historical.time == before)
        #expect(historical.edges.isEmpty)
        #expect(try await graph.load(scope: all, time: .during(nil)).edges.count == 1)
    }

    @Test func trashAndCloseEvictTheResidentAndReopenStartsObservationAgain() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let source = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        let graph = GraphStore(store: store)
        let original = try await graph.load(scope: all, time: .during(nil))
        #expect(original.edges.count == 1)
        #expect(await graph.hasResidentSnapshot)

        _ = try await store.trashNote(id: source, at: start.addingTimeInterval(60))
        try await waitForGraphState { !(await graph.hasResidentSnapshot) }
        #expect(try await graph.load(scope: all, time: .during(nil)).edges.isEmpty)
        #expect(await graph.hasResidentSnapshot)

        await store.close()
        try await waitForGraphState { !(await graph.hasResidentSnapshot) }
        await #expect(throws: StoreError.notOpen) {
            try await graph.load(scope: all, time: .during(nil))
        }

        try await store.open()
        let reopened = try await graph.load(scope: all, time: .during(nil))
        #expect(reopened.generation != original.generation)
        #expect(reopened.edges.isEmpty)
        #expect(await graph.hasResidentSnapshot)
        _ = try await store.createNote(title: "Reopened", at: start)
        try await waitForGraphState { !(await graph.hasResidentSnapshot) }
    }

    @Test func lateCancelledBuildCannotRemoveTheReplacementFlight() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let graph = GraphStore(store: fixture.store)
        let scope = all
        let oldPause = BuildPause()
        let old = Task {
            try await graph.load(scope: scope, time: .during(nil)) { await oldPause.suspend() }
        }
        await oldPause.waitForArrival()
        await graph.invalidate()
        let newPause = BuildPause()
        let replacement = Task {
            try await graph.load(scope: scope, time: .during(nil)) { await newPause.suspend() }
        }
        await newPause.waitForArrival()
        await oldPause.release()
        await #expect(throws: StoreError.conflict) { try await old.value }

        let (joins, join) = AsyncStream<Void>.makeStream()
        defer { join.finish() }
        let existing = Task {
            try await graph.load(
                scope: scope, time: .during(nil),
                beforeValidation: {
                    Issue.record("Late completion removed the replacement flight")
                    join.finish()
                },
                didJoin: { join.yield(()) })
        }
        var events = joins.makeAsyncIterator()
        let joined = await events.next() != nil
        await newPause.release()
        #expect(joined)
        let snapshot = try await replacement.value
        #expect(try await existing.value.generation == snapshot.generation)
    }

    private func waitForGraphState(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if await predicate() { return }
            try Task.checkCancellation()
            await Task.yield()
        }
        try #require(await predicate(), "Graph observation did not advance")
    }

    private actor BuildPause {
        private var paused: CheckedContinuation<Void, Never>?
        private var arriving: CheckedContinuation<Void, Never>?

        func suspend() async {
            await withCheckedContinuation { continuation in
                paused = continuation
                arriving?.resume()
                arriving = nil
            }
        }

        func waitForArrival() async {
            if paused == nil {
                await withCheckedContinuation { arriving = $0 }
            }
        }

        func release() {
            paused?.resume()
            paused = nil
        }
    }
}
