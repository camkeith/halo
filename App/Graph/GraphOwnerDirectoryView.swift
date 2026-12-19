import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphOwnerDirectoryView: View {
    let store: LocalStore
    let open: (GraphOwnerIdentity) -> Void
    let create: (GraphOwnerIdentity.Kind) -> Void
    var library: LibraryWindowModel? = nil
    var admission: GraphCanvasAdmission? = nil
    var manageContacts: (() -> Void)? = nil
    var contactsSource: (@MainActor () -> VaultContactsReadAccess?)? = nil

    @State private var directory = GraphOwnerDirectoryModel()
    @State private var retry = 0
    @State private var review = GraphReviewModel()
    @Environment(\.graphPresentationAccess) private var access
    @Environment(\.graphAdmission) private var reads

    private var isCurrent: Bool {
        guard let library else { return false }
        return access?.isCurrent != false && library.state.destination == .section(.people)
            && library.state.path.isEmpty && library.state.load == .ready
    }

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
                            Label {
                                GraphDirectoryName(entry: entry, entries: directory.entries, store: store)
                            } icon: {
                                Image(systemName: entry.kind == .person ? "person" : "building.2")
                            }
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
                    if directory.query.isEmpty {
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                            Text(directory.kind == .person ? "No people yet" : "No companies yet")
                                .haloTextStyle(HaloTokens.Typography.titleEmpty)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                            Text(
                                "Add a name and Halo links the notes and finished meetings that mention it, with their dates. Dictations stay out."
                            )
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, HaloTokens.Spacing.md)
                    } else {
                        Text(directory.kind == .person ? "No matching people." : "No matching companies.")
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                } else if directory.hasMore {
                    Button("Load More") { directory.loadMore() }
                }

                if let library, directory.query.isEmpty { found(library) }

                if directory.kind == .person, directory.query.isEmpty, let library, let access = contactsSource?() {
                    GraphContactNamesView(store: store, access: access, library: library)
                        .id(access.id)
                }
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: retry) { await directory.observe(store) }
        .task(id: directory.request) { [request = directory.request] in
            await directory.load(request, from: store, admission: reads)
        }
        .task(id: isCurrent) {
            guard isCurrent, let library else { return }
            await review.observe(.init(reviewing: library.state), in: store, admission: admission)
        }
        .task(id: review.reading) {
            if isCurrent, let library { await review.keepReading(store, wake: library.readNames) }
        }
    }

    @ViewBuilder private func found(_ library: LibraryWindowModel) -> some View {
        let count = GraphNameSuggestionsView.shown(review.suggestions, kind: directory.kind, limit: .max).count
        if let failure = review.actionFailure {
            Text(failure).foregroundStyle(HaloTokens.Color.error.color)
        }
        GraphNameSuggestionsView(
            model: review, store: store, library: library, kind: directory.kind, limit: 5, isCurrent: { isCurrent })
        if count > 5 || !review.shared.isEmpty, library.state.ownedSections.contains(.inbox) {
            Button("Review All in Inbox") {
                if isCurrent { library.state.select(.section(.inbox)) }
            }
        }
        if count == 0, review.reading {
            Text("Reading your notes and meetings for names…")
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
    }
}

/// A name in a list of records. Two records with one name also say what tells them apart.
@MainActor
struct GraphDirectoryName: View {
    let entry: GraphOwnerIdentity
    let entries: [GraphOwnerIdentity]
    let store: LocalStore

    @Environment(\.graphPresentationAccess) private var access
    @Environment(\.graphAdmission) private var admission
    @State private var hint: String?

    private var sharesName: Bool {
        entries.contains {
            $0.id != entry.id && $0.displayName.caseInsensitiveCompare(entry.displayName) == .orderedSame
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(entry.displayName)
            if sharesName, let hint {
                Text(hint)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .task(id: sharesName) {
            guard sharesName else { return }
            let found = try? await GraphReviewModel.hint(
                for: entry.id, scope: GraphOwnerTimelineModel.scope, in: store, admission: admission)
            if !Task.isCancelled, access?.isCurrent != false { hint = found }
        }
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

    func load(_ requested: Int, from store: LocalStore, admission: GraphCanvasAdmission? = nil) async {
        guard observing, loading, requested == request else { return }
        let kind = kind
        let query = query
        var cursor = next
        var restarts = 0
        while requested == request, !Task.isCancelled {
            do {
                try await admission?.wait()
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
