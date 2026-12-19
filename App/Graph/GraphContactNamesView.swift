import HaloData
import HaloUI
import SwiftUI

/// A name is an imported candidate. Its position distinguishes duplicates within the published snapshot.
@MainActor
struct GraphContactNamesView: View {
    let store: LocalStore
    let access: VaultContactsReadAccess
    let library: LibraryWindowModel

    @Environment(\.graphPresentationAccess) private var presentation
    @State private var names: [GraphContactCandidate] = []
    @State private var generation: UUID?
    @State private var hasMore = false
    @State private var loading = false
    @State private var failed = false
    @State private var request = 0
    @State private var added: Set<Int> = []
    @State private var adding = false

    var body: some View {
        Group {
            if isCurrent, access.authorized(), generation != nil || failed || loading {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Divider()
                    Text("Imported Contact Names")
                        .haloTextStyle(HaloTokens.Typography.body)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(names, id: \.position) { candidate in
                        HStack {
                            Text(candidate.name)
                                .haloTextStyle(HaloTokens.Typography.body)
                            Spacer()
                            if added.contains(candidate.position) {
                                Text("Added").foregroundStyle(HaloTokens.Color.ink2.color)
                            } else {
                                Button("Add Person") {
                                    guard isCurrent, !adding else { return }
                                    adding = true
                                    Task { await add(candidate) }
                                }
                                .accessibilityLabel("Add \(candidate.name) to People")
                                .disabled(adding)
                            }
                        }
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

    /// The owner's own record from here on: Forget in Sources removes the imported names, not this person.
    private func add(_ candidate: GraphContactCandidate) async {
        defer { adding = false }
        do {
            let edit = try await store.createGraphIdentity(kind: .person, displayName: candidate.name, at: Date())
            added.insert(candidate.position)
            library.registerGraphIdentityUndo(changeSetID: edit.changeSetID, name: "Add Person")
            library.readNames(24)
        } catch {
            library.host.postOutcome(.changeNotMade(LibraryWindowModel.refusal(error)))
        }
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
                added = []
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
