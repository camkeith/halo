import Foundation
import HaloCore
import HaloUI
import Synchronization
import Testing

@testable import Halo
@testable import HaloData

/// The committed snapshot of a narrower date range, taken from the resident one, against a fresh exact projection
/// (add-graph-view O8). `GraphRangeNarrowingTests` in HaloData proves the rows; this suite proves everything the app
/// derives from them: membership, connections, proofs, degrees, hubs, activity and Strata bands.
@Suite(.timeLimit(.minutes(3))) @MainActor struct GraphRangeCommitParityTests {
    private let scope = GraphEvidenceScope(
        notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private static func day(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
    }

    private static func range(_ start: Date, _ end: Date) -> GraphTimeFilter {
        .during(DateInterval(start: start, end: end))
    }

    /// The clocks go forward on 8 March 2026, inside the corpus.
    private static let span = DateInterval(start: day(2, 20), end: day(4, 10))

    private final class Pages: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    /// SplitMix64: a fixed sequence for a seed.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// A snapshot by identity. Indices follow the order of the read and mean nothing outside one snapshot.
    private struct Picture: Equatable {
        struct Edge: Equatable {
            let source: String
            let target: String
            let layer: GraphNeighbor.Layer
            let predicate: GraphNeighbor.Predicate
            let status: GraphNeighbor.Status
            let firstProof: String?
            let proofs: Int?
        }
        struct Proof: Equatable {
            let id: String
            let edge: String
            let source: GraphEvidenceLocation.Source.Kind?
            let observedAt: Date
            let time: GraphEvidenceTime
            let taint: TaintLabel
        }
        struct Bucket: Equatable {
            let interval: DateInterval
            let notes: Int
            let meetings: Int
        }
        let time: GraphTimeFilter
        let nodes: [String: GraphNodeSummary]
        let edges: [String: Edge]
        let proofs: [Proof]
        let degrees: [String: Int]
        let incident: [String: Set<String>]
        let hubs: Set<String>
        let activity: [Bucket]
        let bands: [String: GraphLayout.Band]
        let rowY: [String: Double]

        @MainActor init(_ snapshot: GraphSnapshot, calendar: Calendar) async throws {
            time = snapshot.time
            nodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.id, $0) })
            edges = Dictionary(
                uniqueKeysWithValues: snapshot.edges.enumerated().map { slot, edge -> (String, Edge) in
                    let detail = snapshot.edgeDetail(at: slot)
                    return (
                        edge.id,
                        Edge(
                            source: snapshot.nodes[edge.source].id, target: snapshot.nodes[edge.target].id,
                            layer: edge.layer, predicate: edge.predicate, status: edge.status,
                            firstProof: detail?.proof.id, proofs: detail?.proofCount)
                    )
                })
            proofs = snapshot.proofs.map {
                Proof(
                    id: $0.id, edge: snapshot.edges[$0.edge].id, source: $0.source, observedAt: $0.observedAt,
                    time: $0.time, taint: $0.taint)
            }
            degrees = Dictionary(
                uniqueKeysWithValues: zip(snapshot.nodes.map(\.id), snapshot.acceptedDegrees).map { ($0, $1) })
            incident = Dictionary(
                uniqueKeysWithValues: snapshot.nodes.enumerated().map { slot, node in
                    (node.id, Set(snapshot.incidentEdges(at: slot).map { snapshot.edges[$0].id }))
                })
            hubs = snapshot.hubIDs
            activity = try await GraphActivityTimeline.build(snapshot: snapshot, calendar: calendar).buckets.map {
                Bucket(interval: $0.interval, notes: $0.notes, meetings: $0.meetings)
            }
            let scene = try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: calendar, presentationID: UUID(), hubIDs: snapshot.hubIDs)
            bands = scene.strata?.bands ?? [:]
            rowY = Dictionary(uniqueKeysWithValues: zip(scene.nodes.map(\.id), scene.positions.map(\.y)))
        }
    }

    @Test(arguments: [11, 12, 13] as [UInt64])
    func aNarrowerCommitEqualsAFreshRead(seed: UInt64) async throws {
        var dice = Dice(state: seed)
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        try await Self.seed(store, using: &dice)
        let pages = Pages()
        let reader = GraphStore(store: store, reusesRange: true, wait: { pages.add() })
        let whole = try await reader.load(scope: scope, time: .during(Self.span))
        #expect(whole.nodes.count > 8)
        #expect(Set(whole.edges.map(\.layer)) == [.authored, .mention, .owner])

        // Ends exactly on evidence, on local midnights around the clock change, and anywhere.
        var bounds = whole.proofs.flatMap { proof -> [Date] in
            switch proof.time {
            case .point(let point): [point]
            case .interval(let start, let end): [start, end].compactMap { $0 }
            }
        }
        bounds += [Self.day(3, 7), Self.day(3, 8), Self.day(3, 9), Self.span.start, Self.span.end]
        bounds += (0..<20).map { _ in Self.instant(using: &dice) }
        bounds = bounds.filter { Self.span.start <= $0 && $0 <= Self.span.end }

        let listed = await GraphSectionModel.sorted(whole.nodes, prior: [])
        var shapes = Set<Int>()
        for _ in 0..<12 {
            let ends = [bounds.randomElement(using: &dice)!, bounds.randomElement(using: &dice)!].sorted()
            let time = Self.range(ends[0], ends[1])
            let read = pages.value
            let reused = try await reader.load(scope: scope, time: time)
            let fresh = try await GraphStore(store: store, reusesRange: false).load(scope: scope, time: time)
            #expect(reused.generation == fresh.generation)
            let left = try await Picture(reused, calendar: Self.calendar)
            let right = try await Picture(fresh, calendar: Self.calendar)
            #expect(left == right)
            shapes.insert(reused.nodes.count)
            // The list keeps the order it had, which is the order a sort of the narrower range gives.
            let kept = await GraphSectionModel.sorted(reused.nodes, prior: listed)
            #expect(kept == (await GraphSectionModel.sorted(fresh.nodes, prior: [])))
            // The reader waits its turn while it filters, once for each 1,024 proofs, and never reads a page. A page
            // read would also have replaced the resident range, and the next narrowing would then fail to cover.
            #expect(pages.value - read <= whole.proofs.count / 1_024 + 1)
            #expect(await reader.residentTime == .during(Self.span))
        }
        #expect(shapes.count > 1)
        // An item the earlier list named otherwise is sorted again, not left where it was.
        let renamed = listed.reversed().map {
            GraphNodeSummary(id: $0.id, kind: $0.kind, title: "Old", taint: $0.taint)
        }
        #expect(await GraphSectionModel.sorted(whole.nodes, prior: renamed) == listed)
    }

    /// Degrees belong to the committed range, so a hub of three weeks is an ordinary note in the first few days.
    @Test func hubsAreMeasuredInTheNarrowerRange() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: Self.day(2, 25))
        for index in 0..<22 {
            let time = try #require(Self.calendar.date(byAdding: .day, value: index, to: Self.day(3, 1)))
            let id = try await store.createNote(title: "Entry \(index)", body: "[[Plan]]", at: time)
            // Each link holds for one day only.
            try await store.commitNote(
                id: id, title: "Entry \(index)", body: "Done", author: .owner, at: time.addingTimeInterval(3_600))
        }
        let reader = GraphStore(store: store, reusesRange: true)
        let month = try await reader.load(scope: scope, time: Self.range(Self.day(3, 1), Self.day(4, 1)))
        #expect(month.hubIDs == [NoteGraph.noteKey(plan)])
        let week = try await reader.load(scope: scope, time: Self.range(Self.day(3, 1), Self.day(3, 8)))
        #expect(week.nodes.count == 8)
        #expect(week.hubIDs.isEmpty)
        #expect(week.acceptedDegrees.max() == 7)
        #expect(await reader.residentTime == Self.range(Self.day(3, 1), Self.day(4, 1)))
    }

    /// Everything that is not a narrower finite range of the same scope reads the library again.
    @Test func otherChangesReadTheLibraryAgain() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: Self.day(3, 2))
        let journal = try await store.createNote(title: "Journal", body: "[[Plan]]", at: Self.day(3, 3))
        let loaded = Self.range(Self.day(3, 1), Self.day(3, 20))
        let inner = Self.range(Self.day(3, 2), Self.day(3, 10))
        let narrower = GraphEvidenceScope(notes: .only([plan, journal]), meetings: .all)
        let changes: [(GraphEvidenceScope, GraphTimeFilter)] = [
            (scope, Self.range(Self.day(2, 28), Self.day(3, 10))), (scope, Self.range(Self.day(3, 2), Self.day(3, 21))),
            (scope, .during(nil)), (scope, .asOf(Self.day(3, 5))), (narrower, inner),
        ]
        for (scope, time) in changes {
            let reader = GraphStore(store: store, reusesRange: true)
            _ = try await reader.load(scope: self.scope, time: loaded)
            let snapshot = try await reader.load(scope: scope, time: time)
            #expect(snapshot.time == time && snapshot.edges.count == 1)
            // Only a read of its own replaces the resident snapshot.
            #expect(await reader.residentTime == time)
        }
        for start in [GraphTimeFilter.during(nil), .asOf(Self.day(3, 5))] {
            let reader = GraphStore(store: store, reusesRange: true)
            _ = try await reader.load(scope: scope, time: start)
            _ = try await reader.load(scope: scope, time: inner)
            #expect(await reader.residentTime == inner)
        }
        // The kill switch restores a read for every change.
        let plain = GraphStore(store: store, reusesRange: false)
        _ = try await plain.load(scope: scope, time: loaded)
        _ = try await plain.load(scope: scope, time: inner)
        #expect(await plain.residentTime == inner)

        // A changed library is read again, and the narrowed copy goes with the snapshot it came from.
        let reader = GraphStore(store: store, reusesRange: true)
        _ = try await reader.load(scope: scope, time: loaded)
        #expect(try await reader.load(scope: scope, time: inner).edges.count == 1)
        _ = try await store.createNote(title: "Later", body: "[[Plan]]", at: Self.day(3, 4))
        try await waitUntil { await reader.hasResidentSnapshot == false }
        #expect(try await reader.load(scope: scope, time: inner).edges.count == 2)
    }

    /// Settling a layout saves positions, which moves the library's generation without touching evidence. The next
    /// date change must still be answered from memory.
    @Test func aSavedLayoutKeepsTheSnapshotReusable() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: Self.day(3, 2))
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: Self.day(3, 3))
        let reader = GraphStore(store: store, reusesRange: true)
        let model = GraphSectionModel(store: store, reader: reader)
        let loaded = Self.range(Self.day(3, 1), Self.day(3, 20))
        let request = GraphSectionModel.Request(
            query: "", tagPaths: [], includeNotes: true, includeMeetings: false, ownerIdentities: false,
            calendar: Self.calendar, time: loaded)
        func content(_ request: GraphSectionModel.Request) -> GraphSectionModel.Content? {
            guard case .ready(let result) = model.phase(for: request) else { return nil }
            return result
        }
        let reading = Task { await model.observe(request) }
        defer {
            reading.cancel()
            model.clear()
        }
        try await waitUntil { content(request) != nil }
        let initial = try #require(content(request))
        let scene = try await GraphCanvasScene.build(
            snapshot: initial.snapshot, calendar: Self.calendar, presentationID: initial.presentationID)
        model.remember(scene)
        model.saveSettled(scene) { true }
        try await waitUntil { await reader.residentGeneration != initial.snapshot.generation }
        let saved = try await store.vaultExportGeneration()
        try await waitUntil { await reader.residentGeneration == saved }

        reading.cancel()
        var next = request
        next.time = Self.range(Self.day(3, 2), Self.day(3, 10))
        let committing = Task { await model.observe(next) }
        defer { committing.cancel() }
        try await waitUntil { content(next) != nil }
        #expect(content(next)?.snapshot.edges.count == 1)
        #expect(await reader.residentTime == loaded)
        // The settled places carry over to the new range.
        #expect(model.previous != nil)
        #expect(model.strataPositions.count == 2)
    }

    /// A saved layout tells every reader which generation it wrote over. A reader that was not at that generation has
    /// other evidence, or none of this news, and must not call its snapshot current.
    @Test func aSnapshotOfAnotherGenerationIsNeverRelabelled() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let plan = try await store.createNote(title: "Plan", body: "Outline", at: Self.day(3, 2))
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: Self.day(3, 3))
        let reader = GraphStore(store: store, reusesRange: true)
        let first = try await reader.load(scope: scope, time: .during(nil)).generation
        func save(_ x: Double) async throws -> VaultExportGeneration {
            let presentation = store.graphPresentationFence.presentationID
            return try await store.checkpointGraphLayout(
                .strata, positions: [.init(id: NoteGraph.noteKey(plan), x: x, y: nil, pinned: false)],
                access: GraphLayoutAccess(
                    scope: scope, time: .during(nil), generation: store.vaultExportGeneration(),
                    presentationID: #require(presentation)))
        }
        // The reader misses the first save, so the second one says nothing about its snapshot.
        let second = try await save(1)
        let third = try await save(2)
        #expect(first != second && second != third)
        await reader.advance(from: second, to: third)
        #expect(await reader.residentGeneration == first)
        await reader.advance(from: first, to: third)
        #expect(await reader.residentGeneration == third)
    }

    @Test func theKillSwitchReadsTheSameKeyInEveryBuild() throws {
        let defaults = LibraryTestStore.defaults()
        #expect(GraphStore.reusesNarrowerRange(defaults))
        defaults.set(false, forKey: "HaloGraphFastRangeCommit")
        #expect(!GraphStore.reusesNarrowerRange(defaults))
        // As `-HaloGraphFastRangeCommit NO` arrives.
        defaults.set("NO", forKey: "HaloGraphFastRangeCommit")
        #expect(!GraphStore.reusesNarrowerRange(defaults))
        defaults.set("YES", forKey: "HaloGraphFastRangeCommit")
        #expect(GraphStore.reusesNarrowerRange(defaults))
    }

    private static func instant(using dice: inout Dice) -> Date {
        span.start.addingTimeInterval(Double(Int.random(in: 0..<Int(span.duration), using: &dice)))
    }

    private static func seed(_ store: LocalStore, using dice: inout Dice) async throws {
        await store.setNoteIndexer(NoteIndexAdapter())
        let opening = day(1, 5)
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: opening).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Northwind", at: opening)
            .identity
        _ = try await store.createWorksAt(
            person: jon, company: company,
            start: GraphRelationshipBound(instant: day(3, 8), zone: calendar.timeZone.identifier, precision: .day),
            at: opening)
        let titles = (0..<12).map { "Topic \($0)" }
        func body() -> String {
            var words = (0..<Int.random(in: 1...3, using: &dice)).map { _ in
                "[[\(titles.randomElement(using: &dice)!)]]"
            }
            if Bool.random(using: &dice) { words.append("Jon Rivera called") }
            return words.joined(separator: " and ")
        }
        var notes: [(id: String, at: Date)] = []
        for (title, time) in zip(titles, titles.map { _ in instant(using: &dice) }.sorted()) {
            notes.append((try await store.createNote(title: title, body: body(), at: time), time))
        }
        for _ in 0..<8 {
            let index = notes.indices.randomElement(using: &dice)!
            notes[index].at += Double(Int.random(in: 1...900_000, using: &dice))
            try await store.commitNote(
                id: notes[index].id, title: titles[index], body: body(), author: .owner, at: notes[index].at)
        }
        let meeting = try await store.createMeeting(
            createdAt: instant(using: &dice), title: "Call", sourceApp: nil, inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        try await store.setMeetingState(id: meeting, .processing)
        try await store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [.init(startMs: 500, endMs: 1_000, text: "Jon Rivera has the dates.")], engine: "fixture", ms: 1)
        try await store.markFinalDone(id: meeting)
        let adapter = GraphMentionAdapter(detect: { _ in [] })
        for _ in 0..<200 {
            let note = try await store.advanceGraphNoteWork(indexer: adapter, mayProceed: { true })
            let spoken = try await store.advanceGraphMeetingWork(indexer: adapter, mayProceed: { true })
            if note == .idle, spoken == .idle { return }
        }
        Issue.record("The names were not read")
    }
}
