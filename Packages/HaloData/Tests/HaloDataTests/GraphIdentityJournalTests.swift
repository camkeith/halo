import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphIdentityJournalTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let ownerScope = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: true)

    @Test func rosterMatchesIndividualCurrentAndAsOfReads() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let first = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start).identity
        let second = try await store.createGraphIdentity(kind: .person, displayName: "Pat Lee", at: start).identity
        let hidden = try await store.createGraphIdentity(kind: .person, displayName: "Jane Lee", at: start).identity
        _ = try await store.createGraphIdentity(kind: .company, displayName: "Sam Li", at: start)
        let rename = start.addingTimeInterval(1)
        _ = try await store.renameGraphIdentity(
            id: first.id, expectedRevision: first.revision, to: "Sam Lee", at: rename)
        _ = try await store.trashGraphIdentity(id: hidden.id, expectedRevision: hidden.revision, at: rename)
        let removed = try await store.trashGraphIdentity(id: second.id, expectedRevision: second.revision, at: rename)
        let restore = start.addingTimeInterval(2)
        _ = try await store.restoreGraphIdentity(
            id: second.id, expectedRevision: removed.identity.revision, at: restore)
        let late = try await store.createGraphIdentity(kind: .person, displayName: "Sam Lee", at: restore).identity
        let ids = [first.id, second.id, hidden.id, late.id].sorted()
        let instants: [Date?] = [nil, start.addingTimeInterval(-1), start, rename, restore]
        for instant in instants {
            try await store.withDatabase { db in
                let expected = try ids.compactMap {
                    try GraphIdentityJournal.visibleOwner(db, nodeKey: $0, asOf: instant)
                }
                let roster = try GraphIdentityJournal.visibleOwners(
                    db, kind: .person, asOf: instant, mayProceed: { true })
                #expect(roster == expected)
            }
        }
    }

    @Test func retentionWithdrawsOnlyAtTheExactIdentityDeadlineAndEmptyTrashPurgesTheRest() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start)
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Juniper", at: start)
        let note = try await store.createNote(title: "Plan", body: "Sam Li", at: start)
        let hidden = start.addingTimeInterval(0.5)
        let first = try await store.trashGraphIdentity(
            id: person.identity.id, expectedRevision: person.identity.revision, at: hidden)
        let second = try await store.trashGraphIdentity(
            id: company.identity.id, expectedRevision: company.identity.revision, at: hidden.addingTimeInterval(1))
        let deadline = hidden.addingTimeInterval(StoreTime.retentionSeconds)
        let original = await store.graphPresentationFence.presentationID
        try await store.runRetention(at: deadline.addingTimeInterval(-0.001))
        let before = await store.graphPresentationFence.presentationID
        #expect(before == original)
        #expect(try await store.trashedGraphIdentities().count == 2)
        try await store.runRetention(at: deadline)
        let after = await store.graphPresentationFence.presentationID
        #expect(after != nil && after != before)
        let remaining = try await store.trashedGraphIdentities()
        #expect(remaining.map(\.identity) == [second.identity])
        try await store.emptyTrash()
        #expect(try await store.trashedGraphIdentities().isEmpty)
        #expect(try await store.noteBody(id: note) == "Sam Li")
        for set in [first.changeSetID, second.changeSetID] {
            let undo = try await store.undoChangeSet(id: set, at: deadline.addingTimeInterval(2))
            #expect(undo.state == .tombstone)
        }
    }

    @Test func eraseRetiresOnlyTheTrashedOwnerAndTombstonesUndo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start)
        let other = try await store.createGraphIdentity(kind: .person, displayName: "Pat Lee", at: start)
        let id = person.identity.id
        let note = try await store.createNote(title: "Plan", body: "Sam Li", at: start)
        let snapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(snapshot, matches: [GraphNoteMentionMatch(personID: id, range: 0..<6)])
        let trash = try await store.trashGraphIdentity(
            id: id, expectedRevision: person.identity.revision, at: start.addingTimeInterval(1))
        let restore = try await store.restoreGraphIdentity(
            id: id, expectedRevision: trash.identity.revision, at: start.addingTimeInterval(2))
        let retrash = try await store.trashGraphIdentity(
            id: id, expectedRevision: restore.identity.revision, at: start.addingTimeInterval(3))
        await #expect(throws: StoreError.conflict) {
            try await store.deleteGraphIdentityNow(id: id, expectedRevision: trash.identity.revision)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.emptyTrash(confirmingGraphIdentities: [id: trash.identity.revision])
        }
        #expect(try await store.trashedGraphIdentities().first?.identity == retrash.identity)
        let original = await store.graphPresentationFence.presentationID
        try await store.deleteGraphIdentityNow(id: id, expectedRevision: retrash.identity.revision)
        let finished = await store.graphPresentationFence.presentationID
        #expect(finished != nil && finished != original)
        #expect(try await store.trashedGraphIdentities().isEmpty)
        #expect(try await store.noteBody(id: note) == snapshot.body)
        #expect(try await store.ownerGraphIdentity(id: other.identity.id) == other.identity)
        let edits = [person.changeSetID, trash.changeSetID, restore.changeSetID, retrash.changeSetID]
        for set in edits {
            let undo = try await store.undoChangeSet(id: set, at: start.addingTimeInterval(4))
            #expect(undo.state == .tombstone && undo.recordedChangeSetID == nil)
        }
        try await store.withDatabase { db throws in
            #expect(try String.fetchAll(db, sql: "SELECT node_key FROM entity") == [other.identity.id])
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM mention") == 0)
            #expect(
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM change_field WHERE change_set_id IN (?,?,?,?)",
                    arguments: StatementArguments(edits)) == 0)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.deleteGraphIdentityNow(id: id, expectedRevision: retrash.identity.revision)
        }
    }

    @Test func eraseRefusesToRetireADependentEntity() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start)
        let other = try await store.createGraphIdentity(kind: .company, displayName: "Juniper", at: start)
        let id = person.identity.id
        let trash = try await store.trashGraphIdentity(
            id: id, expectedRevision: person.identity.revision, at: start.addingTimeInterval(1))
        try await store.withWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO graph_dependency
                    SELECT e.lineage_id,m.id FROM entity e CROSS JOIN graph_membership m
                    WHERE e.node_key=? AND m.revision=?
                    """, arguments: [other.identity.id, person.changeSetID])
        }
        await #expect(throws: StoreError.conflict) {
            try await store.deleteGraphIdentityNow(id: id, expectedRevision: trash.identity.revision)
        }
        try await store.runRetention(at: start.addingTimeInterval(StoreTime.retentionSeconds + 2))
        await #expect(throws: StoreError.conflict) {
            try await store.emptyTrash()
        }
        #expect(try await store.trashedGraphIdentities().first?.identity == trash.identity)
        try await store.withDatabase { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM entity") == 2)
        }
    }

    @Test func trashWithdrawsMentionsWithoutDeletingTheSource() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start)
        let id = person.identity.id
        let note = try await store.createNote(title: "Plan", body: "Sam Li", at: start)
        let snapshot = try #require(try await store.snapshotGraphNoteMentions(id: note))
        try await store.publishGraphNoteMentions(snapshot, matches: [GraphNoteMentionMatch(personID: id, range: 0..<6)])
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let query = GraphNeighborQuery(nodeID: id, scope: scope, time: .during(nil), includeMentions: true)
        let rows = try await store.graphTimeline(query).rows
        let evidence = try #require(rows.first?.evidenceID)
        let hiddenAt = start.addingTimeInterval(1)
        let original = await store.graphPresentationFence.presentationID
        let trash = try await store.trashGraphIdentity(id: id, expectedRevision: person.identity.revision, at: hiddenAt)
        let withdrawn = await store.graphPresentationFence.presentationID
        #expect(withdrawn != nil && withdrawn != original)
        #expect(try await store.ownerGraphIdentity(id: id) == nil)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: start) == nil)
        #expect(try await store.graphNode(id: id, scope: scope, time: .asOf(start)) == nil)
        #expect(try await store.graphEvidence(id: evidence, scope: scope, time: .during(nil)) == nil)
        #expect(try await store.graphTimeline(query).rows.isEmpty)
        let source = try #require(try await store.snapshotGraphNoteMentions(id: note))
        #expect(source.versionID == snapshot.versionID && source.body == snapshot.body)
        #expect(!source.people.contains { $0.id == id })

        let restore = try await store.restoreGraphIdentity(
            id: id, expectedRevision: trash.identity.revision, at: start.addingTimeInterval(2))
        let restored = await store.graphPresentationFence.presentationID
        #expect(restored == withdrawn)
        #expect(restore.identity.id == id && restore.identity.displayName == person.identity.displayName)
        #expect(restore.identity.revision != person.identity.revision)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: start) == person.identity)
        #expect(try await store.graphNode(id: id, scope: scope, time: .asOf(hiddenAt)) == nil)
        #expect(try await store.graphTimeline(query).rows == rows)
    }

    @Test func companyTrashChecksRevisionTimeAndDirectionAcrossUndoRedo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Juniper", at: start)
        let id = company.identity.id
        let revision = company.identity.revision
        let trash = try await store.trashGraphIdentity(
            id: id, expectedRevision: revision, at: start.addingTimeInterval(1))
        let hidden = trash.identity.revision
        let later = start.addingTimeInterval(2)
        await #expect(throws: StoreError.conflict) {
            try await store.restoreGraphIdentity(id: id, expectedRevision: hidden, at: start)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.restoreGraphIdentity(id: id, expectedRevision: revision, at: later)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.trashGraphIdentity(id: id, expectedRevision: hidden, at: later)
        }
        let undo = try await store.undoChangeSet(id: trash.changeSetID, at: later)
        #expect(try await store.trashedGraphIdentities().isEmpty)
        #expect(try await store.ownerGraphIdentity(id: id) == company.identity)
        let redo = try #require(undo.recordedChangeSetID)
        _ = try await store.undoChangeSet(id: redo, at: start.addingTimeInterval(3))
        #expect(try await store.ownerGraphIdentity(id: id) == nil)
        let listed = try await store.trashedGraphIdentities()
        #expect(listed == [TrashedGraphIdentity(identity: trash.identity, trashedAt: start.addingTimeInterval(1))])
        let restored = try await store.restoreGraphIdentity(
            id: id, expectedRevision: hidden, at: start.addingTimeInterval(4))
        await #expect(throws: StoreError.conflict) {
            try await store.restoreGraphIdentity(
                id: id, expectedRevision: restored.identity.revision, at: start.addingTimeInterval(5))
        }
        #expect(try await store.trashedGraphIdentities().isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.deleteGraphIdentityNow(id: id, expectedRevision: restored.identity.revision)
        }
        #expect(try await store.ownerGraphIdentity(id: id) == restored.identity)
    }

    @Test func anOwnerCanCreateADuplicateNameWithoutMergingIdentities() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        let person = try await store.createGraphIdentity(kind: .person, displayName: " Pat ", at: start)
        let second = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: start)
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Juniper", at: start)
        #expect(person.identity.id != second.identity.id && person.identity.id != company.identity.id)
        #expect(person.identity.displayName == "Pat")
        #expect(try await store.vaultRecoveryStatus() == .unconfirmedWithPendingKey)
        #expect(
            try await store.graphNode(id: person.identity.id, scope: ownerScope, time: .during(nil))?.kind
                == .person)
        #expect(
            try await store.graphNode(id: company.identity.id, scope: ownerScope, time: .during(nil))?.kind
                == .organization)
        let sourcesOnly = GraphEvidenceScope(notes: .all, meetings: .all)
        #expect(
            try await store.graphNode(id: person.identity.id, scope: sourcesOnly, time: .during(nil)) == nil)
        #expect(
            try await store.ownerGraphIdentity(id: person.identity.id, asOf: start.addingTimeInterval(-0.001)) == nil)
        let fields = try await store.withDatabase { db in
            try String.fetchAll(
                db, sql: "SELECT message_refs FROM change_set WHERE message_key='graph.identity.create' ORDER BY seq")
        }
        #expect(fields.count == 3)
        #expect(try await store.changeMessage(id: person.changeSetID) == "Added a person or company")
        #expect(fields.allSatisfy { !$0.contains("Pat") && !$0.contains("Juniper") })
        await #expect(throws: StoreError.invalidText) {
            try await store.createGraphIdentity(kind: .person, displayName: "Pat＠example.org", at: start)
        }
    }

    @Test func historicalReadsAndUndoRedoPreserveExactRevisionTransitions() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let create = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: start)
        let id = create.identity.id
        let editedAt = start.addingTimeInterval(0.25)
        let rename = try #require(
            try await store.renameGraphIdentity(
                id: id, expectedRevision: create.identity.revision, to: "Patricia", at: editedAt))
        #expect(rename.identity.revision != create.identity.revision)
        #expect(
            try await store.ownerGraphIdentity(id: id, asOf: editedAt.addingTimeInterval(-0.001)) == create.identity)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: editedAt) == rename.identity)
        #expect(try await store.graphNode(id: id, scope: ownerScope, time: .asOf(start))?.title == "Pat")

        let revertedAt = start.addingTimeInterval(0.5)
        let reverted = try await store.undoChangeSet(id: rename.changeSetID, at: revertedAt)
        let redo = try #require(reverted.recordedChangeSetID)
        #expect(reverted.keptFields.isEmpty)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: revertedAt) == create.identity)
        #expect(
            try await store.ownerGraphIdentity(id: id, asOf: revertedAt.addingTimeInterval(-0.001)) == rename.identity)
        _ = try await store.undoChangeSet(id: redo, at: start.addingTimeInterval(0.75))
        #expect(try await store.ownerGraphIdentity(id: id) == rename.identity)
        await store.close()
        try await store.open()
        #expect(try await store.ownerGraphIdentity(id: id, asOf: editedAt) == rename.identity)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: revertedAt) == create.identity)
    }

    @Test func undoCreationHidesTheRecordAndRedoRestoresTheSameIdentity() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let create = try await store.createGraphIdentity(kind: .company, displayName: "Juniper", at: start)
        let id = create.identity.id
        let hiddenAt = start.addingTimeInterval(0.25)
        let result = try await store.undoChangeSet(id: create.changeSetID, at: hiddenAt)
        try await store.emptyTrash()
        #expect(try await store.trashedGraphIdentities().isEmpty)
        let redo = try #require(result.recordedChangeSetID)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: start) == nil)
        #expect(try await store.graphNode(id: id, scope: ownerScope, time: .during(nil)) == nil)
        _ = try await store.undoChangeSet(id: redo, at: start.addingTimeInterval(0.5))
        #expect(try await store.ownerGraphIdentity(id: id) == create.identity)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: hiddenAt) == nil)
        #expect(try await store.ownerGraphIdentity(id: id, asOf: start) == create.identity)
    }

    @Test(.timeLimit(.minutes(1))) func liveDetailsFollowStackedUndoAndRedo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let creation = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: start)
        let id = creation.identity.id
        let updates = try await store.observeOwnerGraphIdentity(id: id)
        var detail = updates.makeAsyncIterator()
        #expect(try await detail.next() == .some(creation.identity))

        let rename = try #require(
            try await store.renameGraphIdentity(
                id: id, expectedRevision: creation.identity.revision, to: "Patricia", at: start.addingTimeInterval(1)))
        #expect(try await detail.next() == .some(rename.identity))
        #expect(try await store.changeMessage(id: rename.changeSetID) == "Renamed a person or company")

        let undoRename = try await store.undoChangeSet(id: rename.changeSetID, at: start.addingTimeInterval(2))
        #expect(try await detail.next() == .some(creation.identity))
        let undoCreate = try await store.undoChangeSet(id: creation.changeSetID, at: start.addingTimeInterval(3))
        #expect(try await detail.next() == .some(nil))

        let redoCreate = try #require(undoCreate.recordedChangeSetID)
        _ = try await store.undoChangeSet(id: redoCreate, at: start.addingTimeInterval(4))
        #expect(try await detail.next() == .some(creation.identity))
        let redoRename = try #require(undoRename.recordedChangeSetID)
        _ = try await store.undoChangeSet(id: redoRename, at: start.addingTimeInterval(5))
        #expect(try await detail.next() == .some(rename.identity))
    }

    @Test func staleEditsAndUndoOfARepeatedNameKeepTheLaterRevision() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let create = try await store.createGraphIdentity(kind: .person, displayName: "Pat", at: start)
        let id = create.identity.id
        let first = try #require(
            try await store.renameGraphIdentity(
                id: id, expectedRevision: create.identity.revision, to: "Patricia", at: start.addingTimeInterval(1)))
        await #expect(throws: StoreError.conflict) {
            try await store.renameGraphIdentity(
                id: id, expectedRevision: create.identity.revision, to: "Other", at: start.addingTimeInterval(2))
        }
        let second = try #require(
            try await store.renameGraphIdentity(
                id: id, expectedRevision: first.identity.revision, to: "Pat", at: start.addingTimeInterval(3)))
        let last = try #require(
            try await store.renameGraphIdentity(
                id: id, expectedRevision: second.identity.revision, to: "Patricia", at: start.addingTimeInterval(4)))
        let undo = try await store.undoChangeSet(id: first.changeSetID, at: start.addingTimeInterval(5))
        #expect(undo.keptFields == ["state"] && undo.recordedChangeSetID == nil)
        #expect(try await store.ownerGraphIdentity(id: id) == last.identity)
    }
}
