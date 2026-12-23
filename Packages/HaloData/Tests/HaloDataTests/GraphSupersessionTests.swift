import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Replacing one workplace with another (add-knowledge-graph D5): one change set closes the old assertion and opens
/// the new one, everything outside the replaced interval stays, and words Halo read never change what the owner said.
@Suite struct GraphSupersessionTests {
    private struct Setup {
        let f: GraphNameFixture
        let person: GraphOwnerIdentity
        let oak: GraphOwnerIdentity
        let pine: GraphOwnerIdentity

        init() async throws {
            f = try await GraphNameFixture()
            person = try await f.store.createGraphIdentity(
                kind: .person, displayName: "Jon Reed", at: f.start
            ).identity
            oak = try await f.store.createGraphIdentity(kind: .company, displayName: "Oak", at: f.start).identity
            pine = try await f.store.createGraphIdentity(kind: .company, displayName: "Pine", at: f.start).identity
        }

        func bound(_ seconds: TimeInterval, _ phrase: String? = nil) -> GraphRelationshipBound {
            GraphRelationshipBound(
                instant: f.start.addingTimeInterval(seconds), zone: "UTC", precision: .instant, phrase: phrase)
        }

        /// An assertion at Oak from 100, open or ended.
        func oakJob(until end: TimeInterval? = nil) async throws -> GraphWorkplaceTarget {
            var edit = try await f.store.createWorksAt(person: person, company: oak, start: bound(100), at: f.start)
            if let end {
                edit = try await f.store.endWorksAt(
                    id: edit.relationship.id, expectedRevision: edit.relationship.revision, person: person,
                    company: oak, end: bound(end), at: f.start)
            }
            return GraphWorkplaceTarget(relationship: edit.relationship, person: person, company: oak)
        }

        func current(_ id: String) async throws -> GraphOwnerRelationship? {
            try await f.store.withDatabase { db in try GraphRelationshipJournal.current(db, id: id) }
        }

        func status(_ id: String) async throws -> String? {
            try await f.store.withDatabase { db in
                try String.fetchOne(db, sql: "SELECT status FROM edge WHERE id=?", arguments: [id])
            }
        }

        /// The companies the person works at, at one instant.
        func companies(at seconds: TimeInterval) async throws -> Set<String> {
            let page = try await f.store.graphNeighbors(
                .init(
                    nodeID: person.id, scope: f.scope, time: .asOf(f.start.addingTimeInterval(seconds)),
                    predicates: [.worksAt]))
            return Set(page.neighbors.map(\.target.id))
        }

        func sound() async throws -> Bool {
            try await f.store.withDatabase { db in
                try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
                    && Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
            }
        }
    }

    @Test func aReplacementClosesTheOldAssertionAtItsBoundaryInOneChangeSet() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob()
        let edit = try await s.f.store.replaceWorksAt(
            old, with: s.pine, start: s.bound(3_600, "when Pine hired her"), at: s.f.start)
        #expect(edit.remainder == nil)
        #expect(edit.changeSetID == edit.closed.changeSetID)
        let closed = try #require(try await s.current(old.id))
        #expect(closed.start == old.relationship.start)
        // The words were said about the new company.
        #expect(closed.end == s.bound(3_600))
        #expect(try await s.current(edit.relationship.relationship.id)?.start.phrase == "when Pine hired her")
        #expect(try await s.status(old.id) == "superseded")
        #expect(try await s.status(edit.relationship.relationship.id) == "accepted")
        let fields = try await s.f.store.withDatabase { db in
            try String.fetchAll(
                db, sql: "SELECT object_id FROM change_field WHERE change_set_id=?", arguments: [edit.changeSetID])
        }
        #expect(Set(fields) == [old.id, edit.relationship.relationship.id] && fields.count == 2)
        // Half open: the boundary belongs to the new company only.
        #expect(try await s.companies(at: 3_599.999) == [s.oak.id])
        #expect(try await s.companies(at: 3_600) == [s.pine.id])
        #expect(try await s.companies(at: 99) == [])
    }

    @Test func undoAndRedoMoveBothAssertionsTogether() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob()
        let edit = try await s.f.store.replaceWorksAt(old, with: s.pine, start: s.bound(3_600), at: s.f.start)
        let undone = try await s.f.store.undoChangeSet(id: edit.changeSetID, at: s.f.start)
        #expect(undone.state == .undone && undone.keptFields.isEmpty)
        #expect(try await s.current(old.id) == old.relationship)
        #expect(try await s.status(old.id) == "accepted")
        #expect(try await s.current(edit.relationship.relationship.id) == nil)
        #expect(try await s.companies(at: 7_200) == [s.oak.id])
        let redo = try #require(undone.recordedChangeSetID)
        #expect(try await s.f.store.undoChangeSet(id: redo, at: s.f.start).keptFields.isEmpty)
        #expect(try await s.current(old.id) == edit.closed.relationship)
        #expect(try await s.status(old.id) == "superseded")
        #expect(try await s.companies(at: 7_200) == [s.pine.id])
    }

    /// Taking back only the old half would leave the person at both companies.
    @Test func undoKeepsALaterEditOfEitherHalf() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob()
        let edit = try await s.f.store.replaceWorksAt(old, with: s.pine, start: s.bound(3_600), at: s.f.start)
        let pine = edit.relationship.relationship
        let ended = try await s.f.store.endWorksAt(
            id: pine.id, expectedRevision: pine.revision, person: s.person, company: s.pine, end: s.bound(7_200),
            at: s.f.start)
        let undone = try await s.f.store.undoChangeSet(id: edit.changeSetID, at: s.f.start)
        #expect(undone.keptFields == ["state"] && undone.recordedChangeSetID == nil)
        #expect(try await s.current(old.id) == edit.closed.relationship)
        #expect(try await s.current(pine.id) == ended.relationship)
    }

    @Test func ambiguousBackdatedAndStaleReplacementsAreRefused() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob(until: 1_000)
        func refused(_ start: TimeInterval, _ end: TimeInterval? = nil, _ target: GraphWorkplaceTarget? = nil) async {
            await #expect(throws: StoreError.conflict, "\(start)") {
                try await s.f.store.replaceWorksAt(
                    target ?? old, with: s.pine, start: s.bound(start), end: end.map { s.bound($0) }, at: s.f.start)
            }
        }
        // At or before the start there is nothing to close; at or after the end it already is.
        for start in [50, 100, 1_000, 2_000] as [TimeInterval] { await refused(start) }
        // The same company is an edit of its dates, and an empty interval says nothing.
        for (company, end) in [(s.oak, nil), (s.pine, s.bound(500)), (s.pine, s.bound(400))]
            as [(GraphOwnerIdentity, GraphRelationshipBound?)]
        {
            await #expect(throws: StoreError.invalidQuery) {
                try await s.f.store.replaceWorksAt(
                    old, with: company, start: s.bound(500), end: end, at: s.f.start)
            }
        }
        // Pine is already stated from 700, so a replacement that runs over it needs a decision first.
        let pine = try await s.f.store.createWorksAt(
            person: s.person, company: s.pine, start: s.bound(700), at: s.f.start)
        await refused(500)
        await refused(500, 701)
        await refused(800)
        let stale = GraphWorkplaceTarget(
            relationship: GraphOwnerRelationship(
                id: old.id, revision: "old", personID: s.person.id, companyID: s.oak.id,
                start: old.relationship.start, end: old.relationship.end), person: s.person, company: s.oak)
        await refused(500, 700, stale)
        #expect(try await s.current(old.id) == old.relationship)
        #expect(try await s.status(old.id) == "ended")
        #expect(try await s.current(pine.relationship.id) == pine.relationship)
        // Up to its start it fits.
        _ = try await s.f.store.replaceWorksAt(
            old, with: s.pine, start: s.bound(500), end: s.bound(700), at: s.f.start)
        #expect(try await s.current(pine.relationship.id) == pine.relationship)
    }

    /// A state that starts after the old one ended is the owner's too. A second job held at the same time is not in
    /// the way.
    @Test func aReplacementDoesNotRunOverALaterState() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob(until: 1_000)
        let elm = try await s.f.store.createGraphIdentity(kind: .company, displayName: "Elm", at: s.f.start).identity
        let ash = try await s.f.store.createGraphIdentity(kind: .company, displayName: "Ash", at: s.f.start).identity
        let side = try await s.f.store.createWorksAt(
            person: s.person, company: ash, start: s.bound(200), at: s.f.start)
        let later = try await s.f.store.createWorksAt(
            person: s.person, company: elm, start: s.bound(2_000), at: s.f.start)
        for end in [nil, s.bound(2_001)] {
            await #expect(throws: StoreError.conflict) {
                try await s.f.store.replaceWorksAt(
                    old, with: s.pine, start: s.bound(500), end: end, at: s.f.start)
            }
        }
        _ = try await s.f.store.replaceWorksAt(
            old, with: s.pine, start: s.bound(500), end: s.bound(2_000), at: s.f.start)
        #expect(try await s.current(later.relationship.id) == later.relationship)
        #expect(try await s.current(side.relationship.id) == side.relationship)
        #expect(try await s.companies(at: 1_999) == [s.pine.id, ash.id])
        #expect(try await s.companies(at: 2_000) == [elm.id, ash.id])
    }

    /// A replacement that ends first leaves the rest of the old assertion, and one scheduled later is not touched.
    @Test(arguments: [nil, 5_000] as [TimeInterval?]) func theRestOfTheOldAssertionStays(until: TimeInterval?)
        async throws
    {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob(until: until)
        let later =
            until == nil
            ? nil
            : try await s.f.store.createWorksAt(
                person: s.person, company: s.oak, start: s.bound(9_000), at: s.f.start)
        let edit = try await s.f.store.replaceWorksAt(
            old, with: s.pine, start: s.bound(500), end: s.bound(800), at: s.f.start)
        let rest = try #require(edit.remainder).relationship
        #expect(rest.start == s.bound(800) && rest.end == old.relationship.end)
        #expect(try await s.current(rest.id) == rest)
        for (instant, company) in [(499, s.oak), (500, s.pine), (799, s.pine), (800, s.oak), (4_999, s.oak)] {
            #expect(try await s.companies(at: TimeInterval(instant)) == [company.id], "\(instant)")
        }
        #expect(try await s.companies(at: 6_000) == (until == nil ? [s.oak.id] : []))
        if let later { #expect(try await s.current(later.relationship.id) == later.relationship) }
        _ = try await s.f.store.undoChangeSet(id: edit.changeSetID, at: s.f.start)
        #expect(try await s.current(old.id) == old.relationship)
        #expect(try await s.current(rest.id) == nil)
        #expect(try await s.companies(at: 600) == [s.oak.id])
    }

    /// A replacement names two companies. Erasing one must not take the other company's assertion with it.
    @Test(arguments: [false, true], [false, true]) func erasingOneCompanyKeepsTheOther(new: Bool, undone: Bool)
        async throws
    {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let old = try await s.oakJob()
        let edit = try await s.f.store.replaceWorksAt(
            old, with: s.pine, start: s.bound(500, "at Pine"), end: s.bound(800), at: s.f.start)
        var latest = edit.changeSetID
        if undone {
            latest = try #require(try await s.f.store.undoChangeSet(id: latest, at: s.f.start).recordedChangeSetID)
        }
        let gone = new ? s.pine : s.oak
        try await s.f.store.forgetGraphIdentity(id: gone.id, expectedRevision: gone.revision, at: s.f.start)

        let token = String(gone.id.dropFirst("entity:".count))
        #expect(try await s.f.leftover(token) == nil)
        #expect(!contains(Data(token.utf8), in: try await decryptedPages(s.f.store)))
        if new { #expect(try await s.f.leftover("at Pine") == nil) }
        #expect(try await s.sound())
        if new {
            #expect(try await s.current(old.id) == (undone ? old.relationship : edit.closed.relationship))
            #expect(try await s.companies(at: 200) == [s.oak.id])
            #expect(try await s.companies(at: 600) == (undone ? [s.oak.id] : []))
        } else {
            #expect(try await s.companies(at: 600) == (undone ? [] : [s.pine.id]))
            #expect(try await s.companies(at: 200) == [])
        }
        // What survives can still be taken back, and brings nothing of the erased company with it.
        let result = try await s.f.store.undoChangeSet(id: latest, at: s.f.start)
        #expect(result.state == .undone && result.keptFields.isEmpty)
        #expect(try await s.companies(at: 600) == (new ? (undone ? [] : [s.oak.id]) : (undone ? [s.pine.id] : [])))
        #expect(try await s.sound())
        // The person takes everything.
        try await s.f.store.forgetGraphIdentity(
            id: s.person.id, expectedRevision: s.person.revision, at: s.f.start)
        let left = try await s.f.store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT count(*) FROM edge)
                      + (SELECT count(*) FROM change_field WHERE object_kind='graph_relationship')
                    """)
        }
        #expect(left == 0)
    }

    /// What a note says is a question for the owner. Approval replaces the workplace and keeps the note's taint.
    @Test func aProposalWaitsForTheOwnerAndKeepsItsTaint() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let store = s.f.store
        let old = try await s.oakJob()
        let meeting = try await s.f.meeting("Jon Reed moved to Pine.")
        let block = try #require(try await store.snapshotGraphMeetingMentions(id: meeting))
        let source = GraphEvidenceLocation.Source.meeting(
            id: meeting, revision: block.revision, block: block.blockID, range: 0..<23)
        let key = try await store.proposeWorkplaceReplacement(
            old, with: s.pine, start: s.bound(3_600), from: source, at: s.f.start)
        #expect(
            try await store.proposeWorkplaceReplacement(
                old, with: s.pine, start: s.bound(3_600), from: source, at: s.f.start) == key)
        let card = try #require(try await store.workplaceProposals(scope: s.f.scope).first)
        #expect(try await store.workplaceProposals(scope: s.f.scope).count == 1)
        #expect(card.id == key && card.target == old && card.company == s.pine && card.source == source)
        #expect(card.taint != .firstParty)
        // Nothing the owner said moved, and nothing reads the suggestion as a fact.
        #expect(try await s.current(old.id) == old.relationship)
        #expect(try await s.companies(at: 7_200) == [s.oak.id])
        #expect(try await store.graphInbox(scope: s.f.scope).isEmpty)
        let hidden = GraphEvidenceScope(
            notes: .all, meetings: .only([]), relationScopes: ["owner"], ownerIdentities: true)
        #expect(try await store.workplaceProposals(scope: hidden).isEmpty)

        let edit = try await store.approveWorkplaceProposal(card, scope: s.f.scope, at: s.f.start)
        #expect(try await s.status(old.id) == "superseded")
        #expect(try await s.companies(at: 7_200) == [s.pine.id])
        let page = try await store.graphNeighbors(
            .init(nodeID: s.person.id, scope: s.f.scope, time: .during(nil), predicates: [.worksAt]))
        #expect(page.neighbors.count == 2 && page.neighbors.allSatisfy { $0.taint == card.taint })
        #expect(try await store.workplaceProposals(scope: s.f.scope).isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.approveWorkplaceProposal(card, scope: s.f.scope, at: s.f.start)
        }
        // Undo clears the taint with the edit and asks again.
        _ = try await store.undoChangeSet(id: edit.changeSetID, at: s.f.start)
        #expect(try await s.current(old.id) == old.relationship)
        let again = try await store.graphNeighbors(
            .init(nodeID: s.person.id, scope: s.f.scope, time: .during(nil), predicates: [.worksAt]))
        #expect(again.neighbors.map(\.taint) == [.firstParty])
        #expect(try await store.workplaceProposals(scope: s.f.scope) == [card])
    }

    @Test func aProposalGoesWithItsSourceOrWhenTheOwnerMovesOn() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let store = s.f.store
        let old = try await s.oakJob()
        let note = try await store.createNote(title: "Plan", body: "Jon Reed moved to Pine.", at: s.f.start)
        let version = try #require(try await store.snapshotGraphNoteMentions(id: note)).versionID
        func propose(_ start: TimeInterval) async throws {
            _ = try await store.proposeWorkplaceReplacement(
                old, with: s.pine, start: s.bound(start), from: .note(id: note, version: version, range: 0..<8),
                at: s.f.start)
        }
        try await propose(3_600)
        // Outside the text, and before the assertion it would close.
        await #expect(throws: StoreError.conflict) {
            _ = try await store.proposeWorkplaceReplacement(
                old, with: s.pine, start: s.bound(3_600), from: .note(id: note, version: version, range: 0..<90),
                at: s.f.start)
        }
        await #expect(throws: StoreError.conflict) { try await propose(50) }
        #expect(try await store.workplaceProposals(scope: s.f.scope).count == 1)
        let ended = try await store.endWorksAt(
            id: old.id, expectedRevision: old.relationship.revision, person: s.person, company: s.oak,
            end: s.bound(4_000), at: s.f.start)
        #expect(try await store.workplaceProposals(scope: s.f.scope).isEmpty)
        _ = try await store.undoChangeSet(id: ended.changeSetID, at: s.f.start)
        #expect(try await store.workplaceProposals(scope: s.f.scope).count == 1)
        try await store.deleteNoteNow(id: note)
        #expect(try await store.workplaceProposals(scope: s.f.scope).isEmpty)
        let left = try await store.withDatabase { db in
            try Int.fetchOne(
                db, sql: "SELECT (SELECT count(*) FROM graph_review)+(SELECT count(*) FROM edge WHERE layer='C')")
        }
        #expect(left == 0)
        #expect(try await s.current(old.id) == old.relationship)
        #expect(try await s.sound())
    }

    /// Any order of replacements leaves at most one state per instant for a person who never held two jobs at once.
    @Test func randomReplacementsNeverOverlap() async throws {
        var random = SeededGenerator(seed: 47)
        for _ in 0..<12 {
            let s = try await Setup()
            defer { s.f.files.remove() }
            var companies = [s.oak, s.pine]
            for name in ["Elm", "Ash"] {
                companies.append(
                    try await s.f.store.createGraphIdentity(kind: .company, displayName: name, at: s.f.start).identity)
            }
            var jobs = [try await s.oakJob()]
            var sets: [String] = []
            for _ in 0..<8 {
                let target = jobs.randomElement(using: &random)!
                let company = companies.randomElement(using: &random)!
                let start = TimeInterval(Int.random(in: 1...20, using: &random) * 100)
                let end =
                    Bool.random(using: &random)
                    ? start + TimeInterval(Int.random(in: 1...9, using: &random) * 100) : nil
                guard
                    let edit = try? await s.f.store.replaceWorksAt(
                        target, with: company, start: s.bound(start), end: end.map { s.bound($0) }, at: s.f.start)
                else { continue }
                sets.append(edit.changeSetID)
                jobs = try await s.f.store.withDatabase { db in
                    try GraphRelationshipJournal.assertions(db, of: s.person.id)
                }.map { job in
                    GraphWorkplaceTarget(
                        relationship: job.relationship, person: s.person,
                        company: companies.first { $0.id == job.relationship.companyID }!)
                }
            }
            #expect(!sets.isEmpty)
            for instant in stride(from: 100.0, through: 3_000, by: 50) {
                #expect(try await s.companies(at: instant).count <= 1, "\(instant)")
            }
            #expect(try await s.companies(at: 100) == [s.oak.id])
            for set in sets.reversed() {
                #expect(try await s.f.store.undoChangeSet(id: set, at: s.f.start).keptFields.isEmpty)
            }
            #expect(try await s.companies(at: 3_000) == [s.oak.id])
            #expect(try await s.sound())
        }
    }
}
