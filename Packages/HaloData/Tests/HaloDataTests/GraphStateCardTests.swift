import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// What Halo states about a person at one instant (add-knowledge-graph D7): accepted relations with evidence, at most
/// six, and nothing that is only a mention, an invitation or a suggestion.
@Suite struct GraphStateCardTests {
    private struct Setup {
        let c: GraphCalendarFixture
        let jon: GraphOwnerIdentity
        var store: LocalStore { c.store }

        init() async throws {
            c = try await GraphCalendarFixture()
            jon = try await c.person("Jon Reed")
        }

        func company(_ name: String) async throws -> GraphOwnerIdentity {
            try await store.createGraphIdentity(kind: .company, displayName: name, at: c.f.start).identity
        }

        func bound(_ seconds: TimeInterval) -> GraphRelationshipBound {
            GraphRelationshipBound(instant: c.f.start + seconds, zone: "UTC", precision: .instant)
        }

        func card(_ seconds: TimeInterval, scope: GraphEvidenceScope? = nil) async throws -> GraphStateCard? {
            guard
                case .found(let card) = try await store.graphStateCard(
                    id: jon.id, scope: scope ?? c.scope, at: c.f.start + seconds)
            else { return nil }
            return card
        }
    }

    @Test func aCardStatesWhatHeldAtThatInstant() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let oak = try await s.company("Oak")
        let pine = try await s.company("Pine")
        let job = try await s.store.createWorksAt(person: s.jon, company: oak, start: s.bound(100), at: s.c.f.start)
        #expect(try await s.card(50)?.lines.isEmpty == true)
        let target = GraphWorkplaceTarget(relationship: job.relationship, person: s.jon, company: oak)
        _ = try await s.store.replaceWorksAt(target, with: pine, start: s.bound(1_000), at: s.c.f.start)
        for (instant, company) in [(100, oak), (999, oak), (1_000, pine), (50_000, pine)] {
            let card = try #require(try await s.card(TimeInterval(instant)))
            #expect(card.lines.map(\.target.id) == [company.id], "\(instant)")
            #expect(card.entity.id == s.jon.id && !card.isCut && card.taint == .firstParty)
        }
        // Each line opens its own evidence, at the same instant and scope.
        let line = try #require(try await s.card(500)?.lines.first)
        #expect(line.status == .superseded && line.predicate == .worksAt)
        #expect(
            line.time == .interval(start: s.c.f.start + 100, end: s.c.f.start + 1_000))
        #expect(
            try await s.store.graphEvidence(id: line.evidenceID, scope: s.c.scope, time: .asOf(s.c.f.start + 500))
                != nil)
        // Oak is not described by who works there.
        guard
            case .found(let company) = try await s.store.graphStateCard(
                id: oak.id, scope: s.c.scope, at: s.c.f.start + 500)
        else {
            Issue.record("Oak has a card")
            return
        }
        #expect(company.lines.isEmpty)
    }

    /// Mentions, invitations, workplace proposals and task claims are evidence of something else.
    @Test func onlyAcceptedStateIsStated() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        let oak = try await s.company("Oak")
        let pine = try await s.company("Pine")
        let job = try await s.store.createWorksAt(person: s.jon, company: oak, start: s.bound(0), at: s.c.f.start)
        let note = try await s.store.createNote(title: "Plan", body: "Jon Reed moved to Pine.", at: s.c.f.start)
        try await s.c.f.index()
        try await s.c.refresh([s.c.event(at: 10, "Jon Reed")])
        let version = try #require(try await s.store.snapshotGraphNoteMentions(id: note)).versionID
        _ = try await s.store.proposeWorkplaceReplacement(
            GraphWorkplaceTarget(relationship: job.relationship, person: s.jon, company: oak), with: pine,
            start: s.bound(60), from: .note(id: note, version: version, range: 0..<8), at: s.c.f.start)
        // An address on the record never reaches a card.
        try await s.store.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO entity_email SELECT 'mail',e.id,'jon@example.org','jon@example.org',l.id,l.primary_member,
                      'owner','first-party',1,'owner' FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
                    WHERE e.node_key=?
                    """, arguments: [s.jon.id])
        }
        let card = try #require(try await s.card(120))
        #expect(card.lines.map(\.target.id) == [oak.id])
        #expect(!"\(card)".contains("example.org"))
        // The scope comes before the card is put together.
        let narrow = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        #expect(try await s.card(120, scope: narrow)?.lines.isEmpty == true)
        let none = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["owner"])
        #expect(try await s.store.graphStateCard(id: s.jon.id, scope: none, at: s.c.f.start) == .unavailable)
    }

    /// Two workplaces at once are both true. Nine are cut at six, and the card says so.
    @Test func nothingIsChosenByRecency() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        var companies: [String] = []
        for index in 0..<9 {
            let company = try await s.company("Oak \(index)")
            companies.append(company.id)
            _ = try await s.store.createWorksAt(
                person: s.jon, company: company, start: s.bound(TimeInterval(index * 10)), at: s.c.f.start)
        }
        let two = try #require(try await s.card(15))
        #expect(two.lines.map(\.target.id) == [companies[1], companies[0]] && !two.isCut)
        let all = try #require(try await s.card(1_000))
        #expect(all.lines.map(\.target.id) == Array(companies.reversed().prefix(GraphStateCardPolicy.lineLimit)))
        #expect(all.isCut)
    }

    @Test func aNameThatFitsTwoIsNotAnswered() async throws {
        let s = try await Setup()
        defer { s.c.f.files.remove() }
        func named(_ name: String, _ kind: GraphNodeSummary.Kind = .person) async throws -> GraphStateCardResult {
            try await s.store.graphStateCard(named: name, kind: kind, scope: s.c.scope, at: s.c.f.start + 10)
        }
        guard case .found(let card) = try await named("jon  REED") else {
            Issue.record("one Jon Reed")
            return
        }
        #expect(card.entity.id == s.jon.id && card.lines.isEmpty)
        for name in ["Jon", "Cameron Park", ""] { #expect(try await named(name) == .unavailable) }
        #expect(try await named("Jon Reed", .organization) == .unavailable)
        _ = try await s.c.person("Jon Reed")
        #expect(try await named("Jon Reed") == .ambiguous)
        let hidden = try await s.store.trashGraphIdentity(
            id: s.jon.id, expectedRevision: s.jon.revision, at: s.c.f.start)
        #expect(hidden.identity.id == s.jon.id)
        #expect(try await s.store.graphStateCard(id: s.jon.id, scope: s.c.scope, at: s.c.f.start + 10) == .unavailable)
    }
}
