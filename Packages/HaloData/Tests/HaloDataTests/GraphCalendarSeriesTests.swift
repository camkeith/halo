import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// One Event per series, one ATTENDED relation per person and series, and evidence per occurrence
/// (add-knowledge-graph D3, O6). A refresh renews what the calendar still lists and touches nothing else.
@Suite struct GraphCalendarSeriesTests {
    private func proofs(_ c: GraphCalendarFixture) async throws -> [String] {
        try await c.written().filter { $0.hasPrefix("proof") }
    }

    @Test func occurrencesShareOneEventAndOneRelation() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let cameron = try await c.person("Cameron Park")
        try await c.refresh([
            c.event("standup", at: 10, original: 10, "Jon Reed", "Cameron Park"),
            c.event("standup", at: 34, original: 34, "Jon Reed"),
            c.event("standup", at: 58, original: 58, "Jon Reed", "Cameron Park"),
            c.event("once", at: 34, title: "Offsite", "Jon Reed"),
        ])
        let rows = try await c.rows(jon.id)
        let standup = rows.filter { $0.target.title == "Planning" }
        #expect(Set(standup.map(\.target.id)).count == 1 && Set(standup.map(\.id)).count == 1)
        #expect(standup.map(\.observedAt) == [c.hour(58), c.hour(34), c.hour(10)])
        #expect(rows.filter { $0.target.title == "Offsite" }.count == 1)
        // Cameron was not on the one in the middle.
        #expect(try await c.rows(cameron.id).map(\.observedAt) == [c.hour(58), c.hour(10)])
        #expect(try await c.rows(cameron.id).first?.id != standup.first?.id)
        // The time between two occurrences is not attendance.
        for (hour, count) in [(9.9, 0), (10.0, 1), (10.99, 1), (11.0, 0), (22.0, 0), (34.5, 2), (59.0, 0)] {
            let range = DateInterval(start: c.hour(hour), duration: 1)
            #expect(try await c.rows(jon.id, .during(range)).count == count, "\(hour)")
        }
        let events = try await c.written().filter { $0.hasPrefix("event") }
        #expect(events.count == 2)
    }

    @Test func aMovedOccurrenceKeepsItsPlaceInTheSeries() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let first = [
            c.event("standup", at: 10, original: 10, "Jon Reed"), c.event("standup", at: 34, original: 34, "Jon Reed"),
        ]
        try await c.refresh(first)
        let before = try await c.written()
        let old = try #require(try await c.rows(jon.id).first)
        let pin = try await c.pin(jon.id)
        try await c.pin(old.target.id)
        // Moved past the next one, and renamed.
        try await c.refresh([
            c.event("standup", at: 40, original: 10, title: "Standup", "Jon Reed"),
            c.event("standup", at: 34, original: 34, "Jon Reed"),
        ])
        #expect(try await c.written() == before)
        let rows = try await c.rows(jon.id)
        #expect(rows.map(\.observedAt) == [c.hour(40), c.hour(34)])
        #expect(rows.allSatisfy { $0.target.title == "Standup" && $0.target.id == old.target.id })
        #expect(rows.first?.time == .interval(start: c.hour(40), end: c.hour(41)))
        guard
            case .calendar(_, let original) = try #require(
                try await c.store.graphEvidence(id: rows[0].evidenceID, scope: c.scope, time: .during(nil))
            ).source
        else {
            Issue.record("a calendar occurrence")
            return
        }
        #expect(original == c.hour(10))
        for node in [jon.id, old.target.id] { #expect(try await c.pinned(node)) }
        #expect(try await c.store.undoChangeSet(id: pin, at: c.f.start).state == .undone)
    }

    @Test func theSameItemInAnotherCalendarIsAnotherEvent() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        try await c.refresh(
            [c.event("standup", at: 10, original: 10, "Jon Reed"), c.event("other", at: 60, "Jon Reed")],
            home: [c.event("standup", at: 10, original: 10, "Jon Reed")])
        let rows = try await c.rows(jon.id)
        #expect(rows.count == 3 && Set(rows.map(\.target.id)).count == 3)
        #expect(Set(rows.map(\.target.title)) == ["Planning"])
    }

    /// The same calendar read again changes nothing the owner could see move, and leaves nothing of the old refresh.
    @Test func anUnchangedRefreshKeepsEveryRow() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        // More than one page of occurrences, some with a fraction the store has to keep exactly.
        let events = (0..<21).map { index in
            let hour = 10 + Double(index) * 24 + 1.0 / 7
            return c.event("standup", at: hour, original: hour, "Jon Reed")
        }
        let meeting = try await c.recording("standup", original: 10 + 1.0 / 7)
        try await c.refresh(events)
        let before = try await c.written()
        #expect(try await c.rows(jon.id).count == 21)
        #expect(try await c.rows("meeting:\(meeting)").count == 1)
        for _ in 0..<2 {
            try await c.refresh(events.reversed())
            #expect(try await c.written() == before)
            #expect(try await c.rows(jon.id).count == 21)
            #expect(try await c.rows("meeting:\(meeting)").count == 1)
        }
        let generations = try await c.store.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT revision FROM graph_membership WHERE kind='calendar'")
        }
        #expect(generations.count == 1)
    }

    /// An invitation that left the calendar goes. The person keeps the relation, and the owner's pin, while another
    /// occurrence supports it.
    @Test func whatTheCalendarNoLongerListsGoesAlone() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let cameron = try await c.person("Cameron Park")
        let kept = c.event("standup", at: 34, original: 34, "Jon Reed")
        try await c.refresh([
            c.event("standup", at: 10, original: 10, "Jon Reed"),
            c.event("standup", at: 34, original: 34, "Jon Reed", "Cameron Park"),
            c.event("once", at: 60, title: "Quillfeather", "Cameron Park"),
        ])
        for person in [jon, cameron] { try await c.pin(person.id) }
        #expect(try await proofs(c).count == 4)
        try await c.refresh([kept])
        #expect(try await c.rows(jon.id).map(\.observedAt) == [c.hour(34)])
        #expect(try await c.rows(cameron.id).isEmpty)
        #expect(try await proofs(c).count == 1)
        for person in [jon, cameron] { #expect(try await c.pinned(person.id)) }
        #expect(try await c.f.leftover("Quillfeather") == nil)
        #expect(try await c.sound())
        try await c.refresh([])
        #expect(try await c.written().isEmpty)
    }

    /// What is stored from the calendar, days included, and how many occurrences and refreshes are.
    private func stored(_ c: GraphCalendarFixture) async throws -> [String] {
        try await c.store.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT 'event '||display_name FROM entity WHERE kind='event'
                    UNION ALL SELECT 'invited '||substr(observed_at,1,10) FROM edge_evidence WHERE episode_kind='calendar'
                    UNION ALL SELECT DISTINCT 'day '||day FROM activity_day WHERE source_kind='calendar'
                    UNION ALL SELECT 'read '||title FROM calendar_graph_occurrence
                    UNION ALL SELECT 'refreshes '||count(DISTINCT revision) FROM graph_membership WHERE kind='calendar'
                    ORDER BY 1
                    """)
        }
    }

    /// What the App does after Refresh. The background pass, which waits for power and an idle Mac, never runs here.
    @Test(arguments: ["gone", "renamed", "uninvited", "moved"])
    func aRefreshErasesWhatItReplacedWithoutTheBackgroundPass(_ way: String) async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let kept = c.event("kept", at: 10, "Jon Reed")
        try await c.refresh([kept, c.event("once", at: 60, title: "Quillfeather", "Jon Reed")])
        while try await c.store.advanceGraphActivityWork(mayProceed: { true }) != .idle {}
        let event = try #require(try await c.rows(jon.id).first { $0.target.title == "Quillfeather" }).target.id
        for node in [jon.id, event] { try await c.pin(node) }
        func day(_ hour: Double) -> String { String(StoreTime.string(from: c.hour(hour)).prefix(10)) }
        let first = ["event Planning", "invited \(day(10))", "day \(day(10))", "read Planning", "refreshes 1"]
        #expect(
            try await stored(c)
                == (first + ["event Quillfeather", "invited \(day(60))", "day \(day(60))", "read Quillfeather"])
                .sorted())

        let left: [String]
        switch way {
        case "gone":
            try await c.publish([kept])
            left = []
        case "renamed":
            try await c.publish([kept, c.event("once", at: 60, title: "Offsite", "Jon Reed")])
            left = ["event Offsite", "invited \(day(60))", "day \(day(60))", "read Offsite"]
        case "uninvited":
            try await c.publish([kept, c.event("once", at: 60, title: "Quillfeather", "Somebody Else")])
            left = ["event Quillfeather", "read Quillfeather"]
        default:
            // The new day is counted by the background pass. The old one is gone.
            try await c.publish([kept, c.event("once", at: 160, title: "Quillfeather", "Jon Reed")])
            left = ["event Quillfeather", "invited \(day(160))", "read Quillfeather"]
        }
        try await c.clean()
        #expect(try await stored(c) == (first + left).sorted())
        #expect(try await c.pinned(jon.id))
        #expect(try await c.pinned(event) == (way != "gone"))
        #expect(try await c.sound())
    }

    /// The library closes before the replaced refresh is gone. The next open finishes it, however far it came.
    @Test(arguments: [0, 1, 3, 5]) func aReplacedRefreshIsErasedAfterReopening(steps: Int) async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        _ = try await c.person("Jon Reed")
        try await c.refresh([c.event("once", at: 60, title: "Quillfeather", "Jon Reed")])
        try await c.publish([])
        for _ in 0..<steps { #expect(try await c.store.advanceGraphSourceCleanup(mayProceed: { true })) }
        await c.store.close()
        let again = c.f.files.store()
        try await again.open()
        while try await again.advanceGraphSourceCleanup(mayProceed: { true }) {}
        #expect(try await textHit(again, token: "Quillfeather") == nil)
        let rows = try await again.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_membership WHERE kind='calendar'")
        }
        #expect(rows == 0)
        await again.close()
    }

    /// Halo lost the calendar, and a new refresh arrives while the old rows are still being erased. What it renews is
    /// counted again, and Forget part way through leaves no day either.
    @Test func daysAreRightWhenARefreshOvertakesAnErasure() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        // More memberships than one batch erases.
        let events = (0..<40).map { c.event("e\($0)", at: 10 + Double($0) * 24, "Jon Reed") }
        func days() async throws -> Int {
            while try await c.store.advanceGraphActivityWork(mayProceed: { true }) != .idle {}
            return try await c.store.read { db in
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM activity_day WHERE node_key=? AND source_kind='calendar'",
                    arguments: [jon.id]) ?? -1
            }
        }
        try await c.refresh(events)
        #expect(try await days() == 40)
        try await c.store.quarantineCalendarGraph(revision: c.grant.revision)
        #expect(try await c.store.advanceGraphSourceCleanup(mayProceed: { true }))
        // The new refresh lists only what is not erased yet, so it renews and adds nothing.
        let left = try await c.store.read { db in
            try String.fetchSet(db, sql: "SELECT item_id FROM graph_event_series")
        }
        #expect(!left.isEmpty && left.count < 40)
        try await c.refresh(events.filter { left.contains($0.itemID) })
        #expect(try await c.rows(jon.id).count == left.count)
        #expect(try await days() == left.count)
        #expect(try await c.store.revokeCalendarGraphAccess(revision: c.grant.revision))
        #expect(try await days() == 0)
        #expect(try await c.sound())
    }

    /// No screen draws a stored invitation (the Graph draws them from the refresh itself), so losing the last one moves
    /// nobody the owner pinned, whichever way it goes, and the pin keeps its Undo. A pin on the event goes with the event.
    @Test(arguments: ["refresh", "uninvited", "quarantine", "forget"])
    func losingTheLastInvitationKeepsThePin(_ way: String) async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let meeting = try await c.recording("once", original: nil)
        try await c.refresh([c.event("once", at: 60, "Jon Reed")])
        while try await c.store.advanceGraphActivityWork(mayProceed: { true }) != .idle {}
        let event = try #require(try await c.rows(jon.id).first).target.id
        #expect(try await c.rows("meeting:\(meeting)").count == 1)
        let pins = [try await c.pin(jon.id), try await c.pin("meeting:\(meeting)")]
        let eventPin = try await c.pin(event)

        switch way {
        case "refresh": try await c.refresh([])
        case "uninvited": try await c.refresh([c.event("once", at: 60, "Somebody Else")])
        case "quarantine":
            try await c.store.quarantineCalendarGraph(revision: c.grant.revision)
            try await c.clean()
        default: #expect(try await c.store.revokeCalendarGraphAccess(revision: c.grant.revision))
        }
        while try await c.store.advanceGraphActivityWork(mayProceed: { true }) != .idle {}

        let left = try await c.store.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT 'invitation' FROM edge WHERE type='ATTENDED'
                    UNION ALL SELECT 'day' FROM activity_day WHERE node_key=? AND source_kind='calendar'
                    """, arguments: [jon.id])
        }
        #expect(left.isEmpty)
        for node in [jon.id, "meeting:\(meeting)"] { #expect(try await c.pinned(node), "\(node)") }
        // The event stays while the calendar still lists it.
        let states = try await c.store.read { db in
            try ([eventPin] + pins).map {
                try String.fetchOne(db, sql: "SELECT undo_state FROM change_set WHERE id=?", arguments: [$0])
            }
        }
        #expect(states == [way == "uninvited" ? "available" : "tombstone", "available", "available"])
        #expect(try await c.store.undoChangeSet(id: pins[0], at: c.f.start).keptFields.isEmpty)
        #expect(try await !c.pinned(jon.id))
        #expect(try await c.sound())
    }

    /// Any sequence of refreshes and name changes ends where one clean projection of the last calendar would.
    @Test func randomRefreshesEndWhereTheLastOneSays() async throws {
        var random = SeededGenerator(seed: 1_847)
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        var people: [String: String] = [:]
        for name in ["Jon Reed", "Cameron Park"] { people[name] = try await c.person(name).id }
        let names = ["Jon Reed", "Cameron Park", "Jon Hale", "Cameron Lee", "Somebody Else"]
        for round in 0..<14 {
            // One of the names becomes known half way through.
            if round == 6 { people["Jon Hale"] = try await c.person("Jon Hale").id }
            var events: [CalendarGraphOccurrence] = []
            for item in 0..<3 {
                for occurrence in 0..<3 where Bool.random(using: &random) {
                    let original = Double(item * 100 + occurrence * 24)
                    let moved = original + Double(Int.random(in: 0...3, using: &random))
                    let invited = names.shuffled(using: &random).prefix(Int.random(in: 1...4, using: &random))
                    events.append(
                        CalendarGraphOccurrence(
                            itemID: "item\(item)", original: c.hour(original), title: "Event \(item)",
                            interval: DateInterval(start: c.hour(moved), duration: 600), timeZone: nil,
                            inviteeNames: Array(invited)))
                }
            }
            try await c.publish(events)
            // Interrupt some of them part way and publish the next one over it.
            if round % 3 == 1 {
                for _ in 0..<Int.random(in: 0...3, using: &random) {
                    _ = try await c.store.advanceGraphCalendarWork { true }
                }
                continue
            }
            try await c.settle()
            if Bool.random(using: &random) { try await c.clean() }
            for (name, id) in people {
                let expected = events.filter { $0.inviteeNames.contains(name) }
                    .map { "\($0.title) \($0.interval.start.timeIntervalSinceReferenceDate)" }
                let found = try await c.rows(id).map {
                    "\($0.target.title) \($0.observedAt.timeIntervalSinceReferenceDate)"
                }
                #expect(found.sorted() == expected.sorted(), "round \(round)")
                #expect(Set(try await c.rows(id).map(\.evidenceID)).count == expected.count)
            }
            #expect(try await c.sound())
        }
    }
}
