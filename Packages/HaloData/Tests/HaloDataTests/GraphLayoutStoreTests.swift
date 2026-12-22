import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphLayoutStoreTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func access(_ store: LocalStore, allowed: Bool = true) async throws -> GraphLayoutAccess {
        let presentation = await store.graphPresentationFence.presentationID
        return GraphLayoutAccess(
            scope: GraphEvidenceScope(notes: .all, meetings: .only([]), ownerIdentities: allowed),
            time: .during(nil), generation: try await store.vaultExportGeneration(),
            presentationID: try #require(presentation))
    }

    @Test func upgradeReopenAndCompareAndSwap() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let old = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: "v31-graph-meeting-roots")
        try await old.open()
        let id = try await old.createGraphIdentity(kind: .person, displayName: "Sam", at: date).identity.id
        await old.close()
        let store = fixture.store()
        try await store.open()
        let web = GraphLayoutPosition(id: id, x: 12, y: -3, pinned: false)
        let strata = GraphLayoutPosition(id: id, x: 4, y: nil, pinned: true)
        let first = try await store.checkpointGraphLayout(.web, positions: [web], access: access(store))
        let before = try await access(store)
        #expect(first == before.generation)
        let repeatWrite = try await store.checkpointGraphLayout(.web, positions: [web], access: before)
        #expect(repeatWrite == first)
        let pin = try await store.setGraphPin(.strata, position: strata, access: before, at: date)
        #expect(try await store.vaultExportGeneration() == pin.generation)
        await #expect(throws: StoreError.conflict) {
            try await store.checkpointGraphLayout(.web, positions: [web], access: before)
        }
        for _ in 0..<2 {
            await store.close()
            try await store.open()
            let current = try await access(store)
            #expect(try await store.graphLayout(.web, ids: [id], access: current) == [web])
            #expect(try await store.graphLayout(.strata, ids: [id], access: current) == [strata])
        }
        let free = GraphLayoutPosition(id: id, x: 4, y: nil, pinned: false)
        let moved = GraphLayoutPosition(id: id, x: 99, y: nil, pinned: false)
        _ = try await store.checkpointGraphLayout(.strata, positions: [moved], access: access(store))
        #expect(try await store.graphLayout(.strata, ids: [id], access: access(store)) == [strata])
        let unpin = try await store.setGraphPin(.strata, position: free, access: access(store), at: date)
        _ = try await store.checkpointGraphLayout(.strata, positions: [moved], access: access(store))
        let undo = try await store.undoChangeSet(id: unpin.changeSetID, at: date)
        #expect(try await store.graphLayout(.strata, ids: [id], access: access(store)) == [strata])
        _ = try await store.undoChangeSet(id: #require(undo.recordedChangeSetID), at: date)
        #expect(try await store.graphLayout(.strata, ids: [id], access: access(store)) == [moved])
        let conflict = try await store.undoChangeSet(id: pin.changeSetID, at: date)
        #expect(conflict.keptFields == ["pin"])
        await store.close()
    }

    @Test func rejectsInvalidDeniedAndCancelledWrites() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.createGraphIdentity(kind: .person, displayName: "Sam", at: date).identity.id
        let current = try await access(store)
        let valid = GraphLayoutPosition(id: id, x: 0, y: 1, pinned: true)
        for value in [Double.nan, .infinity, -.infinity, 1e10] {
            let invalid = GraphLayoutPosition(id: id, x: value, y: 1, pinned: true)
            await #expect(throws: StoreError.conflict) {
                try await store.setGraphPin(.web, position: invalid, access: current, at: date)
            }
        }
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(.strata, position: valid, access: current, at: date)
        }
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(.web, position: valid, access: access(store, allowed: false), at: date)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.setGraphPin(.web, position: valid, access: current, at: date)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await store.graphLayout(.web, ids: [id], access: current).isEmpty)
        await store.close()
    }

    @Test func evidenceAndNodeRetirementEraseUndo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let target = try await store.createNote(title: "Plan", body: "Rail", at: date)
        let source = try await store.createNote(title: "Journal", body: "See [[Plan]]", at: date)
        let key = NoteGraph.noteKey(target)
        let position = GraphLayoutPosition(id: key, x: 23, y: 35, pinned: true)
        let first = try await store.setGraphPin(.web, position: position, access: access(store), at: date)
        try await store.reindexNote(id: source)
        #expect(try await store.graphLayout(.web, ids: [key], access: access(store)) == [position])
        let edit = date.addingTimeInterval(60)
        try await store.commitNote(id: source, title: "Journal", body: "Still [[Plan]]", author: .owner, at: edit)
        let stale = try await access(store)
        try await store.removeNoteHistory(id: source)
        await #expect(throws: StoreError.conflict) {
            try await store.setGraphPin(.web, position: position, access: stale, at: edit)
        }
        #expect(try await store.graphLayout(.web, ids: [key], access: access(store)).isEmpty)
        let second = try await store.setGraphPin(.web, position: position, access: access(store), at: edit)
        try await store.deleteNoteNow(id: target)
        for set in [first.changeSetID, second.changeSetID] {
            let result = try await store.undoChangeSet(id: set, at: date)
            #expect(result.state == .tombstone)
        }
        let count = try await store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql:
                    "SELECT (SELECT count(*) FROM graph_layout)+count(*) FROM change_field WHERE object_kind='graphPin'"
            )
        }
        #expect(count == 0)
        await store.close()
    }

    private func rows(_ store: LocalStore, _ table: String) async throws -> [String] {
        try await store.withDatabase { db in
            let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('\(table)')")
            let line = columns.map { "quote(\"\($0)\")" }.joined(separator: "||'|'||")
            return try String.fetchAll(db, sql: "SELECT \(line) FROM \"\(table)\" ORDER BY 1")
        }
    }

    /// Settings › Privacy › Reset Pinned Positions: every pin of both layouts goes in one change, Undo brings back
    /// each place, and nothing else in the library moves.
    @Test func resetUnpinsEverythingInOneUndoableChange() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let plan = NoteGraph.noteKey(try await store.createNote(title: "Plan", body: "Rail", at: date))
        let journal = NoteGraph.noteKey(try await store.createNote(title: "Journal", body: "[[Plan]]", at: date))
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: date).identity.id
        _ = try await store.saveGraphNamedView(
            GraphNamedViewSettings(
                name: "Everything", range: .all, asOf: nil, tagPaths: [], layout: .web, mode: .canvas),
            generation: store.vaultExportGeneration(), at: date)
        let web = GraphLayoutPosition(id: plan, x: 12, y: -3, pinned: true)
        let strata = GraphLayoutPosition(id: plan, x: 40, y: nil, pinned: true)
        let other = GraphLayoutPosition(id: person, x: -7, y: 8, pinned: true)
        let automatic = GraphLayoutPosition(id: journal, x: 90, y: 91, pinned: false)
        _ = try await store.setGraphPin(.web, position: web, access: access(store), at: date)
        _ = try await store.setGraphPin(.strata, position: strata, access: access(store), at: date)
        _ = try await store.setGraphPin(.web, position: other, access: access(store), at: date)
        _ = try await store.checkpointGraphLayout(.web, positions: [automatic], access: access(store))
        let kept = ["graph_node", "edge", "edge_evidence", "entity", "note", "note_version", "graph_named_view"]
        var before: [String: [String]] = [:]
        for table in kept { before[table] = try await rows(store, table) }

        let reset = try await store.resetGraphPins(at: date.addingTimeInterval(1))
        #expect(reset.pins == 3)
        let change = try #require(reset.changeSetID)
        let ids: Set = [plan, journal, person]
        #expect(try await store.graphLayout(.web, ids: ids, access: access(store)).isEmpty)
        #expect(try await store.graphLayout(.strata, ids: ids, access: access(store)).isEmpty)
        for table in kept { #expect(try await rows(store, table) == before[table], "\(table)") }
        let views = try await store.graphNamedViews(generation: store.vaultExportGeneration())
        #expect(views.map(\.settings.name) == ["Everything"])
        let steps = try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT message_key FROM change_set ORDER BY seq DESC LIMIT 1")
        }
        #expect(steps == ["graph.pinReset"])
        #expect(try await store.changeMessage(id: change) == "Reset the pinned positions in the Graph")

        // The Graph settles again before Undo. A pin comes back over the place Halo chose meanwhile.
        let settled = GraphLayoutPosition(id: plan, x: 1, y: 1, pinned: false)
        _ = try await store.checkpointGraphLayout(.web, positions: [settled], access: access(store))
        #expect(try await store.graphLayout(.web, ids: ids, access: access(store)) == [settled])
        let undo = try await store.undoChangeSet(id: change, at: date.addingTimeInterval(2))
        #expect(undo.keptFields.isEmpty && undo.state == .undone)
        #expect(
            try await store.changeMessage(id: #require(undo.recordedChangeSetID))
                == "Put back pinned positions in the Graph")
        #expect(ChangeMessage.undoName(forKey: "graph.pinReset") == "Reset Pinned Positions")
        #expect(ChangeMessage.undoName(forKey: "graph.pinRestore") == "Put Back Pinned Positions")
        #expect(Set(try await store.graphLayout(.web, ids: ids, access: access(store)).map(\.id)) == [plan, person])
        #expect(try await store.graphLayout(.web, ids: [plan], access: access(store)) == [web])
        #expect(try await store.graphLayout(.web, ids: [person], access: access(store)) == [other])
        #expect(try await store.graphLayout(.strata, ids: ids, access: access(store)) == [strata])

        // Redo is the inverse of the inverse, and the whole reset travels together each time. The item that settled
        // meanwhile goes back to that place, unpinned.
        let redo = try await store.undoChangeSet(
            id: #require(undo.recordedChangeSetID), at: date.addingTimeInterval(3))
        #expect(redo.keptFields.isEmpty)
        #expect(try await store.graphLayout(.web, ids: ids, access: access(store)) == [settled])
        #expect(try await store.graphLayout(.strata, ids: ids, access: access(store)).isEmpty)
        _ = try await store.undoChangeSet(id: #require(redo.recordedChangeSetID), at: date.addingTimeInterval(4))
        #expect(try await store.graphLayout(.strata, ids: ids, access: access(store)) == [strata])
        #expect(try await store.withDatabase { try Row.fetchAll($0, sql: "PRAGMA foreign_key_check").isEmpty })
        await store.close()
    }

    /// An older pin's own Undo survives a reset, a pin placed after the reset is kept by its Undo, and a purged item
    /// takes its places out of the change that holds them.
    @Test func resetKeepsOtherUndoStepsAndYieldsToPurge() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let first = try await store.createNote(title: "Plan", body: "Rail", at: date)
        let second = try await store.createNote(title: "Later", body: "Bridge", at: date)
        let (plan, later) = (NoteGraph.noteKey(first), NoteGraph.noteKey(second))
        func pin(_ id: String, _ x: Double) -> GraphLayoutPosition { .init(id: id, x: x, y: 0, pinned: true) }
        // Pinned and unpinned again before the reset: only its own history refers to it.
        _ = try await store.setGraphPin(.web, position: pin(plan, 5), access: access(store), at: date)
        let unpin = try await store.setGraphPin(
            .web, position: .init(id: plan, x: 5, y: 0, pinned: false), access: access(store), at: date)
        let nothing = try await store.resetGraphPins(at: date)
        #expect(nothing.changeSetID == nil && nothing.pins == 0)
        _ = try await store.setGraphPin(.web, position: pin(later, 9), access: access(store), at: date)
        let reset = try await store.resetGraphPins(at: date)
        #expect(reset.pins == 1)
        #expect(try await store.graphLayout(.web, ids: [plan, later], access: access(store)).isEmpty)
        #expect(try await store.undoChangeSet(id: unpin.changeSetID, at: date).keptFields.isEmpty)
        #expect(try await store.graphLayout(.web, ids: [plan], access: access(store)) == [pin(plan, 5)])

        _ = try await store.setGraphPin(.web, position: pin(later, 30), access: access(store), at: date)
        let late = try await store.undoChangeSet(id: #require(reset.changeSetID), at: date)
        #expect(late.keptFields == ["pin"] && late.recordedChangeSetID == nil)
        #expect(try await store.graphLayout(.web, ids: [later], access: access(store)) == [pin(later, 30)])

        let again = try await store.resetGraphPins(at: date)
        #expect(again.pins == 2)
        try await store.deleteNoteNow(id: first)
        #expect(try await store.undoChangeSet(id: #require(again.changeSetID), at: date).state == .undone)
        #expect(try await store.graphLayout(.web, ids: [plan, later], access: access(store)) == [pin(later, 30)])
        let left = try await store.withDatabase { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT count(*) FROM change_field f WHERE object_kind='graphPin'
                    AND NOT EXISTS (SELECT 1 FROM graph_layout l WHERE l.id=f.object_id)
                    """)
        }
        #expect(left == 0)
        await store.close()
    }

    /// Erasing a note after the reset withdraws the places its proof led to, and those alone. Undo and Redo still move
    /// every other pin.
    @Test func resetIsStillUndoneAfterANoteThatLinkedToOnePinIsErased() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        await store.setNoteIndexer(FakeNoteIndexer())
        let plan = NoteGraph.noteKey(try await store.createNote(title: "Plan", body: "Rail", at: date))
        let budget = NoteGraph.noteKey(try await store.createNote(title: "Budget", body: "Bridge", at: date))
        let jon = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: date).identity
        let journal = try await store.createNote(title: "Journal", body: "[[Plan]]", at: date)
        let ids: Set = [plan, budget, jon.id]
        for (x, id) in [plan, budget, jon.id].enumerated() {
            _ = try await store.setGraphPin(
                .web, position: .init(id: id, x: Double(x), y: 2, pinned: true), access: access(store), at: date)
        }
        let kept = try await store.graphLayout(.web, ids: [budget, jon.id], access: access(store))
        #expect(kept.count == 2)
        let reset = try #require(try await store.resetGraphPins(at: date.addingTimeInterval(1)).changeSetID)
        try await store.deleteNoteNow(id: journal)

        let undo = try await store.undoChangeSet(id: reset, at: date.addingTimeInterval(2))
        #expect(undo.state == .undone)
        #expect(try await store.graphLayout(.web, ids: [plan], access: access(store)).isEmpty)
        for pin in kept { #expect(try await store.graphLayout(.web, ids: [pin.id], access: access(store)) == [pin]) }
        let redo = try await store.undoChangeSet(
            id: #require(undo.recordedChangeSetID), at: date.addingTimeInterval(3))
        #expect(redo.state == .undone)
        #expect(try await store.graphLayout(.web, ids: ids, access: access(store)).isEmpty)

        // With its last place withdrawn, the reset has nothing to bring back.
        let again = try #require(redo.recordedChangeSetID)
        try await store.deleteNoteNow(id: String(budget.dropFirst("note:".count)))
        try await store.forgetGraphIdentity(id: jon.id, expectedRevision: jon.revision, at: date)
        #expect(try await store.undoChangeSet(id: again, at: date.addingTimeInterval(4)).state == .tombstone)
        await store.close()
    }

    /// A closed library reports. It never unpins half of the items.
    @Test func resetOnAClosedLibraryChangesNothing() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await store.createGraphIdentity(kind: .person, displayName: "Jon", at: date).identity.id
        let pin = GraphLayoutPosition(id: id, x: 3, y: 4, pinned: true)
        _ = try await store.setGraphPin(.web, position: pin, access: access(store), at: date)
        await store.close()
        await #expect(throws: StoreError.notOpen) { _ = try await store.resetGraphPins(at: date) }
        try await store.open()
        #expect(try await store.graphLayout(.web, ids: [id], access: access(store)) == [pin])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.resetGraphPins(at: date).pins
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(try await store.graphLayout(.web, ids: [id], access: access(store)) == [pin])
        await store.close()
    }
}
