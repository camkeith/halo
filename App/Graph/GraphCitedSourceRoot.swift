import HaloCore
import HaloData
import HaloUI
import SwiftUI

struct GraphCitedSourceRoot: View {
    let store: LocalStore
    let evidenceID: String
    let scope: GraphEvidenceScope
    let time: GraphTimeFilter

    @Environment(\.graphPresentationAccess) private var access
    @State private var citation: GraphCitedSource?
    @State private var loading = true

    var body: some View {
        let access = self.access
        Group {
            if let citation {
                let isNote = if case .note = citation.location.source { true } else { false }
                let date = citation.date.formatted(date: .abbreviated, time: .shortened)
                CitedSourceText(
                    title: citation.title ?? (isNote ? "Note" : "Meeting"),
                    subtitle: isNote ? "Version from \(date)" : "Transcript at \(date)",
                    label: isNote ? "Graph cited note version" : "Graph cited transcript block",
                    text: citation.text, range: citation.range, showsHeading: true)
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(title: "Source unavailable", sentence: "This citation can no longer be opened.")
            }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: LibraryItemRef.graphCitation(evidenceID: evidenceID, scope: scope, time: time)) {
            citation = nil
            loading = true
            guard access?.isCurrent != false else { return }
            do {
                let updates = try await store.observeGraphCitedSource(id: evidenceID, scope: scope, time: time)
                for try await update in updates {
                    guard !Task.isCancelled, access?.isCurrent != false else { return }
                    citation = update
                    loading = false
                }
            } catch {
                guard !Task.isCancelled, access?.isCurrent != false else { return }
                citation = nil
                loading = false
            }
        }
        .onDisappear { citation = nil }
    }
}
