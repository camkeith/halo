import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// Settings › Privacy › Reset Pinned Positions over a temporary library (add-graph-view D5, O5).
@Suite(.timeLimit(.minutes(1))) @MainActor struct GraphPositionsModelTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private actor BrokenStore: GraphPositionStore {
        struct Unwritable: Error {}
        private(set) var calls = 0
        func resetGraphPins(at time: Date) async throws -> (changeSetID: String?, pins: Int) {
            calls += 1
            throw Unwritable()
        }
        func undoChangeSet(id: String, at time: Date) async throws -> UndoResult {
            calls += 1
            throw Unwritable()
        }
    }

    @Test func resetsAndUndoesThePinsOfAnOpenLibrary() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        let id = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: start).identity.id
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        func access() async throws -> GraphLayoutAccess {
            GraphLayoutAccess(
                scope: scope, time: .during(nil), generation: try await store.vaultExportGeneration(),
                presentationID: try #require(store.graphPresentationFence.presentationID))
        }
        let pin = GraphLayoutPosition(id: id, x: 14, y: 9, pinned: true)
        _ = try await store.setGraphPin(.web, position: pin, access: access(), at: start)

        let model = GraphPositionsModel(now: { Date(timeIntervalSince1970: 1_800_000_060) })
        var registered: [String] = []
        model.registerUndo = { change, name in
            #expect(name == "Reset Pinned Positions")
            registered.append(change)
        }
        // Before the library opens there is nothing to reset, and the pane draws no button.
        await model.reset()
        #expect(!model.state.canReset && model.state.outcome == nil && registered.isEmpty)

        model.store = store
        #expect(model.state.canReset)
        await model.reset()
        #expect(model.state.outcome == .unpinned(1) && model.state.canUndo)
        #expect(registered.count == 1)
        #expect(try await store.graphLayout(.web, ids: [id], access: access()).isEmpty)

        await model.undo()
        #expect(model.state.outcome == .undone && !model.state.canUndo)
        #expect(try await store.graphLayout(.web, ids: [id], access: access()) == [pin])
        // Undo is spent. A second press does nothing, and neither does Edit › Undo of the same change.
        await model.undo()
        #expect(model.state.outcome == .undone)
        let spent = try #require(registered.first)
        #expect(try await store.undoChangeSet(id: spent, at: start).recordedChangeSetID == nil)
        #expect(try await store.graphLayout(.web, ids: [id], access: access()) == [pin])
    }

    @Test func nothingPinnedRegistersNoUndo() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let model = GraphPositionsModel()
        model.registerUndo = { _, _ in Issue.record("An empty reset has no Undo") }
        model.store = fixture.store
        await model.reset()
        #expect(model.state.outcome == .unpinned(0) && !model.state.canUndo)
    }

    @Test func aFailedResetSaysSoAndOffersNoUndo() async throws {
        let model = GraphPositionsModel()
        let store = BrokenStore()
        model.store = store
        model.registerUndo = { _, _ in Issue.record("A failed reset has no Undo") }
        await model.reset()
        #expect(model.state.outcome == .failed && model.state.needsAttention && !model.state.canUndo)
        await model.undo()
        #expect(await store.calls == 1)
    }
}
