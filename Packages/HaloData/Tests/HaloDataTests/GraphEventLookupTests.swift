import Foundation
import HaloCore
import Testing

@testable import HaloData

/// "The last planning meeting" (add-knowledge-graph D7): one occurrence of one event, or an explicit no. A name that
/// fits two events never becomes a wider search.
@Suite struct GraphEventLookupTests {
    @Test func theLastOccurrenceBringsItsRecording() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        let meeting = try await c.recording("standup", original: 34)
        try await c.refresh([
            c.event("standup", at: 10, original: 10, title: "Planning", "Jon Reed"),
            c.event("standup", at: 34, original: 34, title: "Planning", "Jon Reed"),
            c.event("standup", at: 58, original: 58, title: "Planning", "Jon Reed"),
            c.event("offsite", at: 60, title: "Offsite", "Jon Reed"),
        ])
        func last(_ hour: Double, _ name: String = "planning") async throws -> GraphEventResult {
            try await c.store.graphEventOccurrence(named: name, .last(before: c.hour(hour)), scope: c.scope)
        }
        guard case .found(let found) = try await last(40) else {
            Issue.record("one planning meeting")
            return
        }
        #expect(found.interval == DateInterval(start: c.hour(34), duration: 3_600))
        #expect(found.original == c.hour(34) && found.meetingID == meeting)
        #expect(found.event.kind == .event && found.event.title == "Planning")
        // One that is still running is not the last one yet.
        guard case .found(let running) = try await last(34.5) else {
            Issue.record("an earlier one")
            return
        }
        #expect(running.original == c.hour(10) && running.meetingID == nil)
        #expect(try await last(10.5) == .unavailable)
        #expect(try await last(100, "Budget") == .unavailable)
        #expect(try await last(100, "  ") == .unavailable)
        guard case .found(let single) = try await last(100, "offsite") else {
            Issue.record("one offsite")
            return
        }
        #expect(single.original == nil && single.event.id != found.event.id)
        // The recording is named only inside the asked scope.
        let narrow = GraphEvidenceScope(
            notes: .all, meetings: .only([]), relationScopes: ["calendar"], ownerIdentities: true)
        guard
            case .found(let hidden) = try await c.store.graphEventOccurrence(
                named: "Planning", .last(before: c.hour(40)), scope: narrow)
        else {
            Issue.record("the event is still in scope")
            return
        }
        #expect(hidden.meetingID == nil && hidden.original == c.hour(34))
    }

    @Test func aRangeFitsOneOccurrenceOrNone() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        try await c.refresh([
            c.event("standup", at: 10, original: 10, "Jon Reed"), c.event("standup", at: 34, original: 34, "Jon Reed"),
        ])
        func during(_ start: Double, _ end: Double) async throws -> GraphEventResult {
            try await c.store.graphEventOccurrence(
                named: "Planning", .during(DateInterval(start: c.hour(start), end: c.hour(end))), scope: c.scope)
        }
        guard case .found(let first) = try await during(10.5, 20) else {
            Issue.record("one that day")
            return
        }
        #expect(first.original == c.hour(10))
        // Half open at both ends.
        #expect(try await during(11, 34) == .unavailable)
        #expect(try await during(0, 10) == .unavailable)
        #expect(try await during(0, 48) == .ambiguous)
    }

    @Test func aSharedTitleOrAWithdrawnCalendarAnswersNothing() async throws {
        let c = try await GraphCalendarFixture()
        defer { c.f.files.remove() }
        func last() async throws -> GraphEventResult {
            try await c.store.graphEventOccurrence(named: "Planning", .last(before: c.f.start), scope: c.scope)
        }
        #expect(try await last() == .unavailable)
        try await c.refresh([c.event("one", at: 10, "Jon Reed")])
        guard case .found = try await last() else {
            Issue.record("one planning meeting")
            return
        }
        #expect(
            try await c.store.graphEventOccurrence(named: "Planning", .last(before: c.f.start), scope: c.f.scope)
                == .unavailable)
        // Another event with the title makes it ambiguous as soon as it is read, before the pass links anyone.
        try await c.publish([c.event("one", at: 10, "Jon Reed")], home: [c.event("one", at: 500, "Jon Reed")])
        #expect(try await last() == .ambiguous)
        try await c.settle()
        #expect(try await last() == .ambiguous)
        try await c.store.quarantineCalendarGraph(revision: c.grant.revision)
        #expect(try await last() == .unavailable)
    }
}
