import HaloData
import HaloUI
import SwiftUI

/// A name is an imported candidate. Its position distinguishes duplicates within the published snapshot.
@MainActor
struct GraphContactNamesView: View {
    let store: LocalStore
    let access: VaultContactsReadAccess

    @Environment(\.graphPresentationAccess) private var presentation
    @State private var names: [GraphContactCandidate] = []
    @State private var generation: UUID?
    @State private var hasMore = false
    @State private var loading = false
    @State private var failed = false
    @State private var request = 0

    var body: some View {
        Group {
            if isCurrent, access.authorized(), generation != nil || failed || loading {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Divider()
                    Text("Imported Contact Names")
                        .haloTextStyle(HaloTokens.Typography.body)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(names, id: \.position) { candidate in
                        Text(candidate.name)
                            .haloTextStyle(HaloTokens.Typography.body)
                    }
                    if loading {
                        ProgressView("Loading contact names…")
                    } else if failed {
                        Button("Try Again") { request += 1 }
                            .accessibilityLabel("Try loading contact names again")
                    } else if hasMore {
                        Button("Load More") { request += 1 }
                            .accessibilityLabel("Load more contact names")
                    } else if names.isEmpty {
                        Text("No names in this import.")
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
            }
        }
        .task(id: request) { await readPage() }
        .onDisappear { clear() }
    }

    private var isCurrent: Bool {
        presentation?.isCurrent != false && access.mayProceed()
    }

    private func readPage() async {
        guard isCurrent, !Task.isCancelled else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            try await access.wait()
            guard isCurrent, access.authorized(), !Task.isCancelled else {
                clear()
                return
            }
            let active = try await store.graphContactsGeneration(
                revision: access.revision, mayProceed: access.mayProceed)
            guard isCurrent, access.authorized(), !Task.isCancelled else {
                clear()
                return
            }
            guard let active else {
                clear()
                return
            }
            if generation != active {
                names = []
                generation = active
            }
            let offset = names.last.map { $0.position + 1 } ?? 0
            let page = try await store.graphContactsPage(
                generation: active, offset: offset, mayProceed: access.mayProceed)
            guard isCurrent, access.authorized(), !Task.isCancelled else {
                clear()
                return
            }
            names.append(contentsOf: page)
            hasMore = page.count == 32
        } catch {
            clear()
            if isCurrent, access.authorized(), !Task.isCancelled { failed = true }
        }
    }

    private func clear() {
        names = []
        generation = nil
        hasMore = false
    }
}
