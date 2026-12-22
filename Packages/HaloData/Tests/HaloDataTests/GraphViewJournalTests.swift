import Foundation
import GRDB
import Testing

@testable import HaloData

@Suite struct GraphViewJournalTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func settings(
        _ name: String, tagPaths: Set<String>, range: GraphNamedViewRange = .relative(.last7Days)
    ) -> GraphNamedViewSettings {
        GraphNamedViewSettings(name: name, range: range, asOf: now, tagPaths: tagPaths, layout: .strata, mode: .list)
    }

    @Test func roundTripAndRevisionConflict() async throws {
        try await withIndexedStore { store, _ in
            _ = try await store.createNote(title: "First", body: "#Café/Focus", at: now)
            let generation = try await store.vaultExportGeneration()
            let created = try await store.saveGraphNamedView(
                settings("  Weekly  ", tagPaths: ["CAFÉ/FOCUS"]), generation: generation, at: now)
            #expect(created.view.settings == settings("Weekly", tagPaths: ["Café/Focus"]))
            #expect(try await store.graphNamedViews(generation: created.generation) == [created.view])
            await #expect(throws: StoreError.conflict) {
                _ = try await store.graphNamedViews(generation: generation)
            }
            await #expect(throws: StoreError.conflict) {
                _ = try await store.saveGraphNamedView(
                    settings("Implied parent", tagPaths: ["Café"]), generation: created.generation, at: now)
            }
            await #expect(throws: StoreError.conflict) {
                _ = try await store.saveGraphNamedView(
                    settings("Invalid", tagPaths: [], range: .fixed(start: now, endExclusive: now)),
                    generation: created.generation, at: now)
            }
            let fixed = settings(
                "Fixed", tagPaths: ["Café/Focus"], range: .fixed(start: now, endExclusive: now.addingTimeInterval(60)))
            let updated = try await store.saveGraphNamedView(
                fixed, replacing: created.view, generation: created.generation, at: now)
            #expect(try await store.openGraphNamedView(updated.view, generation: updated.generation).settings == fixed)
            await #expect(throws: StoreError.conflict) {
                _ = try await store.openGraphNamedView(created.view, generation: updated.generation)
            }
            let stale = try await store.undoChangeSet(id: created.changeSetID, at: now)
            #expect(stale.keptFields == ["descriptor"])
        }
    }

    @Test func createEditDeleteUndoRedo() async throws {
        try await withIndexedStore { store, _ in
            let created = try await store.saveGraphNamedView(
                settings("First", tagPaths: [], range: .all), generation: store.vaultExportGeneration(), at: now)
            let undoneCreate = try await store.undoChangeSet(id: created.changeSetID, at: now)
            #expect(try await store.graphNamedViews(generation: store.vaultExportGeneration()).isEmpty)
            _ = try await store.undoChangeSet(id: #require(undoneCreate.recordedChangeSetID), at: now)

            let edit = try await store.saveGraphNamedView(
                settings("Second", tagPaths: []), replacing: created.view,
                generation: store.vaultExportGeneration(), at: now)
            let undoneEdit = try await store.undoChangeSet(id: edit.changeSetID, at: now)
            #expect(try await store.graphNamedViews(generation: store.vaultExportGeneration()) == [created.view])
            _ = try await store.undoChangeSet(id: #require(undoneEdit.recordedChangeSetID), at: now)

            let deleted = try await store.deleteGraphNamedView(
                edit.view, generation: store.vaultExportGeneration(), at: now)
            #expect(try await store.graphNamedViews(generation: deleted.generation).isEmpty)
            let undoneDelete = try await store.undoChangeSet(id: deleted.changeSetID, at: now)
            #expect(try await store.graphNamedViews(generation: store.vaultExportGeneration()) == [edit.view])
            _ = try await store.undoChangeSet(id: #require(undoneDelete.recordedChangeSetID), at: now)
            #expect(try await store.graphNamedViews(generation: store.vaultExportGeneration()).isEmpty)
        }
    }

    @Test func tagPurgeScrubsBothSidesAndDeletedViews() async throws {
        try await withIndexedStore { store, _ in
            let note = try await store.createNote(title: "First", body: "#Retire/This", at: now)
            _ = try await store.createNote(title: "Keep", body: "#Keep/This", at: now)
            let tag = try #require(try await store.tags().first { $0.path == "Retire/This" })
            let original = try await store.saveGraphNamedView(
                settings("Purge original", tagPaths: [tag.path]), generation: store.vaultExportGeneration(), at: now)
            let replacement = try await store.saveGraphNamedView(
                settings("Valid replacement", tagPaths: ["Keep/This"]), replacing: original.view,
                generation: original.generation, at: now)
            let dropped = try await store.saveGraphNamedView(
                settings("Purge deleted view", tagPaths: [tag.path]), generation: replacement.generation, at: now)
            let deleted = try await store.deleteGraphNamedView(dropped.view, generation: dropped.generation, at: now)
            let active = try await store.saveGraphNamedView(
                settings("Purge active view", tagPaths: [tag.path]), generation: deleted.generation, at: now)
            _ = try await store.trashNote(id: note, at: now)
            try await store.deleteNoteNow(id: note)
            _ = try await store.createNote(title: "New", body: "#Retire/This", at: now)
            let newTag = try #require(try await store.tags().first { $0.path == tag.path })
            #expect(newTag.id != tag.id)
            for change in [
                original.changeSetID, replacement.changeSetID, dropped.changeSetID,
                deleted.changeSetID, active.changeSetID,
            ] {
                #expect(try await store.undoChangeSet(id: change, at: now).state == .tombstone)
            }
            #expect(try await store.graphNamedViews(generation: store.vaultExportGeneration()) == [replacement.view])
            try await store.withDatabase { db in
                let fields = try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM change_field WHERE object_kind = 'graphNamedView'")
                let references = try Int.fetchOne(db, sql: "SELECT count(*) FROM graph_named_view_change_tag")
                #expect(fields == 0)
                #expect(references == 0)
            }
        }
    }
}

extension GraphViewJournalTests {
    /// add-graph-view O1: Hide hubs rides descriptor version 1, so a view written before this change opens
    /// with the preference off and a saved preference round-trips.
    @Test func hideHubsRidesVersionOneAndDefaultsToOff() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await withIndexedStore { store, _ in
            func settings(_ name: String, hideHubs: Bool) -> GraphNamedViewSettings {
                GraphNamedViewSettings(
                    name: name, range: .all, asOf: nil, tagPaths: [], layout: .strata, mode: .canvas,
                    hideHubs: hideHubs)
            }
            let off = try await store.saveGraphNamedView(
                settings("Everything", hideHubs: false), generation: store.vaultExportGeneration(), at: now)
            #expect(off.view.settings.hideHubs == false)
            let on = try await store.saveGraphNamedView(
                settings("Without hubs", hideHubs: true), generation: off.generation, at: now)
            #expect(on.view.settings.hideHubs)
            #expect(
                try await store.openGraphNamedView(on.view, generation: on.generation).settings.hideHubs)

            // The stored descriptor of a view with the preference off carries no key and stays version 1.
            let json = try await store.withDatabase { db in
                try String.fetchAll(db, sql: "SELECT descriptor FROM graph_named_view ORDER BY revision")
            }
            #expect(json.allSatisfy { $0.contains("\"version\":1") })
            #expect(json.filter { $0.contains("hideHubs") }.count == 1)

            // A descriptor written before this change has no key at all and opens with the preference off.
            let legacyJSON =
                #"{"version":1,"name":"Legacy","range":{"all":{}},"tagIDs":[],"layout":"web","mode":"list"}"#
            let legacy = try JSONDecoder().decode(
                GraphNamedViewJournal.Descriptor.self, from: Data(legacyJSON.utf8))
            #expect(legacy.hideHubs == nil)
            let restored = try await store.withDatabase { try legacy.settings($0) }
            #expect(restored.hideHubs == false)
            #expect(restored.layout == .web)
            #expect(restored.mode == .list)
            // A descriptor that does carry the key decodes it.
            let newJSON = legacyJSON.replacingOccurrences(
                of: #""mode":"list""#, with: #""mode":"list","hideHubs":true"#)
            let decoded = try JSONDecoder().decode(GraphNamedViewJournal.Descriptor.self, from: Data(newJSON.utf8))
            #expect(decoded.hideHubs == true)
            #expect(try await store.withDatabase { try decoded.settings($0) }.hideHubs)
        }
    }
}
