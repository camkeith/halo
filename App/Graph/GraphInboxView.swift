import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Names that need an answer: first the ones several people share, then the ones nobody added yet.
@MainActor
struct GraphInboxView: View {
    let store: LocalStore
    let library: LibraryWindowModel
    let admission: GraphCanvasAdmission?

    @Environment(\.graphPresentationAccess) private var access
    @State private var model = GraphReviewModel()
    @State private var retry = 0

    private var isCurrent: Bool {
        access?.isCurrent != false && library.state.destination == .section(.inbox) && library.state.path.isEmpty
            && library.state.load == .ready
    }

    private struct LoadKey: Equatable {
        let request: GraphSectionModel.Request
        let current: Bool
        let retry: Int
    }

    var body: some View {
        let request = GraphSectionModel.Request(reviewing: library.state)
        Group {
            switch library.state.load {
            case .loading: ProgressView("Opening library…")
            case .ready:
                if model.failed {
                    EmptyStateView(
                        title: "Couldn’t load Inbox", sentence: "Try reading the names again.",
                        actionTitle: "Try Again", action: { retry += 1 })
                } else if !model.loaded {
                    ProgressView("Checking for names to review…")
                } else if model.shared.isEmpty, model.suggestions.isEmpty {
                    EmptyStateView(
                        title: model.reading ? "Reading your library for names" : "Nothing to review",
                        sentence: model.reading
                            ? "Names from your notes and finished meetings appear here as Halo finds them."
                            : "Halo asks here when a name could mean two people, or when it finds someone new in a note or a finished meeting."
                    )
                } else {
                    list
                }
            default:
                EmptyStateView(title: "Inbox unavailable", sentence: "Open your library to review names.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: LoadKey(request: request, current: isCurrent, retry: retry)) {
            if isCurrent { await model.observe(request, in: store, admission: admission) }
        }
        .task(id: model.reading) {
            if isCurrent { await model.keepReading(store, wake: library.readNames) }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl) {
                if let failure = model.actionFailure {
                    Text(failure).foregroundStyle(HaloTokens.Color.error.color)
                }
                if !model.shared.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        GraphReviewHeader(
                            title: "Who is this?",
                            sentence:
                                "More than one person or company has this name. Your answer covers this name in that one note or meeting."
                        )
                        ForEach(model.shared) { item in
                            GraphSharedNameRow(item: item, hints: model.hints, choose: { answer(item, with: $0) }) {
                                if isCurrent { library.openGraphSource(item.nodeKey) }
                            }
                            .disabled(model.acting)
                            Divider()
                        }
                    }
                }
                GraphNameSuggestionsView(
                    model: model, store: store, library: library, isCurrent: { isCurrent })
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func answer(_ item: GraphInboxItem, with choice: GraphOwnerIdentity?) {
        let request = GraphSectionModel.Request(reviewing: library.state)
        let name = choice == nil ? "Leave Unlinked" : "Choose Name"
        let save: @MainActor () async throws -> String = {
            try await GraphReviewModel.retrying {
                let scope = try await request.sourceScope(in: store).scope
                return try await store.answerGraphInboxItem(item, with: choice, scope: scope, at: Date())
            }
        }
        model.perform(name, library: library, isCurrent: { isCurrent }, save)
    }
}

private struct GraphSharedNameRow: View {
    let item: GraphInboxItem
    let hints: [String: String]
    let choose: (GraphOwnerIdentity?) -> Void
    let open: () -> Void

    var body: some View {
        let title = item.sourceTitle.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
        GraphReviewRow(
            symbol: "person.fill.questionmark", name: item.name, context: item.context,
            source: "\(title), \(item.observedAt.formatted(date: .abbreviated, time: .omitted))"
        ) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                ForEach(Array(item.candidates.enumerated()), id: \.element.id) { index, candidate in
                    Button {
                        choose(candidate)
                    } label: {
                        Text(label(candidate, at: index))
                    }
                    .accessibilityHint("Links \(title) to this record")
                }
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Button("Leave Unlinked") { choose(nil) }
                    Button(item.nodeKey.hasPrefix("note:") ? "Open Note" : "Open Meeting", action: open)
                }
            }
        }
    }

    /// Records that would read the same get a number.
    private func label(_ candidate: GraphOwnerIdentity, at index: Int) -> String {
        func text(_ owner: GraphOwnerIdentity) -> String {
            hints[owner.id].map { "\(owner.displayName), \($0)" } ?? owner.displayName
        }
        let own = text(candidate)
        let repeated = item.candidates.contains { $0.id != candidate.id && text($0) == own }
        return repeated ? "\(own) (\(index + 1))" : own
    }
}
