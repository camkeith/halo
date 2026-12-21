import HaloData
import SwiftUI

/// Runs `read` after each erasure of a memory's words or of a refused message, until the library closes (add-agent-memory
/// D6). Every view that keeps such words, or a chat's title, uses this one signal: the card under a reply, the citation
/// card, the chat lists, the status menu's Continue row and Memory's sheets. An open memory page hears it through
/// `observeMemoryPlaces`, and the Memory list and an open chat follow their own rows.
@MainActor func followErasedWords(in store: LocalStore, _ read: @MainActor () async -> Void) async {
    do {
        for try await _ in try await store.observeErasedWords() { await read() }
    } catch {
        // The library closed, so nothing is shown from it any more.
    }
}

extension View {
    /// A sheet that shows the sentence of memory `id` closes once that memory is forgotten somewhere else.
    func closesWhenForgotten(
        _ id: @escaping @MainActor () -> String?, in store: LocalStore, close: @escaping @MainActor () -> Void
    ) -> some View {
        task {
            await followErasedWords(in: store) {
                guard let id = id(), (try? await store.memoryHistory(id: id))?.isEmpty == true,
                    !Task.isCancelled
                else { return }
                close()
            }
        }
    }
}
