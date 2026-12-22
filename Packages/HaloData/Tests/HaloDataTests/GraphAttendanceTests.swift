import Foundation
import GRDB
import HaloCore
import Synchronization
import Testing

@testable import HaloData

/// A library with calendar consent and made-up calendar pages. Nothing here asks macOS for anything.
struct GraphCalendarFixture {
    static let work = CalendarGraphScope(sourceID: "A", calendarID: "1")
    static let home = CalendarGraphScope(sourceID: "B", calendarID: "1")

    let f: GraphNameFixture
    let grant: CalendarGraphGrant
    let scope = GraphEvidenceScope(
        notes: .all, meetings: .all, relationScopes: ["owner", "calendar"], ownerIdentities: true)
    var store: LocalStore { f.store }

    init() async throws {
        f = try await GraphNameFixture()
        grant = try await f.store.grantCalendarGraphAccess(
            scopes: [Self.work, Self.home], endingAt: f.start, calendar: .current)
    }

    func person(_ name: String) async throws -> GraphOwnerIdentity {
        try await store.createGraphIdentity(kind: .person, displayName: name, at: f.start).identity
    }

    /// An instant this many hours into the consent window.
    func hour(_ value: Double) -> Date { grant.interval.start.addingTimeInterval(value * 3_600) }

    /// One hour long. `original` is the hour the series first gave it, nil for an event that does not repeat.
    func event(
        _ item: String = "item", at start: Double, original: Double? = nil, title: String = "Planning",
        _ names: String...
    ) -> CalendarGraphOccurrence {
        CalendarGraphOccurrence(
            itemID: item, original: original.map(hour), title: title,
            interval: DateInterval(start: hour(start), duration: 3_600), timeZone: nil, inviteeNames: names)
    }

    /// Publishes a whole refresh without projecting it.
    func publish(_ events: [CalendarGraphOccurrence], home: [CalendarGraphOccurrence] = []) async throws {
        let refresh = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        for (scope, events) in [(Self.work, events), (Self.home, home)] {
            var start = grant.interval.start
            while start < grant.interval.end {
                let end = min(start.addingTimeInterval(31 * 86_400), grant.interval.end)
                let page = try await store.admitCalendarGraphPage(
                    refresh: refresh, scope: scope, interval: DateInterval(start: start, end: end))
                try await store.stageCalendarGraph(
                    events.filter { $0.interval.start >= start && $0.interval.start < end }, page: page,
                    refresh: refresh
                ) { true }
                start = end
            }
        }
        try await store.publishGraphSource(refresh) { true }
    }

    func settle() async throws {
        for _ in 0..<400 {
            if try await store.advanceGraphCalendarWork(mayProceed: { true }) == .idle { return }
        }
        Issue.record("the calendar pass did not settle")
    }

    func clean() async throws {
        while try await store.advanceGraphSourceCleanup(mayProceed: { true }) {}
    }

    func refresh(_ events: [CalendarGraphOccurrence], home: [CalendarGraphOccurrence] = []) async throws {
        try await publish(events, home: home)
        try await settle()
        try await clean()
    }

    /// Every invitation or recording of one node, newest first, however many events they belong to.
    func rows(
        _ node: String, _ time: GraphTimeFilter = .during(nil), scope: GraphEvidenceScope? = nil,
        only predicates: Set<GraphNeighbor.Predicate> = [.attended, .occurrenceOf]
    ) async throws -> [GraphNeighbor] {
        let query = GraphNeighborQuery(nodeID: node, scope: scope ?? self.scope, time: time, predicates: predicates)
        var page = try await store.graphTimeline(query)
        var rows = page.rows
        while let next = page.next {
            page = try await store.graphTimeline(query, after: next)
            rows += page.rows
        }
        return rows
    }

    /// A finished meeting recorded from this occurrence.
    func recording(_ item: String, original: Double?, scope: CalendarGraphScope = work) async throws -> String {
        let permit = try #require(try await store.meetingCalendarPermit())
        let proof = try #require(
            MeetingCalendarProof(permit: permit, scope: scope, itemID: item, original: original.map(hour)))
        let id = try await store.createMeeting(
            createdAt: hour(1), title: "Planning", sourceApp: nil, inPerson: false, language: nil,
            calendarSeriesKey: "series", occurrenceDate: nil, calendarProof: proof)
        try await store.setMeetingState(id: id, .processing)
        try await store.markFinalDone(id: id)
        return id
    }

    /// The identifiers of everything written, to tell a renewed row from a new one.
    func written() async throws -> [String] {
        try await store.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT 'member '||id FROM graph_membership WHERE kind='calendar'
                    UNION ALL SELECT 'edge '||id||' '||src_key||' '||dst_key FROM edge WHERE scope_key='calendar'
                    UNION ALL SELECT 'proof '||id FROM edge_evidence WHERE episode_kind='calendar'
                    UNION ALL SELECT 'series '||id||' '||entity_id FROM graph_event_series
                    UNION ALL SELECT 'event '||id FROM entity WHERE kind='event' ORDER BY 1
                    """)
        }
    }

    func sound() async throws -> Bool {
        try await store.read { db in try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty }
    }

    @discardableResult func pin(_ node: String) async throws -> String {
        try await store.setGraphPin(
            .web, position: GraphLayoutPosition(id: node, x: 4, y: 5, pinned: true), access: access(), at: f.start
        ).changeSetID
    }

    func pinned(_ node: String) async throws -> Bool {
        try await store.graphLayout(.web, ids: [node], access: access()).first?.pinned == true
    }

    private func access() async throws -> GraphLayoutAccess {
        GraphLayoutAccess(
            scope: scope, time: .during(nil), generation: try await store.vaultExportGeneration(),
            presentationID: try #require(await store.graphPresentationFence.presentationID))
    }
}

/// Who was invited to what (add-knowledge-graph D3, O6). An invitation links a person only by a name the owner
/// already confirmed, and is never shown as presence.
@Suite struct GraphAttendanceTests {
    @Test func onlyAConfirmedNameLinksAnInvitation() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let cameron = try await c.person("Cameron Park")
        _ = try await c.store.confirmGraphAlias("Cam", for: cameron, at: c.f.start)
        // Two people share this one, and a company is not a guest.
        for _ in 0..<2 { _ = try await c.person("Jon Hale") }
        let oak = try await c.store.createGraphIdentity(kind: .company, displayName: "Oak", at: c.f.start).identity
        // A first name alone is not a confirmed name.
        let lone = try await c.person("Robin")
        try await c.refresh([
            c.event("a", at: 10, "jon  reed", "Jon", "Cam", "Jon Hale", "Oak", "Robin", "Somebody Else"),
            c.event("b", at: 20, "JON REED", "cam", "Jon Reed"),
        ])
        #expect(try await c.rows(jon.id).count == 2)
        #expect(try await c.rows(cameron.id).count == 1)
        for other in [oak, lone] { #expect(try await c.rows(other.id).isEmpty) }
        let edges = try await c.store.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT src_key FROM edge WHERE type='ATTENDED'")
        }
        #expect(Set(edges) == [jon.id, cameron.id])
        #expect(try await c.sound())
    }

    /// People often title an event with a guest's name. That is no record of the person, so the name is still offered.
    @Test func anEventTitledWithANameDoesNotHideTheName() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        _ = try await c.f.meeting("Jon Reed will send it.")
        try await c.f.index(GraphWordIndexer(detects: [("Jon Reed", .person)]))
        let offered = try await c.store.graphNameSuggestions(scope: c.f.scope).map(\.name)
        #expect(offered.contains("Jon Reed"))
        try await c.refresh([c.event(at: 10, title: "Jon Reed", "Jon Reed")])
        let events = try await c.store.read { db in
            try String.fetchAll(db, sql: "SELECT display_name FROM entity WHERE kind='event'")
        }
        #expect(events == ["Jon Reed"])
        let suggestions = try await c.store.graphNameSuggestions(scope: c.f.scope)
        #expect(suggestions.map(\.name) == offered)
        let jon = try #require(suggestions.first { $0.name == "Jon Reed" })
        let added = try await c.store.addGraphNameSuggestion(jon, as: .person, at: c.f.start)
        #expect(added.identity.displayName == "Jon Reed" && added.identity.kind == .person)
        try await c.settle()
        #expect(try await c.rows(added.identity.id).map(\.attendance) == [.invited])
    }

    /// The contract for whoever draws it: the basis comes with the row, and calendar evidence cannot claim presence.
    @Test func anInvitationNeverReadsAsPresence() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        try await c.refresh([c.event(at: 10, "Jon Reed")])
        func check() async throws {
            let event = try #require(try await c.rows(jon.id).first)
            #expect(event.attendance == .invited)
            #expect(event.predicate == .attended && event.evidenceKind == .calendar && event.taint == .mixed)
            #expect(event.target.kind == .event && event.target.title == "Planning")
            let neighbor = try await c.store.graphNeighbors(
                .init(nodeID: jon.id, scope: c.scope, time: .during(nil), predicates: [.attended]))
            #expect(neighbor.neighbors.map(\.attendance) == [.invited])
            let view = try await c.store.graphViewProjection(scope: c.scope, time: .during(nil))
            #expect(view.rows.filter { $0.predicate == .attended }.map(\.attendance) == [.invited])
            // There are no words to open.
            #expect(
                try await c.store.graphCitedSource(
                    id: event.evidenceID, scope: c.scope, time: .during(nil),
                    generation: c.store.vaultExportGeneration()) == nil)
        }
        try await check()
        try await c.store.withWrite { db in try db.execute(sql: "UPDATE edge SET basis='present' WHERE type='ATTENDED'")
        }
        try await check()
        // The table refuses an attendance that does not say what it rests on, and a basis on anything else.
        for change in [
            "UPDATE edge SET basis=NULL WHERE type='ATTENDED'", "UPDATE edge SET basis='maybe' WHERE type='ATTENDED'",
            "UPDATE edge SET type='WORKS_AT' WHERE type='ATTENDED'",
        ] {
            await #expect(throws: DatabaseError.self, "\(change)") {
                try await c.store.withWrite { db in try db.execute(sql: change) }
            }
        }
        // Other relations have no basis.
        let company = try await c.store.createGraphIdentity(kind: .company, displayName: "Oak", at: c.f.start).identity
        _ = try await c.store.createWorksAt(
            person: jon, company: company,
            start: GraphRelationshipBound(instant: c.f.start, zone: "UTC", precision: .instant), at: c.f.start)
        #expect(try await c.rows(jon.id, only: [.worksAt]).map(\.attendance) == [nil])
    }

    @Test func nothingReadsTheCalendarWithoutAskingForIt() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        try await c.refresh([c.event(at: 10, "Jon Reed")])
        let event = try #require(try await c.rows(jon.id).first)
        #expect(try await c.store.graphNode(id: event.target.id, scope: c.scope, time: .during(nil)) == event.target)
        for scope in [
            c.f.scope, GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["calendar"]),
        ] {
            #expect(try await c.rows(jon.id, scope: scope).isEmpty)
            #expect(try await c.store.graphEvidence(id: event.evidenceID, scope: scope, time: .during(nil)) == nil)
            let view = try await c.store.graphViewProjection(scope: scope, time: .during(nil))
            #expect(!view.rows.contains { $0.predicate == .attended })
        }
        #expect(try await c.store.graphNode(id: event.target.id, scope: c.f.scope, time: .during(nil)) == nil)
    }

    @Test func namesTheOwnerChangesLaterAreReadAgain() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        try await c.refresh([c.event(at: 10, "Jon Reed", "Coach")])
        // Nobody is known yet, and a page the calendar holds is not a person.
        #expect(try await c.written().allSatisfy { !$0.hasPrefix("edge") })
        let jon = try await c.person("Jon Reed")
        try await c.settle()
        #expect(try await c.rows(jon.id).count == 1)
        let cameron = try await c.person("Cameron Park")
        let alias = try await c.store.confirmGraphAlias("Coach", for: cameron, at: c.f.start)
        try await c.settle()
        #expect(try await c.rows(cameron.id).count == 1)
        // A name taken back links nothing at once, and links again when it returns.
        let back = try await c.store.undoChangeSet(id: alias.revision, at: c.f.start)
        #expect(try await c.rows(cameron.id).isEmpty)
        _ = try await c.store.undoChangeSet(id: #require(back.recordedChangeSetID), at: c.f.start)
        #expect(try await c.rows(cameron.id).count == 1)
        try await c.settle()
        #expect(try await c.rows(cameron.id).count == 1)
        // A merged person's invitations go with the name, and come back with it.
        let merged = try await c.store.mergeGraphIdentity(jon, into: cameron, at: c.f.start)
        try await c.settle()
        #expect(try await c.rows(cameron.id).count == 1)
        #expect(try await c.rows(jon.id).isEmpty)
        _ = try await c.store.undoChangeSet(id: merged, at: c.f.start)
        try await c.settle()
        #expect(try await c.rows(jon.id).count == 1)
        #expect(try await c.sound())
    }

    @Test func aRecordingBelongsToItsOwnOccurrence() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let first = try await c.recording("standup", original: 10)
        let elsewhere = try await c.recording("standup", original: 10, scope: GraphCalendarFixture.home)
        let unlisted = try await c.recording("standup", original: 99)
        let events = [
            c.event("standup", at: 10, original: 10, "Jon Reed"), c.event("standup", at: 34, original: 34, "Jon Reed"),
        ]
        try await c.refresh(events)
        let event = try #require(try await c.rows(jon.id).first?.target.id)
        func recorded() async throws -> [String] {
            try await c.rows(event, only: [.occurrenceOf]).map(\.source.id)
        }
        #expect(try await recorded() == ["meeting:\(first)"])
        let row = try #require(try await c.rows(event, only: [.occurrenceOf]).first)
        #expect(row.time == .interval(start: c.hour(10), end: c.hour(11)) && row.attendance == nil)
        for other in [elsewhere, unlisted] { #expect(try await c.rows("meeting:\(other)").isEmpty) }
        // A meeting outside the asked scope is not shown through its event.
        let narrow = GraphEvidenceScope(
            notes: .all, meetings: .only([elsewhere]), relationScopes: ["calendar"], ownerIdentities: true)
        #expect(try await c.rows(event, scope: narrow, only: [.occurrenceOf]).isEmpty)

        // Two recordings of one occurrence: neither is the recording, from the moment the second finishes.
        let second = try await c.recording("standup", original: 10)
        #expect(try await recorded().isEmpty)
        try await c.settle()
        #expect(try await recorded().isEmpty)
        _ = try await c.store.trashMeeting(id: second, at: c.f.start)
        try await c.settle()
        #expect(try await recorded() == ["meeting:\(first)"])
        _ = try await c.store.restoreMeeting(id: second, at: c.f.start)
        #expect(try await recorded().isEmpty)

        // Deleting the meeting leaves the event and its invitations.
        try await c.store.deleteMeetingNow(id: second)
        try await c.settle()
        #expect(try await recorded() == ["meeting:\(first)"])
        try await c.store.deleteMeetingNow(id: first)
        #expect(try await recorded().isEmpty)
        #expect(try await c.rows(jon.id).count == 2)
        let left = try await c.store.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM edge WHERE type='OCCURRENCE_OF'")
        }
        #expect(left == 0)
        #expect(try await c.sound())
    }

    @Test(arguments: [false, true]) func withdrawingTheCalendarTakesEverythingItGave(forget: Bool) async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        let meeting = try await c.recording("board", original: nil)
        let note = try await c.store.createNote(title: "Plan", body: "Jon Reed called.", at: c.f.start)
        try await c.f.index()
        try await c.refresh([c.event("board", at: 10, title: "Quillfeather review", "Jon Reed", "Pat Zebrawood")])
        #expect(try await c.rows(jon.id).count == 1)
        #expect(try await c.f.leftover("Quillfeather") != nil)
        if forget {
            _ = try await c.store.revokeCalendarGraphAccess(revision: c.grant.revision)
        } else {
            try await c.store.quarantineCalendarGraph(revision: c.grant.revision)
            // Hidden before a single row is removed.
            #expect(try await !c.written().isEmpty)
        }
        #expect(try await c.rows(jon.id).isEmpty)
        #expect(try await c.rows("meeting:\(meeting)").isEmpty)
        #expect(try await c.store.advanceGraphCalendarWork { true } == .idle)
        try await c.clean()
        #expect(try await c.written().isEmpty)
        for token in ["Quillfeather", "Zebrawood"] {
            #expect(try await c.f.leftover(token) == nil)
            #expect(!contains(Data(token.utf8), in: try await decryptedPages(c.store)))
        }
        // What does not rest on the calendar stays.
        #expect(try await c.store.meeting(id: meeting)?.title == "Planning")
        #expect(try await c.store.ownerGraphIdentity(id: jon.id) == jon)
        #expect(try await c.f.linked(to: jon.id) == [NoteGraph.noteKey(note)])
        #expect(try await c.sound())
        guard !forget else { return }
        // Consent is still there, so the next refresh brings it back.
        try await c.refresh([c.event("board", at: 10, "Jon Reed")])
        #expect(try await c.rows(jon.id).count == 1)
        #expect(try await c.rows("meeting:\(meeting)").count == 1)
    }

    /// A page read before the calendar was withdrawn or replaced must not land after it.
    @Test func aLatePageCannotPublish() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let jon = try await c.person("Jon Reed")
        try await c.publish([c.event(at: 10, "Jon Reed")])
        // Every admission check is a place where the pass can be stopped. None may leave half an occurrence.
        for stop in 1...12 {
            let calls = Counter()
            do {
                _ = try await c.store.advanceGraphCalendarWork { calls.next() < stop }
            } catch is CancellationError {}
            #expect(try await c.sound())
        }
        try await c.settle()
        #expect(try await c.rows(jon.id).count == 1)
        try await c.publish([c.event(at: 20, original: nil, "Jon Reed")])
        // The old refresh is not active, so it is not readable while the new one waits to be projected.
        #expect(try await c.rows(jon.id).isEmpty)
        _ = try await c.store.revokeCalendarGraphAccess(revision: c.grant.revision)
        try await c.settle()
        #expect(try await c.written().isEmpty)
    }
}

/// Counts admission checks from any thread.
final class Counter: Sendable {
    private let value = Mutex(0)
    func next() -> Int {
        value.withLock { value in
            defer { value += 1 }
            return value
        }
    }
}
