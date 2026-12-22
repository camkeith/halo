import Foundation
import HaloCore
import Testing

@testable import HaloData

/// The fact the Graph's fast date change stands on (add-graph-view O8): between two finite During reads of the same
/// scope and generation, the narrower one is the wider one filtered by its bounds, row for row and in order. All time
/// and As of are different reads, which is why the app never narrows from or to them.
@Suite(.timeLimit(.minutes(3))) struct GraphRangeNarrowingTests {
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

    /// The clocks go forward on 8 March 2026, inside the corpus.
    private static let span = DateInterval(start: day(2, 20), end: day(4, 10))

    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func aNarrowerFiniteRangeIsTheWiderOneFiltered(seed: UInt64) async throws {
        var dice = SeededGenerator(seed: seed)
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        try await Self.seed(store, using: &dice)

        let whole = try await rows(store, .during(Self.span))
        #expect(whole.count > 20)
        #expect(Set(whole.map(\.layer)) == [.authored, .mention, .owner])
        #expect(Set(whole.compactMap(\.evidenceKind)) == [.note, .meeting, .owner])
        #expect(whole.contains { if case .point = $0.time { true } else { false } })
        // Bounds that fall exactly on evidence, on local midnights around the clock change, and anywhere.
        var bounds = whole.flatMap { row -> [Date] in
            switch row.time {
            case .point(let point): [point]
            case .interval(let start, let end): [start, end].compactMap { $0 }
            }
        }
        bounds += [Self.day(3, 7), Self.day(3, 8), Self.day(3, 9)]
        bounds += (0..<20).map { _ in Self.instant(using: &dice) }
        bounds = bounds.filter { Self.span.start <= $0 && $0 <= Self.span.end }

        var checked = 0
        for _ in 0..<30 {
            let ends = (0..<4).map { _ in bounds.randomElement(using: &dice)! }.sorted()
            let wide = GraphTimeFilter.during(DateInterval(start: ends[0], end: ends[3]))
            let narrow = GraphTimeFilter.during(DateInterval(start: ends[1], end: ends[2]))
            let fresh = try await rows(store, narrow)
            #expect(fresh == (try await rows(store, wide)).filter { narrow.includes($0.time) })
            #expect(fresh == whole.filter { narrow.includes($0.time) })
            checked += fresh.count
        }
        #expect(checked > 0)
    }

    /// A link written before its target existed cannot be proven inside a finite range, so All time shows more than
    /// its bounds would. Filtering an All time read would keep that link.
    @Test func allTimeAndAsOfAreNotFilteredReads() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let early = Self.day(3, 2)
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: early)
        _ = try await store.createNote(title: "Plan", body: "Outline", at: Self.day(3, 20))
        let all = try await rows(store, .during(nil))
        #expect(all.count == 1)
        let range = GraphTimeFilter.during(DateInterval(start: Self.day(3, 1), end: Self.day(3, 10)))
        #expect(all.filter { range.includes($0.time) }.count == 1)
        #expect(try await rows(store, range).isEmpty)
        // As of the first day the target did not exist yet, whatever the evidence's own interval says.
        let instant = GraphTimeFilter.asOf(early)
        #expect(all.filter { instant.includes($0.time) }.count == 1)
        #expect(try await rows(store, instant).isEmpty)
    }

    private func rows(_ store: LocalStore, _ time: GraphTimeFilter) async throws -> [GraphNeighbor] {
        var result: [GraphNeighbor] = []
        var cursor: GraphViewProjectionCursor?
        repeat {
            let page = try await store.graphViewProjection(scope: scope, time: time, after: cursor)
            result += page.rows
            cursor = page.next
        } while cursor != nil
        return result
    }

    private static func instant(using dice: inout SeededGenerator) -> Date {
        span.start.addingTimeInterval(Double(Int.random(in: 0..<Int(span.duration), using: &dice)))
    }

    /// Notes with revisions, renames, links to notes that do not exist yet and a trashed note, meetings with interval
    /// and point lines, names, and owner relationships with stated and ended validity.
    private static func seed(_ store: LocalStore, using dice: inout SeededGenerator) async throws {
        await store.setNoteIndexer(FakeNoteIndexer())
        let opening = day(1, 5)
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: opening).identity
        let cameron = try await store.createGraphIdentity(kind: .person, displayName: "Cameron Ortiz", at: opening)
            .identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Northwind", at: opening)
            .identity
        func bound(_ date: Date) -> GraphRelationshipBound {
            GraphRelationshipBound(instant: date, zone: calendar.timeZone.identifier, precision: .day)
        }
        _ = try await store.createWorksAt(person: jon, company: company, start: bound(day(3, 8)), at: opening)
        let ended = try await store.createWorksAt(
            person: cameron, company: company, start: bound(day(2, 10)), at: opening)
        _ = try await store.endWorksAt(
            id: ended.relationship.id, expectedRevision: ended.relationship.revision, person: cameron,
            company: company, end: bound(day(3, 9)), at: day(3, 9))

        let titles = (0..<12).map { "Topic \($0)" }
        func body() -> String {
            var words = (0..<Int.random(in: 1...3, using: &dice)).map { _ in
                "[[\(titles.randomElement(using: &dice)!)]]"
            }
            if Bool.random(using: &dice) { words.append("Jon Rivera") }
            if Bool.random(using: &dice) { words.append("Cameron Ortiz of Northwind") }
            return words.shuffled(using: &dice).joined(separator: " and ")
        }
        var notes: [(id: String, title: String, at: Date)] = []
        for (title, time) in zip(titles, titles.map { _ in instant(using: &dice) }.sorted()) {
            notes.append((try await store.createNote(title: title, body: body(), at: time), title, time))
        }
        for _ in 0..<10 {
            let index = notes.indices.randomElement(using: &dice)!
            let time = notes[index].at.addingTimeInterval(Double(Int.random(in: 1...900_000, using: &dice)))
            if Int.random(in: 0..<4, using: &dice) == 0 { notes[index].title += " revised" }
            notes[index].at = time
            try await store.commitNote(
                id: notes[index].id, title: notes[index].title, body: body(), author: .owner, at: time)
        }
        _ = try await store.trashNote(id: notes[Int.random(in: 0..<12, using: &dice)].id, at: day(4, 9))
        for index in 0..<3 {
            let meeting = try await startMeeting(store, at: instant(using: &dice), title: "Call \(index)")
            try await store.setMeetingState(id: meeting, .processing)
            try await store.replaceSegments(
                meetingID: meeting, track: .others,
                with: [
                    .init(startMs: 0, endMs: 4_000, text: "Jon Rivera has the dates."),
                    .init(startMs: 60_000, endMs: 60_000, text: "Cameron Ortiz agreed."),
                ], engine: "test", ms: 1)
            try await store.markFinalDone(id: meeting)
        }
        let indexer = GraphWordIndexer()
        for _ in 0..<400 {
            let note = try await store.advanceGraphNoteWork(indexer: indexer, mayProceed: { true })
            let meeting = try await store.advanceGraphMeetingWork(indexer: indexer, mayProceed: { true })
            if note == .idle, meeting == .idle { return }
        }
        Issue.record("The names were not read")
    }
}
