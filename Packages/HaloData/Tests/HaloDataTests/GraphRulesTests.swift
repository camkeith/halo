import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The owner's standing answers (add-knowledge-graph D6): Keep Separate, Always for this name, and Ignore. Each is one
/// journaled edit with Undo, and none may hide a pair the owner kept apart or a person who joined later.
@Suite struct GraphRulesTests {
    private struct Setup {
        let f: GraphNameFixture
        let first: GraphOwnerIdentity
        let second: GraphOwnerIdentity

        /// Two people called Jon Hale.
        init() async throws {
            f = try await GraphNameFixture()
            first = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Hale", at: f.start).identity
            second = try await f.store.createGraphIdentity(kind: .person, displayName: "Jon Hale", at: f.start).identity
        }

        func note(_ text: String) async throws -> String {
            let id = try await f.store.createNote(title: "Note \(UUID())", body: text, at: f.start)
            try await f.index()
            return NoteGraph.noteKey(id)
        }

        func card(_ node: String) async throws -> GraphInboxItem? {
            try await f.store.graphInbox(scope: f.scope).first { $0.nodeKey == node }
        }

        func always(_ item: GraphInboxItem, _ owner: GraphOwnerIdentity, _ reach: GraphRuleScope = .everywhere)
            async throws -> String
        {
            let set = try await f.store.alwaysLinkGraphInboxItem(
                item, to: owner, in: reach, scope: f.scope, at: f.start)
            try await f.index()
            return set
        }

        func undo(_ set: String) async throws -> UndoResult {
            let result = try await f.store.undoChangeSet(id: set, at: f.start)
            try await f.index()
            return result
        }

        func rows(_ sql: String) async throws -> Int {
            try await f.store.withDatabase { db in try Int.fetchOne(db, sql: sql) ?? -1 }
        }
    }

    @Test func keptApartTheyCannotBeMerged() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let store = s.f.store
        let third = try await store.createGraphIdentity(kind: .person, displayName: "Cameron Park", at: s.f.start)
            .identity
        // Either order is the same pair.
        let set = try await store.keepGraphIdentitiesSeparate(s.second, s.first, at: s.f.start)
        await #expect(throws: StoreError.conflict) {
            try await store.keepGraphIdentitiesSeparate(s.first, s.second, at: s.f.start)
        }
        for (other, survivor) in [(s.first, s.second), (s.second, s.first)] {
            await #expect(throws: StoreError.conflict) {
                try await store.mergeGraphIdentity(other, into: survivor, at: s.f.start)
            }
        }
        // Through a third record they would end up as one just the same.
        let merged = try await store.mergeGraphIdentity(s.first, into: third, at: s.f.start)
        await #expect(throws: StoreError.conflict) {
            try await store.mergeGraphIdentity(s.second, into: third, at: s.f.start)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.mergeGraphIdentity(third, into: s.second, at: s.f.start)
        }
        _ = try await s.undo(merged)
        // Undo lets go of the pair, Redo holds it again.
        let undone = try await s.undo(set)
        #expect(undone.state == .undone && undone.keptFields.isEmpty)
        #expect(try await s.rows("SELECT count(*) FROM distinct_pair") == 0)
        _ = try await s.undo(#require(undone.recordedChangeSetID))
        await #expect(throws: StoreError.conflict) {
            try await store.mergeGraphIdentity(s.first, into: s.second, at: s.f.start)
        }
        #expect(try await s.rows("SELECT count(*) FROM distinct_pair") == 1)
    }

    /// Redo of a merge runs through its own path, and must not join what was kept apart after the Separate.
    @Test func aMergeIsNotRedoneOverAPair() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let merged = try await s.f.store.mergeGraphIdentity(s.second, into: s.first, at: s.f.start)
        let separated = try #require(try await s.undo(merged).recordedChangeSetID)
        let second = try #require(try await s.f.store.ownerGraphIdentity(id: s.second.id))
        let set = try await s.f.store.keepGraphIdentitiesSeparate(s.first, second, at: s.f.start)
        let redone = try await s.undo(separated)
        #expect(redone.keptFields == ["state"] && redone.recordedChangeSetID == nil)
        #expect(try await s.f.store.mergedGraphIdentities(into: s.first.id).isEmpty)
        #expect(try await s.f.store.ownerGraphIdentity(id: s.second.id) == second)
        _ = try await s.undo(set)
        _ = try await s.f.store.mergeGraphIdentity(second, into: s.first, at: s.f.start)
        #expect(try await s.f.store.mergedGraphIdentities(into: s.first.id).count == 1)
    }

    @Test func aStaleOrMixedPairIsRefused() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let company = try await s.f.store.createGraphIdentity(kind: .company, displayName: "Oak", at: s.f.start)
            .identity
        for other in [s.first, company] {
            await #expect(throws: StoreError.invalidQuery) {
                try await s.f.store.keepGraphIdentitiesSeparate(s.first, other, at: s.f.start)
            }
        }
        _ = try await s.f.store.renameGraphIdentity(
            id: s.second.id, expectedRevision: s.second.revision, to: "Jon Reed", at: s.f.start)
        await #expect(throws: StoreError.conflict) {
            try await s.f.store.keepGraphIdentitiesSeparate(s.first, s.second, at: s.f.start)
        }
    }

    @Test func alwaysLinksEveryPlaceUntilSomeoneJoins() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let one = try await s.note("Jon Hale called.")
        let meeting = "meeting:" + (try await s.f.meeting("Jon Hale spoke."))
        try await s.f.index()
        let card = try #require(try await s.card(one))
        #expect(try await s.card(meeting) != nil)
        let set = try await s.always(card, s.first)
        #expect(try await s.f.linked(to: s.first.id) == [one, meeting])
        #expect(try await s.f.linked(to: s.second.id).isEmpty)
        #expect(try await s.f.store.graphInbox(scope: s.f.scope).isEmpty)
        let two = try await s.note("jon hale again.")
        #expect(try await s.f.linked(to: s.first.id) == [one, two, meeting])
        // The same answer twice is not a new edit.
        await #expect(throws: StoreError.conflict) { try await s.always(card, s.second) }

        // A third Jon Hale is a new question everywhere, and the old answer does not speak for them.
        let third = try await s.f.store.createGraphIdentity(kind: .person, displayName: "Jon Hale", at: s.f.start)
        try await s.f.index()
        #expect(try await s.f.linked(to: s.first.id).isEmpty)
        #expect(try await s.card(one)?.candidates.count == 3)
        _ = try await s.undo(third.changeSetID)
        #expect(try await s.f.linked(to: s.first.id) == [one, two, meeting])

        // Keeping the two apart means neither may take the name for both.
        let pair = try await s.f.store.keepGraphIdentitiesSeparate(s.first, s.second, at: s.f.start)
        try await s.f.index()
        #expect(try await s.f.linked(to: s.first.id).isEmpty)
        let again = try #require(try await s.card(one))
        await #expect(throws: StoreError.conflict) { try await s.always(again, s.second, .notes) }
        // A person's answer in one note is about that note, and still fine.
        _ = try await s.f.store.answerGraphInboxItem(again, with: s.second, scope: s.f.scope, at: s.f.start)
        try await s.f.index()
        #expect(try await s.f.linked(to: s.second.id) == [one])
        _ = try await s.undo(pair)
        #expect(try await s.f.linked(to: s.first.id) == [two, meeting])

        let undone = try await s.undo(set)
        #expect(undone.keptFields.isEmpty)
        #expect(try await s.f.linked(to: s.first.id).isEmpty)
        #expect(try await s.card(meeting) != nil)
        _ = try await s.undo(#require(undone.recordedChangeSetID))
        #expect(try await s.f.linked(to: s.first.id) == [two, meeting])
    }

    @Test func aRuleReachesOnlyWhereItWasSet() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let note = try await s.note("Jon Hale called.")
        let meeting = "meeting:" + (try await s.f.meeting("Jon Hale spoke."))
        try await s.f.index()
        _ = try await s.always(#require(try await s.card(note)), s.first, .notes)
        #expect(try await s.f.linked(to: s.first.id) == [note])
        let card = try #require(try await s.card(meeting))
        let set = try await s.f.store.ignoreGraphInboxItem(card, in: .meetings, scope: s.f.scope, at: s.f.start)
        try await s.f.index()
        #expect(try await s.f.store.graphInbox(scope: s.f.scope).isEmpty)
        #expect(try await s.f.linked(to: s.first.id) == [note])
        #expect(try await s.f.linked(to: s.second.id).isEmpty)
        // A narrower answer comes before the general one.
        _ = try await s.undo(set)
        _ = try await s.always(#require(try await s.card(meeting)), s.second)
        #expect(try await s.f.linked(to: s.first.id) == [note])
        #expect(try await s.f.linked(to: s.second.id) == [meeting])
    }

    @Test func anIgnoredNameIsAskedAgainOnlyForSomeoneNew() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let one = try await s.note("Jon Hale called.")
        let card = try #require(try await s.card(one))
        let set = try await s.f.store.ignoreGraphInboxItem(card, in: .everywhere, scope: s.f.scope, at: s.f.start)
        let two = try await s.note("Jon Hale again.")
        #expect(try await s.f.store.graphInbox(scope: s.f.scope).isEmpty)
        for person in [s.first, s.second] { #expect(try await s.f.linked(to: person.id).isEmpty) }
        // Acting on the old card does nothing.
        await #expect(throws: StoreError.conflict) {
            try await s.f.store.ignoreGraphInboxItem(card, in: .notes, scope: s.f.scope, at: s.f.start)
        }
        let third = try await s.f.store.createGraphIdentity(kind: .person, displayName: "Jon Hale", at: s.f.start)
        try await s.f.index()
        #expect(try await s.card(two)?.candidates.count == 3)
        _ = try await s.undo(third.changeSetID)
        #expect(try await s.f.store.graphInbox(scope: s.f.scope).isEmpty)
        let back = try await s.undo(set)
        #expect(try await s.f.store.graphInbox(scope: s.f.scope).count == 2)
        // Redo finds the group changed and says so instead of silencing a question about someone else.
        _ = try await s.f.store.renameGraphIdentity(
            id: s.second.id, expectedRevision: s.second.revision, to: "Jon Reed", at: s.f.start)
        #expect(try await s.undo(#require(back.recordedChangeSetID)).keptFields == ["rule"])
        #expect(try await s.rows("SELECT count(*) FROM suppression") == 0)
        #expect(try await s.f.linked(to: s.first.id) == [one, two])
    }

    /// The source, a candidate and the scope are checked where the answer is written.
    @Test func aCardThatChangedCannotBeAnswered() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let node = try await s.note("Jon Hale called.")
        let card = try #require(try await s.card(node))
        let stranger = try await s.f.store.createGraphIdentity(kind: .person, displayName: "Jon Reed", at: s.f.start)
            .identity
        await #expect(throws: StoreError.conflict) { try await s.always(card, stranger) }
        let narrow = GraphEvidenceScope(
            notes: .only([]), meetings: .all, relationScopes: ["owner"], ownerIdentities: true)
        await #expect(throws: StoreError.conflict) {
            try await s.f.store.alwaysLinkGraphInboxItem(
                card, to: s.first, in: .everywhere, scope: narrow, at: s.f.start)
        }
        try await s.f.store.commitNote(
            id: String(node.dropFirst("note:".count)), title: "Plan", body: "Later, Jon Hale called.", author: .owner,
            at: s.f.start + 60)
        try await s.f.index()
        await #expect(throws: StoreError.conflict) { try await s.always(card, s.first) }
        #expect(try await s.rows("SELECT count(*) FROM change_field WHERE object_kind='graphRule'") == 0)
    }

    @Test func anIgnoredWorkplaceProposalStaysAwayUntilUndo() async throws {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let store = s.f.store
        let oak = try await store.createGraphIdentity(kind: .company, displayName: "Oak", at: s.f.start).identity
        let pine = try await store.createGraphIdentity(kind: .company, displayName: "Pine", at: s.f.start).identity
        func bound(_ seconds: TimeInterval) -> GraphRelationshipBound {
            GraphRelationshipBound(instant: s.f.start + seconds, zone: "UTC", precision: .instant)
        }
        let job = try await store.createWorksAt(person: s.first, company: oak, start: bound(0), at: s.f.start)
        let node = try await s.note("Moved to Pine.")
        let id = String(node.dropFirst("note:".count))
        let version = try #require(try await store.snapshotGraphNoteMentions(id: id)).versionID
        let target = GraphWorkplaceTarget(relationship: job.relationship, person: s.first, company: oak)
        func propose() async throws {
            _ = try await store.proposeWorkplaceReplacement(
                target, with: pine, start: bound(60), from: .note(id: id, version: version, range: 0..<5), at: s.f.start
            )
        }
        try await propose()
        let card = try #require(try await store.workplaceProposals(scope: s.f.scope).first)
        let set = try await store.ignoreWorkplaceProposal(card, scope: s.f.scope, at: s.f.start)
        try await propose()
        #expect(try await store.workplaceProposals(scope: s.f.scope).isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.approveWorkplaceProposal(card, scope: s.f.scope, at: s.f.start)
        }
        let back = try await s.undo(set)
        #expect(try await store.workplaceProposals(scope: s.f.scope) == [card])
        _ = try await s.undo(#require(back.recordedChangeSetID))
        // The note takes the card and the answer about it.
        try await store.deleteNoteNow(id: id)
        #expect(try await s.rows("SELECT (SELECT count(*) FROM suppression)+(SELECT count(*) FROM graph_review)") == 0)
        #expect(try await s.undo(set).state == .undone)
    }

    /// Forgetting anyone a rule is about takes the rule and its history, whoever it chose.
    @Test(arguments: [false, true], [false, true]) func erasingSomeoneErasesTheirRules(chosen: Bool, undone: Bool)
        async throws
    {
        let s = try await Setup()
        defer { s.f.files.remove() }
        let store = s.f.store
        let node = try await s.note("Jon Hale called.")
        let other = try await s.f.meeting("Jon Hale spoke.")
        try await s.f.index()
        var sets = [try await s.always(#require(try await s.card(node)), s.first, .notes)]
        let card = try #require(try await s.card("meeting:\(other)"))
        sets.append(try await store.ignoreGraphInboxItem(card, in: .meetings, scope: s.f.scope, at: s.f.start))
        sets.append(try await store.keepGraphIdentitiesSeparate(s.first, s.second, at: s.f.start))
        if undone {
            for set in sets.reversed() { sets.append(try #require(try await s.undo(set).recordedChangeSetID)) }
        }
        let gone = chosen ? s.first : s.second
        let left = chosen ? s.second : s.first
        try await store.forgetGraphIdentity(id: gone.id, expectedRevision: gone.revision, at: s.f.start)
        for table in ["distinct_pair", "suppression", "entity_alias"] {
            #expect(try await s.rows("SELECT count(*) FROM \(table)") == 0, "\(table)")
        }
        #expect(try await s.rows("SELECT count(*) FROM change_field WHERE object_kind='graphRule'") == 0)
        #expect(try await s.f.leftover(String(gone.id.dropFirst("entity:".count))) == nil)
        for set in sets { #expect(try await s.undo(set).state == .tombstone) }
        // Only one Jon Hale is left, so nothing has to be asked.
        #expect(try await s.f.linked(to: left.id) == [node, "meeting:\(other)"])
        #expect(try await s.rows("SELECT count(*) FROM pragma_foreign_key_check") == 0)
    }
}
