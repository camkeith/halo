import Foundation
import HaloCore
import Testing

@testable import Halo
@testable import HaloData

@Suite @MainActor struct GraphCalendarProjectionTests {
    @Test func onlyUnrestrictedGraphCanReadInvitations() {
        func request(query: String = "", tags: Set<String> = []) -> GraphSectionModel.Request {
            GraphSectionModel.Request(
                query: query, tagPaths: tags, includeNotes: true, includeMeetings: true, ownerIdentities: true,
                calendar: .current, time: .during(nil))
        }
        var global = request()
        #expect(global.allowsCalendar)
        #expect(!request(query: "Ada").allowsCalendar)
        #expect(!request(tags: ["work"]).allowsCalendar)
        global.folderID = "work"
        #expect(!global.allowsCalendar)
        global.folderID = nil
        global.focus = .note("n")
        #expect(!global.allowsCalendar)
    }

    @Test func seriesAndUnresolvedInviteesPreserveExactOccurrences() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let reader = GraphStore(store: fixture.store)
        let scope = GraphEvidenceScope(notes: .all, meetings: .all)
        let base = try await reader.load(scope: scope, time: .during(nil))
        let generation = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func proof(_ row: Int64, account: String = "a", calendar: String = "b") -> GraphInvitationProof {
            let original = start.addingTimeInterval(Double(row) * 86400)
            let citation = GraphInvitationCitation(
                generation: generation, scope: CalendarGraphScope(sourceID: account, calendarID: calendar),
                rowID: row, itemID: "private-series", original: original)
            let event = CalendarGraphOccurrence(
                itemID: citation.itemID, original: original, title: "Review",
                interval: DateInterval(start: original.addingTimeInterval(60), duration: 600), timeZone: nil,
                inviteeNames: ["Morgan", "Morgan"])
            return GraphInvitationProof(citation: citation, event: event)
        }
        let rows = [proof(1), proof(2), proof(3, account: "other"), proof(4, calendar: "other")]
        var budget = GraphCalendarProjection.Budget(remaining: 4)
        try budget.admit(rows[0])
        try budget.admit(rows[1])
        #expect(budget.remaining == 0)
        #expect(throws: GraphCalendarProjection.Overflow.self) { try budget.admit(rows[2]) }
        #expect(throws: GraphCalendarProjection.Overflow.self) { try budget.consume(1) }
        let snapshot = try await base.including(rows)
        #expect(snapshot.nodes.filter { $0.kind == .event }.count == 3)
        #expect(Set(snapshot.nodes.filter { $0.kind == .person }.map(\.id)).count == 8)
        #expect(snapshot.nodes.allSatisfy { !$0.id.contains("private-series") })
        #expect(snapshot.proofs.count == 8)
        #expect(snapshot.proofs.first?.invitation == rows[0])
        #expect(snapshot.proofs.first?.start == rows[0].event.interval.start)
        #expect(snapshot.acceptedDegrees.allSatisfy { $0 == 0 })
        let detail = try #require(snapshot.edgeDetail(at: 0))
        #expect(GraphRelationshipLabels(detail).relationship.contains("Invited"))
        let gap = DateInterval(start: rows[0].event.interval.end, duration: 60)
        #expect(!snapshot.preview(.during(gap)).edges.contains(true))
        let meeting = GraphNodeSummary(id: "meeting:recorded", kind: .meeting, title: "Review", taint: .mixed)
        let linked = try await base.including(rows, recordings: [rows[0].citation: [meeting]])
        #expect(linked.hasRecordingLink(meeting.id))
        #expect(linked.edges.filter { $0.predicate == .occurrenceOf }.count == 1)
        let occurrence = try #require(linked.edges.firstIndex { $0.predicate == .occurrenceOf })
        let evidence = try #require(linked.edgeDetail(at: occurrence))
        #expect(evidence.proof.invitation?.citation == rows[0].citation)
        #expect(!GraphRelationshipLabels(evidence).relationship.contains("Invited"))
        let window = DateInterval(start: start, end: rows[0].event.interval.end)
        let samples = GraphPlay.instants(window: window, invitations: [rows[0]])
        #expect(samples.contains(rows[0].event.interval.start))
        var frames = [GraphSnapshot]()
        for instant in samples {
            let time = GraphTimeFilter.asOf(instant)
            let frame = try await reader.load(scope: scope, time: time)
            let visible = rows.filter { time.includes($0.evidenceTime) }
            frames.append(try await frame.including(visible, recordings: [rows[0].citation: [meeting]]))
        }
        let play = try await GraphPlay(
            presentationID: UUID(), window: window, frames: frames, reduceMotion: true, wait: {})
        #expect(play.union.edges.count == 3)
        #expect(play.masks[window.start]?.edges.contains(true) == false)
        #expect(play.masks[rows[0].event.interval.start]?.edges == [true, true, true])
        #expect(play.masks[window.end]?.edges.contains(true) == false)
        #expect(play.union.proofs.allSatisfy { $0.invitation == rows[0] })
        let cached = try await reader.load(scope: scope, time: .during(nil))
        #expect(cached.nodes == base.nodes)
    }
}
