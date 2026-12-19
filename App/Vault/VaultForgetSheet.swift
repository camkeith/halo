import HaloData
import HaloUI
import SwiftUI

/// The question before Forget Source: how many notes, versions and files go, and which memories came only from those
/// notes (add-agent-memory D6). It asks again when the source changed while it was open.
struct VaultForgetSheet: View {
    @State private var preview: VaultForgetPreview
    @State private var isChanged = false
    @State private var problem = false
    /// Each question starts afresh.
    @State private var round = 0
    private let store: LocalStore
    private let offersMemory: Bool
    private let forgotten: @MainActor (_ noteIDs: [String], _ cleanupPending: Bool) -> Void
    private let close: @MainActor () -> Void

    init(
        preview: VaultForgetPreview, store: LocalStore, offersMemory: Bool = MemoryOffer.isEnabled,
        forgotten: @escaping @MainActor (_ noteIDs: [String], _ cleanupPending: Bool) -> Void,
        close: @escaping @MainActor () -> Void
    ) {
        _preview = State(initialValue: preview)
        self.store = store
        self.offersMemory = offersMemory
        self.forgotten = forgotten
        self.close = close
    }

    var body: some View {
        HaloDestructiveConfirmation(
            title: problem
                ? "Couldn’t forget this source. Try again?"
                : isChanged ? "This source changed. Review before forgetting." : "Forget this source?",
            message: "Halo will permanently remove \(preview.noteCount) imported notes, including later edits, "
                + "\(preview.versionCount) retained versions, and \(preview.opaqueAssetCount) Canvas or Base files. "
                + "Your original files stay where they are.",
            confirmTitle: "Forget Source", cancel: close, confirm: { Task { await forget() } },
            extra: Self.memories(goingWith: preview, in: store, isOffered: offersMemory)
        )
        .id(round)
    }

    static func memories(
        goingWith preview: VaultForgetPreview, in store: LocalStore, isOffered: Bool = MemoryOffer.isEnabled
    ) -> DeletionExtra? {
        guard preview.noteCount > 0 else { return nil }
        return .memories(
            from: preview.noteCount == 1 ? "this note" : "these notes", in: store, isOffered: isOffered
        ) { try await $0.memoryLoss(from: [.notes(preview.noteIDs)]) }
    }

    private func forget() async {
        do {
            switch try await store.forgetVaultSource(confirming: preview) {
            case .changed(let updated):
                preview = updated
                isChanged = true
                problem = false
                round += 1
            case .missing:
                close()
                forgotten([], false)
            case .forgotten(let ids, let cleanupPending):
                close()
                forgotten(ids, cleanupPending)
            }
        } catch {
            problem = true
            round += 1
        }
    }
}
