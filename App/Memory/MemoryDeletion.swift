import Foundation
import HaloCore
import HaloData
import HaloUI

/// The line about memories in a question that erases where they came from (add-agent-memory D6).
extension DeletionExtra {
    /// `items` is "this call" or "these notes". Nil while Memory is not offered.
    static func memories(
        from items: String, in store: LocalStore?, isOffered: Bool = MemoryOffer.isEnabled,
        loss: @escaping @MainActor (LocalStore) async throws -> MemoryLoss
    ) -> DeletionExtra? {
        guard isOffered, let store else { return nil }
        return DeletionExtra(
            load: {
                do {
                    let lost = try await loss(store)
                    guard let text = MemoryWords.loss(lost, from: items) else { return nil }
                    return .init(
                        text: text,
                        box: Set(lost.memories.map(\.memoryID)).count == 1 ? "Delete it too" : "Delete them too")
                } catch {
                    HaloLog.store.notice(
                        "memory loss failed reason=\(DictationHistory.reason(error), privacy: .public)")
                    // The question still says it. Keep reads again, and stops the deletion when that fails too.
                    return .init(
                        text: "Halo could not count the memories that came only from \(items).", box: "Delete them too")
                }
            },
            keep: {
                do {
                    try await store.keepMemories(ids: Set(loss(store).memories.map(\.memoryID)).sorted(), at: .now)
                    return true
                } catch {
                    return false
                }
            })
    }
}

extension LibraryWindowModel {
    /// What a deletion of these rows removes, and what its question calls them.
    static func memoryRemovals(_ rows: [(kind: ItemKind, id: String)]) -> (removals: [MemoryRemoval], items: String) {
        func ids(_ kind: ItemKind) -> [String] { rows.filter { $0.kind == kind }.map(\.id) }
        let all: [(kind: MemorySource.Kind, ids: [String], removal: ([String]) -> MemoryRemoval)] = [
            (.note, ids(.note), MemoryRemoval.notes), (.meeting, ids(.meeting), MemoryRemoval.meetings),
            (.dictation, ids(.dictation), MemoryRemoval.dictations), (.ask, ids(.chat), MemoryRemoval.chats),
        ]
        let held = all.filter { !$0.ids.isEmpty }
        let count = held.reduce(0) { $0 + $1.ids.count }
        let items =
            count == 1
            ? "this \(MemoryWords.noun(held[0].kind))"
            : held.count == 1 ? "these \(MemoryWords.noun(held[0].kind, count))" : "these items"
        return (held.map { $0.removal($0.ids) }, items)
    }

    var offersMemory: Bool { state.registry.shipped.contains(.memory) }

    /// What the window's own question says about memories.
    func memories(goingWith alert: LibraryAlert) -> DeletionExtra? {
        let rows: [(kind: ItemKind, id: String)]
        switch alert {
        case .deleteNow(let id, let kind): rows = [(kind, id)]
        case .deleteChat(let id, _): rows = [(.chat, id)]
        case .emptyTrash: rows = state.trash.compactMap { row in row.kind.map { ($0, row.id) } }
        case .deleteImmediately(let ids):
            rows = ids.compactMap {
                guard case .item(let kind, let id) = LibraryWindowState.route(rowID: $0) else { return nil }
                return (kind, id)
            }
        case .deleteFolder, .deleteTag, .deleteGraphIdentityNow: return nil
        }
        let (removals, items) = Self.memoryRemovals(rows)
        guard !removals.isEmpty else { return nil }
        return .memories(from: items, in: memoryStore, isOffered: offersMemory) {
            try await $0.memoryLoss(from: removals)
        }
    }

    /// What Redact on a line of a call says about memories.
    func memories(goingWithLine segmentID: String, ofMeeting id: String) -> DeletionExtra? {
        .memories(from: "this part of the call", in: memoryStore, isOffered: offersMemory) {
            try await $0.memoryLoss(from: [.redaction(meetingID: id, segmentID: segmentID)])
        }
    }

    /// After a Move to Trash: how many memories Trash takes with it, in the window's notice or in a toast, with Show.
    func sayMemoriesGoing(with rows: [(kind: ItemKind, id: String)], on notice: Int? = nil) async {
        let (removals, items) = Self.memoryRemovals(rows)
        guard !removals.isEmpty else { return }
        await sayMemoriesGoing(with: items, on: notice) { try await $0.memoryLoss(from: removals) }
    }

    /// `items` is "this call" or "these dictations". No day: an item whose own keeping time ends first goes before the 30
    /// days are over.
    func sayMemoriesGoing(
        with items: String, on notice: Int? = nil, _ loss: (LocalStore) async throws -> MemoryLoss
    ) async {
        guard offersMemory, let store = memoryStore, let lost = try? await loss(store) else { return }
        let ids = Set(lost.memories.map(\.memoryID))
        guard !ids.isEmpty else { return }
        let text =
            "\(MemoryWords.memories(ids.count)) \(ids.count == 1 ? "goes" : "go") too when Trash erases \(items)"
        let show: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            state.select(.section(.memory))
            state.lens.query = ""
            if ids.count == 1, let id = ids.first { state.open(.memory(id)) }
        }
        if let notice {
            guard state.trashNotice?.serial == notice else { return }
            state.trashNotice?.detail = .init(text, show: show)
        } else {
            host.postToast(
                .init(
                    key: "memory.in-trash", title: text + ".",
                    primary: .init("Show", hint: "Shows them in Memory.") {
                        show()
                        return true
                    }))
        }
    }
}
