import HaloCore
import HaloData
import HaloUI
import SwiftUI

struct GraphCitedSourceRoot: View {
    let store: LocalStore
    let evidenceID: String
    let scope: GraphEvidenceScope
    let time: GraphTimeFilter
    var local: Local? = nil

    struct Local {
        let citation: LocalGraphCitation
        let library: LibraryWindowModel
        let reader: GraphStore
        let settings: GraphWindowSettings
        let admission: GraphCanvasAdmission?
    }

    private struct Request: Equatable {
        let reference: LibraryItemRef
        let sources: GraphSectionModel.Request?
    }

    @Environment(\.graphPresentationAccess) private var access
    @State private var citation: GraphCitedSource?
    @State private var loading = true
    @State private var loadedRequest: Request?

    private var request: Request {
        guard let local else {
            return Request(reference: .graphCitation(evidenceID: evidenceID, scope: scope, time: time), sources: nil)
        }
        let citation = local.citation
        let reference = LibraryItemRef.localGraphCitation(citation)
        let state = local.library.state
        let liveTime = local.settings.time(for: citation.route, lensRange: state.effectiveLens.range)
        guard state.path.last == .localGraphCitation(citation),
            citation.route.isCurrent(in: state.path.dropLast()), state.load == .ready,
            liveTime == time, let depth = GraphLocalRank.Depth(rawValue: citation.depth)
        else { return Request(reference: reference, sources: nil) }
        return Request(
            reference: reference,
            sources: GraphSectionModel.Request(state, time: liveTime, focus: citation.route.focus, depth: depth))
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
            guard !Task.isCancelled, request == self.request, access?.isCurrent != false else { return }
            citation = nil
            loading = true
            loadedRequest = request
            do {
                if let local {
                    if let sources = request.sources {
                        try await observeScoped(local, sources: sources, request: request, access: access)
                    } else {
                        loading = false
                    }
                    return
                }
                let updates = try await store.observeGraphCitedSource(id: evidenceID, scope: scope, time: time)
                for try await update in updates {
                    guard !Task.isCancelled, access?.isCurrent != false else { return }
                    citation = update
                    loading = false
                }
            } catch {
                guard !Task.isCancelled, request == self.request, access?.isCurrent != false else { return }
                citation = nil
                loading = false
            }
        }
        .onDisappear { citation = nil }
    }

    private func observeScoped(
        _ local: Local, sources: GraphSectionModel.Request, request: Request, access: GraphPresentationAccess?
    ) async throws {
        for try await _ in try await store.observeGraphTimelineChanges() {
            guard !Task.isCancelled, access?.isCurrent != false, request == self.request else { return }
            citation = nil
            loading = true
            for _ in 0..<3 {
                do {
                    let current = try await sources.sourceScope(in: store)
                    let narrowed = scope.intersection(current.scope)
                    try await local.admission?.wait()
                    let neighborhood = try await local.reader.localNeighborhood(
                        focusID: local.citation.route.focus.nodeID, depth: sources.depth, excluding: sources.exclusions,
                        scope: narrowed, time: time)
                    guard try await store.vaultExportGeneration() == current.generation else { continue }
                    guard neighborhood?.snapshot.proofs.contains(where: { $0.id == evidenceID }) == true else { break }
                    let result = try await store.graphCitedSource(
                        id: evidenceID, scope: narrowed, time: time, generation: current.generation)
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
