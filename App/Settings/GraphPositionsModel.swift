import Foundation
import HaloCore
import HaloData
import HaloUI
import Observation

/// The store calls Settings › Privacy › Reset Pinned Positions makes. `LocalStore` conforms; tests open a temporary one.
nonisolated protocol GraphPositionStore: Sendable {
    func resetGraphPins(at time: Date) async throws -> (changeSetID: String?, pins: Int)
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult
}

extension LocalStore: GraphPositionStore {}

/// Reset Pinned Positions (add-graph-view D5, O5): one undoable change that unpins every item in the Graph. The pane
/// offers its own Undo, and `registerUndo` puts the same change on the library window's Edit menu.
@MainActor @Observable final class GraphPositionsModel {
    typealias State = PrivacySettingsViewState.GraphPositions

    /// The open library, or nil before it opens.
    var store: (any GraphPositionStore)?
    @ObservationIgnored var registerUndo: @MainActor (_ changeSetID: String, _ name: String) -> Void = { _, _ in }
    private var outcome: State.Outcome?
    @ObservationIgnored private var change: String?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private let now: @MainActor () -> Date

    init(now: @escaping @MainActor () -> Date = { Date() }) { self.now = now }

    var state: State { State(canReset: store != nil, outcome: outcome) }

    func reset() async {
        guard let store, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await store.resetGraphPins(at: now())
            change = result.changeSetID
            outcome = .unpinned(result.pins)
            if let change { registerUndo(change, PrivacySettingsViewState.resetGraphConfirmTitle) }
        } catch {
            outcome = .failed
            HaloLog.store.notice(
                "graph positions reset failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    /// Edit › Undo may have reverted the same change already, which leaves nothing to do here.
    func undo() async {
        guard let store, let change, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await store.undoChangeSet(id: change, at: now())
            self.change = nil
            outcome = result.state == .undone ? .undone : .undoFailed
        } catch {
            outcome = .undoFailed
            HaloLog.store.notice(
                "graph positions undo failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }
}
