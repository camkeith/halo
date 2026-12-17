import HaloCore
import HaloData
import HaloUI
import SwiftUI

struct GraphCitedSourceRoot: View {
    let store: LocalStore
    let evidenceID: String
    let scope: GraphEvidenceScope
    let time: GraphTimeFilter
    var scopedLibrary: LibraryWindowModel? = nil

    private struct Request: Equatable {
        let reference: LibraryItemRef
        let sources: GraphSectionModel.Request?
    }

    @Environment(\.graphPresentationAccess) private var access
    @State private var citation: GraphCitedSource?
    @State private var loading = true
    @State private var loadedRequest: Request?

    private var request: Request {
        Request(
            reference: .graphCitation(evidenceID: evidenceID, scope: scope, time: time),
            sources: scopedLibrary.map { GraphSectionModel.Request($0.state, time: time, focus: nil) })
    }

    var body: some View {
        let access = self.access
        let request = self.request
        return Group {
            if loadedRequest == request, let citation {
                let isNote = if case .note = citation.location.source { true } else { false }
                let date = citation.date.formatted(date: .abbreviated, time: .shortened)
                CitedSourceText(
                    title: citation.title ?? (isNote ? "Note" : "Meeting"),
                    subtitle: isNote ? "Version from \(date)" : "Transcript at \(date)",
                    label: isNote ? "Graph cited note version" : "Graph cited transcript block",
                    text: citation.text, range: citation.range, showsHeading: true)
            } else if loadedRequest != request || loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(title: "Source unavailable", sentence: "This citation can no longer be opened.")
            }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: request) {
            citation = nil
            loading = true
            loadedRequest = request
            guard access?.isCurrent != false else { return }
            do {
                if let sources = request.sources {
                    try await observeScoped(sources, request: request, access: access)
                    return
                }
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

    private func observeScoped(
        _ sources: GraphSectionModel.Request, request: Request, access: GraphPresentationAccess?
    ) async throws {
        for try await _ in try await store.observeGraphTimelineChanges() {
            guard !Task.isCancelled, access?.isCurrent != false, request == self.request else { return }
            citation = nil
            loading = true
            for _ in 0..<3 {
                do {
                    let current = try await sources.sourceScope(in: store)
                    let result = try await store.graphCitedSource(
                        id: evidenceID, scope: scope.intersection(current.scope), time: time,
                        generation: current.generation)
                    guard !Task.isCancelled, access?.isCurrent != false, request == self.request else { return }
                    citation = result
                    break
                } catch StoreError.conflict {
                    continue
                }
            }
            guard !Task.isCancelled, access?.isCurrent != false, request == self.request else { return }
            loading = false
        }
    }
}

extension GraphEvidenceScope {
    fileprivate func intersection(_ other: Self) -> Self {
        func narrow(_ left: Sources, _ right: Sources) -> Sources {
            switch (left, right) {
            case (.all, _): right
            case (_, .all): left
            case (.only(let first), .only(let second)): .only(first.intersection(second))
            }
        }
        return Self(
            notes: narrow(notes, other.notes), meetings: narrow(meetings, other.meetings),
            relationScopes: relationScopes.intersection(other.relationScopes),
            ownerIdentities: ownerIdentities && other.ownerIdentities)
    }
}
