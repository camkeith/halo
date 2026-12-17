import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphAliasJournalTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: true)

    @Test func normalizedAliasesRemainScopedAndAmbiguous() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.createGraphIdentity(kind: .person, displayName: "Sam Lee", at: start).identity
        let second = try await store.createGraphIdentity(kind: .person, displayName: "Sam Kim", at: start).identity
        let one = try await store.confirmGraphAlias("Sám", for: first, at: start)
        await #expect(throws: StoreError.conflict) {
            try await store.confirmGraphAlias("SAM", for: first, at: start)
        }
        let two = try await store.confirmGraphAlias("Sam", for: second, at: start)
        let ids: Set<String> = [first.id, second.id]
        let both = try await store.graphAliases(for: ids, scope: scope, time: .during(nil))
        #expect(both.count == 2 && both.contains(one) && both.contains(two))
        let narrowed = try await store.graphAliases(for: [second.id], scope: scope, time: .during(nil))
        #expect(narrowed == [two])
        let denied = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: false)
        let hidden = try await store.graphAliases(for: ids, scope: denied, time: .during(nil))
        #expect(hidden.isEmpty)
        _ = try await store.renameGraphIdentity(id: first.id, expectedRevision: first.revision, to: "Lee", at: start)
        await #expect(throws: StoreError.conflict) {
            try await store.removeGraphAlias(one, from: first, at: start)
        }
    }

    @Test func consecutiveUndoRedoRestoresLogicalStateWithFreshReceipts() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "Sam Lee", at: start).identity
        let alias = try await store.confirmGraphAlias("Sam", for: owner, at: start)
        let remove = try await store.removeGraphAlias(alias, from: owner, at: start)
        let undoRemove = try await store.undoChangeSet(id: remove, at: start)
        let restored = try #require(undoRemove.recordedChangeSetID)
        let first = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(first.map(\.revision) == [restored])
        let undoAdd = try await store.undoChangeSet(id: alias.revision, at: start)
        let hidden = try #require(undoAdd.recordedChangeSetID)
        let second = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(second.isEmpty)
        let redoAdd = try await store.undoChangeSet(id: hidden, at: start)
        let visible = try #require(redoAdd.recordedChangeSetID)
        let third = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(third.map(\.revision) == [visible])
        let redoRemove = try await store.undoChangeSet(id: restored, at: start)
        #expect(redoRemove.recordedChangeSetID != nil)
        let fourth = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(fourth.isEmpty)
        let sameTime = try await store.graphAliases(
            for: [owner.id], scope: scope, time: .during(DateInterval(start: start, duration: 1)))
        #expect(sameTime.isEmpty)
    }

    @Test func reconfirmRestoresEarlierSpellingOnlyThroughUndo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "Sam Lee", at: start).identity
        let first = try await store.confirmGraphAlias("Sám", for: owner, at: start)
        let remove = try await store.removeGraphAlias(first, from: owner, at: start)
        let second = try await store.confirmGraphAlias("SAM", for: owner, at: start)
        #expect(second.id == first.id && second.revision != first.revision && second.spelling == "SAM")
        await #expect(throws: StoreError.conflict) {
            try await store.removeGraphAlias(first, from: owner, at: start)
        }
        let undo = try await store.undoChangeSet(id: second.revision, at: start)
        let redo = try #require(undo.recordedChangeSetID)
        let restore = try await store.undoChangeSet(id: remove, at: start)
        let inverse = try #require(restore.recordedChangeSetID)
        let earlier = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(earlier.map(\.spelling) == ["Sám"])
        _ = try await store.undoChangeSet(id: inverse, at: start)
        _ = try await store.undoChangeSet(id: redo, at: start)
        let later = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(later.map(\.spelling) == ["SAM"])
    }

    @Test func duringOnlyMatchesWhenTheOwnerWasVisible() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "Sam Lee", at: start).identity
        let alias = try await store.confirmGraphAlias("Sam", for: owner, at: start)
        let trashTime = start.addingTimeInterval(1)
        let restoreTime = start.addingTimeInterval(2)
        let trash = try await store.trashGraphIdentity(id: owner.id, expectedRevision: owner.revision, at: trashTime)
        _ = try await store.restoreGraphIdentity(
            id: owner.id, expectedRevision: trash.identity.revision, at: restoreTime)
        let windows = [
            (DateInterval(start: start, end: trashTime), true),
            (DateInterval(start: trashTime, end: restoreTime), false),
            (DateInterval(start: restoreTime, duration: 1), true),
        ]
        for (range, expected) in windows {
            let aliases = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(range))
            #expect(aliases == (expected ? [alias] : []))
        }
    }

    @Test func aliasChronologyAndPurgeIncludeInverseChanges() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let owner = try await store.createGraphIdentity(kind: .company, displayName: "Halo Inc", at: start).identity
        let add = start.addingTimeInterval(1)
        let end = start.addingTimeInterval(2)
        let alias = try await store.confirmGraphAlias("Halo", for: owner, at: add)
        await #expect(throws: StoreError.conflict) {
            try await store.removeGraphAlias(alias, from: owner, at: start)
        }
        let remove = try await store.removeGraphAlias(alias, from: owner, at: end)
        let historical = try await store.graphAliases(for: [owner.id], scope: scope, time: .asOf(add))
        let ended = try await store.graphAliases(for: [owner.id], scope: scope, time: .asOf(end))
        #expect(historical == [alias] && ended.isEmpty)
        let windows = [
            (DateInterval(start: start, end: add), false),
            (DateInterval(start: add, end: end), true),
            (DateInterval(start: end, duration: 1), false),
            (DateInterval(start: add, duration: 0), false),
            (DateInterval(start: add.addingTimeInterval(-0.0005), duration: 0.001), true),
        ]
        for (range, expected) in windows {
            let aliases = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(range))
            #expect(aliases == (expected ? [alias] : []))
        }
        let undo = try await store.undoChangeSet(id: remove, at: end)
        let inverse = try #require(undo.recordedChangeSetID)
        await #expect(throws: StoreError.conflict) {
            try await store.removeGraphAlias(alias, from: owner, at: end)
        }
        let trash = try await store.trashGraphIdentity(id: owner.id, expectedRevision: owner.revision, at: end).identity
        let hidden = try await store.graphAliases(for: [owner.id], scope: scope, time: .asOf(add))
        #expect(hidden.isEmpty)
        let restored = try await store.restoreGraphIdentity(id: owner.id, expectedRevision: trash.revision, at: end)
            .identity
        let visible = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(visible.map(\.revision) == [inverse])
        let redo = try await store.undoChangeSet(id: inverse, at: end)
        let last = try #require(redo.recordedChangeSetID)
        let removed = try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
        #expect(removed.isEmpty)
        let active = try await store.confirmGraphAlias("HALO", for: restored, at: end)
        let finalTrash = try await store.trashGraphIdentity(id: owner.id, expectedRevision: restored.revision, at: end)
        try await store.deleteGraphIdentityNow(id: owner.id, expectedRevision: finalTrash.identity.revision)
        for id in [alias.revision, remove, inverse, last, active.revision] {
            let result = try await store.undoChangeSet(id: id, at: end)
            #expect(result.state == .tombstone)
        }
        let remaining = try await store.read { db in
            try [
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM graph_alias_revision"),
                Int.fetchOne(db, sql: "SELECT COUNT(*) FROM entity_alias"),
                Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM change_field WHERE object_kind=?",
                    arguments: [GraphAliasJournal.objectKind]),
            ]
        }
        #expect(remaining == [0, 0, 0])
    }
}
