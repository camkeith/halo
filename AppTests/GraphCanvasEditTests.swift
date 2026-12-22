import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

/// What the Graph canvas may write (add-graph-view D4, O11). It pins and unpins one position through the layout store,
/// journaled, checked against the library's generation and refused once its page is retired. It never adds, edits, ends
/// or removes a relationship, and settling a picture is not an edit. `GraphCanvasHostedTests` covers the same rules
/// for the pointer and the keyboard on a real display.
@Suite(.timeLimit(.minutes(1))) @MainActor struct GraphCanvasEditTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let request = GraphSectionModel.Request(
        query: "", tagPaths: [], includeNotes: true, includeMeetings: false, ownerIdentities: true,
        calendar: .current, time: .during(nil))

    /// Two linked notes, and Jon Rivera who works at Northwind.
    private func library() async throws -> (fixture: LibraryTestStore, edit: GraphRelationshipEdit) {
        let fixture = try await LibraryTestStore()
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: start).identity
        let company = try await store.createGraphIdentity(kind: .company, displayName: "Northwind", at: start)
            .identity
        let edit = try await store.createWorksAt(
            person: person, company: company, start: .init(instant: start, zone: "UTC", precision: .instant),
            at: start)
        return (fixture, edit)
    }

    private func content(_ model: GraphSectionModel) -> GraphSectionModel.Content? {
        guard case .ready(let result) = model.phase(for: request) else { return nil }
        return result
    }

    /// Every row of every table except the ones named, so a write anywhere else shows.
    private func rows(_ store: LocalStore, except skipped: Set<String>) async throws -> [String: [String]] {
        try await store.withDatabase { db in
            let tables = try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM sqlite_master
                    WHERE type='table' AND sql NOT LIKE 'CREATE VIRTUAL%' AND name NOT LIKE 'sqlite_%'
                    """)
            var result: [String: [String]] = [:]
            for table in tables where !skipped.contains(table) {
                let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('\(table)')")
                let line = columns.map { "quote(\"\($0)\")" }.joined(separator: "||'|'||")
                result[table] = try String.fetchAll(db, sql: "SELECT \(line) FROM \"\(table)\" ORDER BY 1")
            }
            return result
        }
    }

    private func undoSteps(_ store: LocalStore) async throws -> [String] {
        try await store.withDatabase {
            try String.fetchAll($0, sql: "SELECT message_key FROM change_set ORDER BY seq")
        }
    }

    private func savedPositions(_ store: LocalStore) async throws -> [String] {
        try await store.withDatabase {
            try String.fetchAll($0, sql: "SELECT layout||':'||pinned FROM graph_layout ORDER BY 1")
        }
    }

    @Test func pinAndUnpinAreTheOnlyChangesTheCanvasMakes() async throws {
        let (fixture, _) = try await library()
        defer { fixture.remove() }
        let store = fixture.store
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let reading = Task { await model.observe(request) }
        defer {
            reading.cancel()
            model.clear()
        }
        let journal: Set<String> = ["graph_layout", "change_set", "change_field"]
        let before = try await rows(store, except: journal)
        #expect(before["edge"]?.isEmpty == false && before["note_version"]?.isEmpty == false)
        let steps = try await undoSteps(store)

        var undo: [String] = []
        var page: UUID?
        for (layout, position) in [
            (GraphCanvasScene.Layout.web, SIMD2(14.0, 9.0)), (.web, nil), (.strata, SIMD2(51.0, 0.0)), (.strata, nil),
        ] as [(GraphCanvasScene.Layout, SIMD2<Double>?)] {
            // Each pin is a change of the library, so the page is read again before the next one.
            try await waitUntil { content(model) != nil && content(model)?.presentationID != page }
            let current = try #require(content(model))
            page = current.presentationID
            try await model.restore(layout, content: current)
            let node = try #require(current.nodes.first?.id)
            #expect(
                model.savePin(
                    layout, node: node, position: position, presentationID: current.presentationID,
                    current: { true }, undo: { change, _ in undo.append(change) }))
            let done = undo.count + 1
            try await waitUntil { undo.count == done }
        }
        #expect(try await rows(store, except: journal) == before)
        #expect(
            Array(try await undoSteps(store).dropFirst(steps.count)) == [
                "graph.pin", "graph.unpin", "graph.pin", "graph.unpin",
            ])
        let kinds = try await store.withDatabase {
            try String.fetchAll(
                $0,
                sql: """
                    SELECT DISTINCT f.object_kind FROM change_field f JOIN change_set c ON c.id=f.change_set_id
                    WHERE c.message_key LIKE 'graph.%pin'
                    """)
        }
        #expect(kinds == ["graphPin"])
    }

    /// The page still shows the old library: observation has stopped, as it has for a moment after any change.
    @Test func aPinIsRefusedAfterTheLibraryChanged() async throws {
        let (fixture, _) = try await library()
        defer { fixture.remove() }
        let store = fixture.store
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let reading = Task { await model.observe(request) }
        try await waitUntil { content(model) != nil }
        reading.cancel()
        await reading.value
        let stale = try #require(content(model))
        let node = try #require(stale.nodes.first?.id)
        _ = try await store.createNote(title: "Later", body: "[[Plan]]", at: start)
        let steps = try await undoSteps(store)
        #expect(
            model.savePin(
                .web, node: node, position: SIMD2(1, 2), presentationID: stale.presentationID, current: { true },
                undo: { _, _ in Issue.record("A stale pin was journaled") }))
        try await waitUntil { model.pinFailed }
        #expect(try await savedPositions(store).isEmpty)
        #expect(try await undoSteps(store) == steps)
    }

    @Test func aRetiredPageOrACancelledDragWritesNothing() async throws {
        let (fixture, _) = try await library()
        defer { fixture.remove() }
        let store = fixture.store
        let source = try await store.createNote(title: "Old", body: "[[Plan]]", at: start)
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let reading = Task { await model.observe(request) }
        try await waitUntil { content(model) != nil }
        reading.cancel()
        await reading.value
        let page = try #require(content(model))
        let node = try #require(page.nodes.first?.id)
        let steps = try await undoSteps(store)
        func pin(_ presentationID: UUID, x: Double, current: @escaping () -> Bool) -> Bool {
            model.savePin(
                .strata, node: node, position: SIMD2(x, 0), presentationID: presentationID, current: current,
                undo: { _, _ in Issue.record("A refused pin was journaled") })
        }
        #expect(!pin(UUID(), x: 5, current: { true }))
        #expect(!pin(page.presentationID, x: 5, current: { false }))
        #expect(model.strataPins.isEmpty)
        // Escape or a preview retires the drag after its release was accepted and before the write.
        var asked = 0
        let accepted = pin(page.presentationID, x: 5) {
            asked += 1
            return asked == 1
        }
        #expect(accepted)
        try await waitUntil { model.pinFailed }
        #expect(try await savedPositions(store).isEmpty)
        #expect(try await undoSteps(store) == steps)

        // Trash withdraws every graph page at once. The page's own lease no longer matches.
        _ = try await store.trashNote(id: source, at: start.addingTimeInterval(60))
        #expect(!pin(page.presentationID, x: 7, current: { true }))
        #expect(try await savedPositions(store).isEmpty)
    }

    @Test func settlingAPictureLeavesNoUndoStep() async throws {
        let (fixture, _) = try await library()
        defer { fixture.remove() }
        let store = fixture.store
        let model = GraphSectionModel(store: store, reader: GraphStore(store: store))
        let reading = Task { await model.observe(request) }
        defer {
            reading.cancel()
            model.clear()
        }
        try await waitUntil { content(model) != nil }
        let page = try #require(content(model))
        let steps = try await undoSteps(store)
        let scene = try await GraphCanvasScene.build(
            snapshot: page.snapshot, calendar: request.calendar, presentationID: page.presentationID)
        model.saveSettled(scene) { true }
        try await waitUntil { try await savedPositions(store).count == page.nodes.count }
        #expect(try await savedPositions(store).allSatisfy { $0 == "strata:0" })
        #expect(try await undoSteps(store) == steps)
        #expect(content(model)?.presentationID == page.presentationID)
    }

    /// Dated reads are history. Only the undated page of a person or a company offers an edit.
    @Test func datedReadsOfferNoRelationshipEdit() async throws {
        let (fixture, edit) = try await library()
        defer { fixture.remove() }
        let store = fixture.store
        let scope = GraphOwnerTimelineModel.scope
        let snapshot = try await GraphStore(store: store).load(scope: scope, time: .during(nil))
        let proof = try #require(snapshot.proofs.first { $0.source == .owner })
        func target(_ time: GraphTimeFilter, _ action: GraphWorkplaceAction) async throws -> GraphWorkplaceTarget? {
            try await store.workplaceTarget(evidenceID: proof.id, scope: scope, time: time, action: action)
        }
        for action in [GraphWorkplaceAction.end, .remove] {
            #expect(try await target(.during(nil), action)?.relationship == edit.relationship)
            #expect(try await target(.asOf(start), action) == nil)
            #expect(try await target(.during(DateInterval(start: start, duration: 86_400)), action) == nil)
        }
    }

    /// The person is forgotten between opening the edit and pressing End. The edit is refused, and undoing the
    /// original assertion does not bring the removed person or the relationship back.
    @Test func anEditRacingTheRemovalOfItsSourceIsRejected() async throws {
        let (fixture, edit) = try await library()
        defer { fixture.remove() }
        let store = fixture.store
        let scope = GraphOwnerTimelineModel.scope
        let reader = GraphStore(store: store)
        let snapshot = try await reader.load(scope: scope, time: .during(nil))
        let proof = try #require(snapshot.proofs.first { $0.source == .owner })
        let target = try #require(
            try await store.workplaceTarget(
                evidenceID: proof.id, scope: scope, time: .during(nil), action: .end))
        try await store.forgetGraphIdentity(
            id: target.person.id, expectedRevision: target.person.revision, at: start.addingTimeInterval(1))
        await #expect(throws: (any Error).self) {
            _ = try await store.endWorksAt(
                id: target.relationship.id, expectedRevision: target.relationship.revision, person: target.person,
                company: target.company,
                end: .init(instant: start.addingTimeInterval(60), zone: "UTC", precision: .instant),
                at: start.addingTimeInterval(2))
        }
        await #expect(throws: (any Error).self) {
            _ = try await store.removeWorksAt(target, at: start.addingTimeInterval(2))
        }
        let undone = try await store.undoChangeSet(id: edit.changeSetID, at: start.addingTimeInterval(3))
        #expect(undone.state == .tombstone)
        #expect(try await store.ownerGraphIdentity(id: target.person.id) == nil)
        let after = try await GraphStore(store: store).load(scope: scope, time: .during(nil))
        #expect(!after.edges.contains { $0.layer == .owner })
        #expect(!after.nodes.contains { $0.id == target.person.id })
    }
}
