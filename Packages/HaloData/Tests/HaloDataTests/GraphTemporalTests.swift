import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Time semantics for graph evidence (add-knowledge-graph D5): half-open windows, instantaneous observations as
/// points, one passage in two retained versions, a day-precision bound across a daylight saving change, and the gap
/// between two occurrences, which is never attendance.
@Suite struct GraphTemporalTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(
        notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)

    private func proofs(_ store: LocalStore, of node: String, at time: GraphTimeFilter) async throws -> [String] {
        let query = GraphNeighborQuery(nodeID: node, scope: scope, time: time, includeMentions: true)
        return try await store.graphTimeline(query).rows.map(\.evidenceID).sorted()
    }

    /// Publishes the one name in the meeting's next final block and returns its evidence ID.
    @discardableResult private func mention(
        _ store: LocalStore, meeting: String, person: GraphOwnerIdentity, name: String, afterBlock: String = ""
    ) async throws -> String {
        let snapshot = try #require(
            try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: afterBlock))
        let text = snapshot.text as NSString
        let found = text.range(of: name)
        #expect(found.location != NSNotFound)
        try await store.publishGraphMeetingMentions(
            snapshot, matches: [.init(personID: person.id, range: found.location..<(found.location + found.length))])
        return snapshot.blockID
    }

    @Test func anInstantaneousObservationIsAPointInsideAHalfOpenWindow() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let meeting = try await startMeeting(store, at: start, title: "Standup")
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 500, endMs: 500, text: "Jon Reed spoke")],
            engine: "test", ms: 1)
        try await store.setMeetingState(id: meeting, .done)
        try await mention(store, meeting: meeting, person: person, name: "Jon Reed")
        let instant = start.addingTimeInterval(0.5)
        let proof = try #require(try await proofs(store, of: person.id, at: .during(nil)).first)
        let located = try #require(try await store.graphEvidence(id: proof, scope: scope, time: .during(nil)))
        #expect(located.time == .point(instant))

        // lo <= t: the window that starts exactly on the instant holds it.
        let fromInstant = DateInterval(start: instant, end: start.addingTimeInterval(1))
        #expect(try await proofs(store, of: person.id, at: .during(fromInstant)) == [proof])
        // t < hi: the window that ends exactly on the instant does not.
        let toInstant = DateInterval(start: start, end: instant)
        #expect(try await proofs(store, of: person.id, at: .during(toInstant)).isEmpty)
        // An empty interval is never evidence, whatever the filter.
        #expect(!GraphTimeFilter.during(nil).includes(.interval(start: instant, end: instant)))
        #expect(!GraphTimeFilter.asOf(instant).includes(.interval(start: instant, end: instant)))
    }

    @Test func onePassageInTwoRetainedVersionsReadsAsOneAtEachInstant() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let note = try await store.createNote(title: "Plan", body: "Jon Reed is here", at: start)
        let match = GraphNoteMentionMatch(personID: person.id, range: 0..<8)
        let first = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(first, matches: [match])
        let edited = start.addingTimeInterval(60)
        try await store.commitNote(id: note, title: "Plan", body: "Jon Reed is here too", author: .owner, at: edited)
        let second = try #require(try await store.snapshotGraphNoteMentions(id: note))
        #expect(second.versionID != first.versionID)
        try await store.publishGraphNoteMentions(second, matches: [match])

        let all = try await proofs(store, of: person.id, at: .during(nil))
        #expect(all.count == 2)
        let older = try await proofs(store, of: person.id, at: .asOf(start.addingTimeInterval(30)))
        let newer = try await proofs(store, of: person.id, at: .asOf(edited.addingTimeInterval(30)))
        #expect(older.count == 1 && newer.count == 1)
        #expect(older != newer)
        for id in older {
            let located = try #require(
                try await store.graphEvidence(id: id, scope: scope, time: .during(nil)))
            #expect(located.source == .note(id: note, version: first.versionID, range: 0..<8))
            // The retained version's interval closes at its successor, not at the read instant.
            #expect(located.time == .interval(start: start, end: edited))
        }
        for id in newer {
            let located = try #require(
                try await store.graphEvidence(id: id, scope: scope, time: .during(nil)))
            #expect(located.time == .interval(start: edited, end: nil))
        }
    }

    @Test func aDayPrecisionBoundFollowsItsZoneAcrossADaylightSavingChange() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: start).identity
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        // Two days in the same zone on opposite sides of a daylight saving change, both after the records exist.
        let spring = try #require(local.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 0)))
        let autumn = try #require(local.date(from: DateComponents(year: 2027, month: 11, day: 8, hour: 0)))
        #expect(local.startOfDay(for: spring) == spring && local.startOfDay(for: autumn) == autumn)
        #expect(zone.secondsFromGMT(for: spring) != zone.secondsFromGMT(for: autumn))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let utcMidnight = try #require(utc.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 0)))
        #expect(utcMidnight != spring)

        // A bound that is midnight somewhere else is not a day in this zone.
        await #expect(throws: StoreError.invalidQuery) {
            try await store.createWorksAt(
                person: person, company: company,
                start: GraphRelationshipBound(instant: utcMidnight, zone: zone.identifier, precision: .day), at: start)
        }
        let bound = GraphRelationshipBound(
            instant: spring, zone: zone.identifier, precision: .day, phrase: "15 March 2027")
        let edit = try await store.createWorksAt(person: person, company: company, start: bound, at: start)
        #expect(edit.relationship.start == bound)
        // The local start of day is the first instant the relation holds; the second before it is not.
        #expect(try await proofs(store, of: person.id, at: .asOf(spring)).count == 1)
        #expect(try await proofs(store, of: person.id, at: .asOf(spring.addingTimeInterval(-1))).isEmpty)
        // The same wall-clock midnight on the other side of the change is a different instant.
        let other = GraphRelationshipBound(instant: autumn, zone: zone.identifier, precision: .day)
        let second = try await store.createWorksAt(
            person: person,
            company: try await store.createGraphIdentity(
                kind: .company, displayName: "Pine", at: start
            ).identity, start: other, at: start)
        #expect(second.relationship.start == other)
        #expect(autumn.timeIntervalSince(spring).truncatingRemainder(dividingBy: 86_400) != 0)
    }

    @Test func endingARelationDoesNotRewriteItsStartOrOlderReads() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: start).identity
        let began = GraphRelationshipBound(instant: start, zone: "UTC", precision: .instant)
        let created = try await store.createWorksAt(person: person, company: company, start: began, at: start)
        let storedStart = try await store.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT valid_from FROM edge WHERE id=?", arguments: [created.relationship.id])
        }
        let finish = start.addingTimeInterval(3_600)
        let ended = try await store.endWorksAt(
            id: created.relationship.id, expectedRevision: created.relationship.revision, person: person,
            company: company, end: GraphRelationshipBound(instant: finish, zone: "UTC", precision: .instant),
            at: finish)
        #expect(ended.relationship.start == began)
        let afterEnd = try await store.withDatabase { db -> [String?] in
            let row = try Row.fetchOne(
                db, sql: "SELECT valid_from,valid_to,status FROM edge WHERE id=?",
                arguments: [created.relationship.id])
            return [row?["valid_from"], row?["valid_to"], row?["status"]]
        }
        #expect(afterEnd[0] == storedStart)
        #expect(afterEnd[1] != nil)
        #expect(afterEnd[2] == "ended")
        // The ended relation is still effective at an instant inside its retained interval.
        #expect(try await proofs(store, of: person.id, at: .asOf(start.addingTimeInterval(60))).count == 1)
        // It is not effective at its closing boundary.
        #expect(try await proofs(store, of: person.id, at: .asOf(finish)).isEmpty)
    }

    @Test func theGapBetweenTwoOccurrencesIsNotEvidence() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: start).identity
        let meeting = try await startMeeting(store, at: start, title: "Weekly")
        try await store.replaceSegments(
            meetingID: meeting, track: .others,
            with: [
                .init(startMs: 0, endMs: 1_000, text: "Jon Reed opened"),
                .init(startMs: 3_600_000, endMs: 3_601_000, text: "Jon Reed closed"),
            ], engine: "test", ms: 1)
        try await store.setMeetingState(id: meeting, .done)
        let firstBlock = try await mention(store, meeting: meeting, person: person, name: "Jon Reed")
        try await mention(store, meeting: meeting, person: person, name: "Jon Reed", afterBlock: firstBlock)
        let span = DateInterval(start: start, end: start.addingTimeInterval(3_700))
        #expect(try await proofs(store, of: person.id, at: .during(span)).count == 2)
        // Nothing holds in the hour between the two observations: the span never implies the gap.
        #expect(try await proofs(store, of: person.id, at: .asOf(start.addingTimeInterval(1_800))).isEmpty)
        let gap = DateInterval(start: start.addingTimeInterval(2), end: start.addingTimeInterval(3_500))
        #expect(try await proofs(store, of: person.id, at: .during(gap)).isEmpty)
    }
}
