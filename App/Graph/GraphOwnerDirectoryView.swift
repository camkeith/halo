import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphOwnerDirectoryView: View {
    let store: LocalStore
    let open: (GraphOwnerIdentity) -> Void
    let create: (GraphOwnerIdentity.Kind) -> Void
    var manageContacts: (() -> Void)? = nil
    var contactsSource: (@MainActor () -> VaultContactsReadAccess?)? = nil

    @State private var directory = GraphOwnerDirectoryModel()
    @State private var retry = 0

    var body: some View {
        @Bindable var directory = directory
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
                HStack {
                    Picker("Directory", selection: $directory.kind) {
                        Text("People").tag(GraphOwnerIdentity.Kind.person)
                        Text("Companies").tag(GraphOwnerIdentity.Kind.company)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if directory.kind == .person, let manageContacts {
                        Button("Contacts in Sources", action: manageContacts)
                    }
                    Button(directory.kind == .person ? "New Person…" : "New Company…") {
                        create(directory.kind)
                    }
                    .disabled(directory.failed)
                }

                TextField(directory.kind == .person ? "Search People" : "Search Companies", text: $directory.query)
                    .textFieldStyle(.roundedBorder)

                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(directory.entries, id: \.id) { entry in
                        Button {
                            open(entry)
                        } label: {
                            Label(entry.displayName, systemImage: entry.kind == .person ? "person" : "building.2")
                                .haloTextStyle(HaloTokens.Typography.body)
                                .padding(.vertical, HaloTokens.Spacing.sm)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }

                if directory.failed {
                    Text("Halo couldn’t load the directory.")
                    Button("Try Again") { retry += 1 }
                } else if directory.loading {
                    ProgressView("Loading directory…")
                } else if directory.entries.isEmpty {
                    Text(emptyMessage)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                } else if directory.hasMore {
                    Button("Load More") { directory.loadMore() }
                }

                if directory.kind == .person, directory.query.isEmpty, let access = contactsSource?() {
                    GraphContactNamesView(store: store, access: access)
                        .id(access.id)
                }
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: retry) { await directory.observe(store) }
        .task(id: directory.request) { [request = directory.request] in
            await directory.load(request, from: store)
        }
    }

    private var emptyMessage: String {
        if directory.kind == .person {
            return directory.query.isEmpty ? "No people added yet." : "No matching people."
        }
        return directory.query.isEmpty ? "No companies yet." : "No matching companies."
    }
}

@MainActor
@Observable
final class GraphOwnerDirectoryModel {
    var kind = GraphOwnerIdentity.Kind.person { didSet { selectionChanged() } }
    var query = "" { didSet { selectionChanged() } }
    private(set) var entries: [GraphOwnerIdentity] = []
    private(set) var loading = true
    private(set) var failed = false
    private(set) var request = 0

    var hasMore: Bool { next != nil }

    private var next: GraphOwnerDirectoryCursor?
    private(set) var observing = false

    func observe(_ store: LocalStore) async {
        observing = false
        reset()
        do {
            let changes = try await store.observeOwnerGraphDirectoryChanges()
            for try await _ in changes {
                try Task.checkCancellation()
                observing = true
                reset()
            }
        } catch {
            guard !Task.isCancelled else { return }
            observing = false
            fail()
        }
    }

    func loadMore() {
        guard !loading, next != nil else { return }
        loading = true
        request += 1
    }

    func load(_ requested: Int, from store: LocalStore) async {
        guard observing, loading, requested == request else { return }
        let kind = kind
        let query = query
        var cursor = next
        var restarts = 0
        while requested == request, !Task.isCancelled {
            do {
                let page = try await store.ownerGraphDirectory(kind: kind, matching: query, after: cursor)
                guard requested == request, !Task.isCancelled else { return }
                cursor = page.next
                if page.entries.isEmpty, cursor != nil { continue }
                next = cursor
                entries.append(contentsOf: page.entries)
                loading = false
                return
            } catch StoreError.conflict where restarts < 2 {
                guard requested == request, !Task.isCancelled else { return }
                restarts += 1
                entries = []
                next = nil
                cursor = nil
            } catch {
                guard requested == request, !Task.isCancelled else { return }
                fail()
                return
            }
        }
    }

    private func selectionChanged() {
        if observing { reset() }
    }

    private func reset() {
        entries = []
        next = nil
        failed = false
        loading = true
        request += 1
    }

    private func fail() {
        reset()
        failed = true
        loading = false
    }
}
