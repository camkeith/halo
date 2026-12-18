import HaloCore
import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphInboxView: View {
    let store: LocalStore
    let library: LibraryWindowModel
    let evidenceID: String?

    @Environment(\.graphPresentationAccess) private var access
    @State private var loadedRequest: GraphSectionModel.Request?
    @State private var items: [GraphInboxItem]?
    @State private var excerpt: String?
    @State private var loading = true
    @State private var failure: [String] = []
    @State private var actionFailure: String?
    @State private var actionInFlight = false
    @State private var retry = 0

    private var request: GraphSectionModel.Request {
        let state = library.state
        let lens = state.effectiveLens
        return .init(
            query: lens.query, tagPaths: lens.tagPaths, includeNotes: state.registry.shipped.contains(.notes),
            includeMeetings: false, ownerIdentities: state.registry.shipped.contains(.people),
            calendar: state.calendar, time: .during(lens.range))
    }

    private var routeIsCurrent: Bool {
        guard access?.isCurrent == true, library.state.destination == .section(.inbox),
            library.state.load == .ready
        else { return false }
        if let evidenceID { return library.state.path.last == .graphInboxEvidence(evidenceID) }
        return library.state.path.isEmpty
    }

    var body: some View {
        let request = self.request
        let load = library.state.load
        let current = routeIsCurrent
        Group {
            if load == .loading {
                ProgressView("Opening library…")
            } else if load != .ready {
                EmptyStateView(title: "Inbox unavailable", sentence: "Open your library to review matching names.")
            } else if evidenceID != nil {
                if loadedRequest == request, let excerpt {
                    ScrollView {
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                            Text("Note evidence")
                                .haloTextStyle(HaloTokens.Typography.headline)
                                .accessibilityAddTraits(.isHeader)
                            Text(excerpt).textSelection(.enabled)
                        }
                        .padding(HaloTokens.Spacing.xl2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if loading || loadedRequest != request {
                    ProgressView("Checking note evidence…")
                } else {
                    EmptyStateView(title: "Source unavailable", sentence: "This note evidence can no longer be opened.")
                }
            } else {
                inbox(request)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: LoadKey(request: request, current: current, retry: retry)) {
            guard current else { return }
            await observe(request)
        }
    }

    private struct LoadKey: Equatable {
        let request: GraphSectionModel.Request
        let current: Bool
        let retry: Int
    }

    private func inbox(_ request: GraphSectionModel.Request) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
                if let actionFailure {
                    Text(actionFailure).foregroundStyle(HaloTokens.Color.ink2.color)
                }
                if loadedRequest != request || loading {
                    ProgressView("Checking for names to review…")
                } else if !failure.isEmpty {
                    ForEach(failure, id: \.self) { problem in Text(problem) }
                    Button("Try Again") { retry += 1 }
                } else if let items, !items.isEmpty {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                            if let name = item.candidates.first?.displayName {
                                Text("Multiple people match “\(name)”")
                                    .haloTextStyle(HaloTokens.Typography.body)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            Text(item.observedAt.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                            HStack {
                                Button("View Note Evidence") { perform(.evidence, on: item) }
                                Button("Ignore") { perform(.ignore, on: item) }
                            }
                            if library.state.ownedSections.contains(.people) {
                                ForEach(item.candidates.indices, id: \.self) { index in
                                    let candidate = item.candidates[index]
                                    Button("Open \(candidate.displayName) (\(index + 1)) in People") {
                                        perform(.person(candidate.id), on: item)
                                    }
                                }
                            }
                        }
                        .disabled(actionInFlight)
                        Divider()
                    }
                } else {
                    Text("No names to review")
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func observe(_ request: GraphSectionModel.Request) async {
        items = nil
        excerpt = nil
        loading = true
        failure = []
        actionFailure = nil
        loadedRequest = request
        do {
            for try await _ in try await store.observeGraphTimelineChanges() {
                guard !Task.isCancelled, request == self.request, routeIsCurrent else { return }
                items = nil
                excerpt = nil
                loading = true
                failure = []
                let snapshot = try await read(request)
                if let evidenceID, let item = snapshot.items.first(where: { $0.id == evidenceID }),
                    let text = try await store.noteVersionText(versionID: item.versionID),
                    let range = Range(NSRange(item.range), in: text),
                    try await store.vaultExportGeneration() == snapshot.generation,
                    !Task.isCancelled, request == self.request, routeIsCurrent
                {
                    excerpt = String(text[range])
                } else if evidenceID == nil, !Task.isCancelled, request == self.request, routeIsCurrent {
                    items = snapshot.items
                }
                guard !Task.isCancelled, request == self.request, routeIsCurrent else { return }
                loading = false
            }
        } catch {
            guard !Task.isCancelled, request == self.request, routeIsCurrent else { return }
            loading = false
            if case GraphSourceScopeError.invalidQuery(let problems) = error {
                failure = problems
            } else {
                failure = ["Halo couldn’t load the Inbox."]
            }
        }
    }

    private enum Action {
        case evidence
        case person(String)
        case ignore
    }

    private func perform(_ action: Action, on item: GraphInboxItem) {
        guard !actionInFlight, routeIsCurrent else { return }
        let request = self.request
        actionInFlight = true
        actionFailure = nil
        Task {
            defer { actionInFlight = false }
            do {
                let current = try await read(request)
                guard request == self.request, routeIsCurrent else { return }
                guard current.items.contains(item) else { throw StoreError.conflict }
                switch action {
                case .evidence:
                    library.state.open(.graphInboxEvidence(item.id))
                case .person(let id):
                    guard item.candidates.contains(where: { $0.id == id }) else { return }
                    library.state.open(.graphIdentity(id))
                case .ignore:
                    let receipt = try await store.ignoreGraphInboxItem(
                        item, scope: current.scope, generation: current.generation, at: Date())
                    library.registerGraphIdentityUndo(changeSetID: receipt, name: "Ignore Name Suggestion")
                }
            } catch {
                guard request == self.request, routeIsCurrent else { return }
                actionFailure = "Halo couldn’t act on this suggestion. It may have changed."
            }
        }
    }

    private func read(_ request: GraphSectionModel.Request) async throws -> (
        items: [GraphInboxItem], scope: GraphEvidenceScope, generation: VaultExportGeneration
    ) {
        for _ in 0..<3 {
            try Task.checkCancellation()
            do {
                let current = try await request.sourceScope(in: store)
                let items = try await store.graphInbox(scope: current.scope, time: request.time)
                guard try await store.vaultExportGeneration() == current.generation else { continue }
                return (items, current.scope, current.generation)
            } catch StoreError.conflict {
                continue
            }
        }
        throw StoreError.conflict
    }
}
