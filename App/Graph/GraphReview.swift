import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Names that wait for the owner: shared names in notes and meetings, and names nobody added yet. The Inbox, People
/// and an empty Graph read the same lists.
@MainActor @Observable
final class GraphReviewModel {
    private(set) var shared: [GraphInboxItem] = []
    private(set) var suggestions: [GraphNameSuggestion] = []
    /// What tells two people with one name apart, by identity id.
    private(set) var hints: [String: String] = [:]
    private(set) var loaded = false
    private(set) var failed = false
    private(set) var problems: [String] = []
    /// Notes or meetings still wait to be read for names.
    private(set) var reading = false
    private(set) var acting = false
    var actionFailure: String?

    private var request: GraphSectionModel.Request?
    private var observation = UUID()

    func observe(
        _ request: GraphSectionModel.Request, in store: LocalStore, admission: GraphCanvasAdmission?
    ) async {
        let id = UUID()
        observation = id
        if self.request != request { clear() }
        self.request = request
        failed = false
        problems = []
        do {
            for try await _ in try await store.observeGraphReviewChanges() {
                try await admission?.wait()
                let found = try await read(request, in: store)
                let pending = try await store.graphNamesPending()
                guard observation == id, !Task.isCancelled else { return }
                shared = found.shared
                suggestions = found.suggestions
                reading = pending
                loaded = true
                await readHints(store, scope: found.scope, observation: id, admission: admission)
            }
        } catch {
            guard observation == id, !Task.isCancelled else { return }
            clear()
            if case GraphSourceScopeError.invalidQuery(let problems) = error { self.problems = problems }
            failed = true
        }
    }

    /// Keeps the background reader going while a page that shows these names is open.
    func keepReading(_ store: LocalStore, wake: @MainActor (Int) -> Void) async {
        while reading, !Task.isCancelled {
            wake(50)
            do {
                try await Task.sleep(for: .seconds(5))
                reading = try await store.graphNamesPending()
            } catch {
                return
            }
        }
    }

    /// Runs one journaled answer. The list follows through the observation.
    func perform(
        _ name: String, library: LibraryWindowModel, isCurrent: @escaping @MainActor () -> Bool,
        _ action: @escaping @MainActor () async throws -> String
    ) {
        guard !acting, isCurrent() else { return }
        acting = true
        actionFailure = nil
        Task {
            defer { acting = false }
            do {
                let set = try await action()
                library.registerGraphIdentityUndo(changeSetID: set, name: name)
                library.readNames(24)
            } catch {
                guard isCurrent() else { return }
                actionFailure = "That didn’t go through. The note or meeting may have changed. Try again."
            }
        }
    }

    private func clear() {
        shared = []
        suggestions = []
        hints = [:]
        loaded = false
    }

    private func read(_ request: GraphSectionModel.Request, in store: LocalStore) async throws -> (
        shared: [GraphInboxItem], suggestions: [GraphNameSuggestion], scope: GraphEvidenceScope
    ) {
        try await Self.retrying {
            let current = try await request.sourceScope(in: store)
            let shared = try await store.graphInbox(scope: current.scope, time: request.time)
            let suggestions = try await store.graphNameSuggestions(scope: current.scope)
            return (shared, suggestions, current.scope)
        }
    }

    private func readHints(
        _ store: LocalStore, scope: GraphEvidenceScope, observation id: UUID, admission: GraphCanvasAdmission?
    ) async {
        let people = Set(shared.flatMap(\.candidates).map(\.id))
        hints = hints.filter { people.contains($0.key) }
        for person in people.sorted().prefix(40) {
            let hint = try? await Self.hint(for: person, scope: scope, in: store, admission: admission)
            guard observation == id, !Task.isCancelled else { return }
            hints[person] = hint
        }
    }

    /// What tells one record from another with the same name.
    static func hint(
        for id: String, scope: GraphEvidenceScope, in store: LocalStore, admission: GraphCanvasAdmission?
    ) async throws -> String {
        try await retrying {
            try await admission?.wait()
            let query = GraphNeighborQuery(nodeID: id, scope: scope, time: .during(nil), includeMentions: true)
            let page = try await store.graphTimeline(query, after: nil)
            if let work = page.rows.first(where: { $0.predicate == .worksAt && $0.status == .accepted }) {
                return work.source.id == id ? "Works at \(work.target.title)" : "\(work.source.title) works here"
            }
            if let alias = try await store.graphAliases(for: [id], scope: scope, time: .during(nil)).first {
                return "Also \(alias.spelling)"
            }
            if let mention = page.rows.first(where: { $0.predicate == .mentions }) {
                return "In \(mention.source.title)"
            }
            return "Nothing linked yet"
        }
    }

    /// The sidebar's Inbox count: names that could mean two people. Suggestions are not counted, they can wait.
    static func watchInbox(
        _ library: LibraryWindowModel, in store: LocalStore, admission: GraphCanvasAdmission?
    ) async {
        do {
            for try await _ in try await store.observeGraphReviewChanges() {
                try await admission?.wait()
                let request = GraphSectionModel.Request(reviewing: library.state)
                let count = try? await retrying {
                    let scope = try await request.sourceScope(in: store).scope
                    return try await store.graphInbox(scope: scope).count
                }
                guard !Task.isCancelled else { return }
                if let count, library.state.inboxCount != count { library.state.inboxCount = count }
                // Background indexing reports every step. One count a second is enough.
                try await Task.sleep(for: .seconds(1))
            }
        } catch {
            if !Task.isCancelled { library.state.inboxCount = 0 }
        }
    }

    /// Background indexing can commit between two reads. Ask again a few times before giving up.
    static func retrying<Value: Sendable>(_ body: @MainActor () async throws -> Value) async throws -> Value {
        var attempt = 0
        while true {
            do {
                return try await body()
            } catch StoreError.conflict where attempt < 8 {
                attempt += 1
                try await Task.sleep(for: .milliseconds(40 * attempt))
            }
        }
    }
}

extension GraphSectionModel.Request {
    /// Every note and finished meeting, whatever the Lens shows.
    @MainActor init(reviewing state: LibraryWindowState) {
        self.init(
            query: "", tagPaths: [], includeNotes: state.registry.shipped.contains(.notes),
            includeMeetings: state.registry.shipped.contains(.meetings),
            ownerIdentities: state.registry.shipped.contains(.people), calendar: state.calendar, time: .during(nil))
    }
}

/// Names found in notes and meetings. Nothing links until the owner adds one.
@MainActor
struct GraphNameSuggestionsView: View {
    let model: GraphReviewModel
    let store: LocalStore
    let library: LibraryWindowModel
    var kind: GraphOwnerIdentity.Kind? = nil
    var limit = Int.max
    let isCurrent: @MainActor () -> Bool

    @State private var naming: GraphNameSuggestion?

    static func shown(
        _ suggestions: [GraphNameSuggestion], kind: GraphOwnerIdentity.Kind?, limit: Int
    ) -> [GraphNameSuggestion] {
        Array(suggestions.lazy.filter { kind == nil || $0.kind == kind }.prefix(limit))
    }

    var body: some View {
        let shown = Self.shown(model.suggestions, kind: kind, limit: limit)
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                GraphReviewHeader(
                    title: "Names Halo found",
                    sentence: "From your notes and finished meetings, on this Mac. Nothing links until you add a name.")
                ForEach(shown) { suggestion in
                    GraphReviewRow(
                        symbol: suggestion.kind == .person ? "person" : "building.2", name: suggestion.name,
                        context: suggestion.context, source: Self.source(suggestion)
                    ) {
                        Button(suggestion.kind == .person ? "Add Person" : "Add Company") {
                            add(suggestion, as: suggestion.kind)
                        }
                        .accessibilityLabel(
                            "Add \(suggestion.name) to \(suggestion.kind == .person ? "People" : "Companies")")
                        Button("Dismiss") {
                            model.perform("Dismiss Name", library: library, isCurrent: isCurrent) {
                                try await store.dismissGraphNameSuggestion(suggestion, at: Date())
                            }
                        }
                        .accessibilityLabel("Dismiss \(suggestion.name)")
                        Menu("More") {
                            Button(suggestion.kind == .person ? "Add as Company" : "Add as Person") {
                                add(suggestion, as: suggestion.kind == .person ? .company : .person)
                            }
                            Button("Same As…") { if isCurrent() { naming = suggestion } }
                            Divider()
                            ForEach(suggestion.sources) { source in
                                Button("Open \(source.title?.isEmpty == false ? source.title! : "Untitled")") {
                                    guard isCurrent() else { return }
                                    open(source.id)
                                }
                            }
                        }
                        .fixedSize()
                        .accessibilityLabel("More for \(suggestion.name)")
                    }
                    .disabled(model.acting)
                    Divider()
                }
            }
            .sheet(item: $naming) { suggestion in
                GraphIdentityPickerSheet(
                    title: "Who is “\(suggestion.name)”?",
                    message:
                        "Halo adds “\(suggestion.name)” as another name and links the notes and meetings that use it.",
                    confirmTitle: "Same Person or Company", kind: suggestion.kind, fixedKind: false, store: store,
                    library: library, undoName: "Add Name"
                ) { owner in
                    try await store.confirmGraphNameSuggestion(suggestion, means: owner, at: Date())
                }
                .background(GraphProtectedTransient())
            }
        }
    }

    private func add(_ suggestion: GraphNameSuggestion, as kind: GraphOwnerIdentity.Kind) {
        model.perform(kind == .person ? "Add Person" : "Add Company", library: library, isCurrent: isCurrent) {
            try await store.addGraphNameSuggestion(suggestion, as: kind, at: Date()).changeSetID
        }
    }

    private func open(_ nodeKey: String) { library.openGraphSource(nodeKey) }

    static func source(_ suggestion: GraphNameSuggestion) -> String {
        guard let first = suggestion.sources.first else { return "" }
        let title = first.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
        let place = "\(title), \(first.date.formatted(date: .abbreviated, time: .omitted))"
        let more = suggestion.sourceCount - 1
        return more > 0 ? "\(place), and \(more) more" : place
    }
}

struct GraphReviewHeader: View {
    let title: String
    let sentence: String

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            Text(sentence)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, HaloTokens.Spacing.sm)
    }
}

/// One name with the words around it, where it was written, and its actions.
struct GraphReviewRow<Actions: View>: View {
    let symbol: String
    let name: String
    let context: String
    let source: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
            Image(systemName: symbol)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Text(name)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .accessibilityAddTraits(.isHeader)
                if !context.isEmpty {
                    Text("“\(context)”")
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(source)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                HStack(spacing: HaloTokens.Spacing.sm) { actions }
                    .padding(.top, HaloTokens.Spacing.xs)
            }
        }
        .padding(.vertical, HaloTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Chooses one person or company the owner already added.
@MainActor
struct GraphIdentityPickerSheet: View {
    let title: String
    let message: String
    let confirmTitle: String
    let kind: GraphOwnerIdentity.Kind
    var fixedKind = true
    var excluding: String? = nil
    let store: LocalStore
    let library: LibraryWindowModel
    let undoName: String
    /// Returns the change set its Undo reverts.
    let confirm: @MainActor (GraphOwnerIdentity) async throws -> String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.graphPresentationAccess) private var access
    @Environment(\.graphAdmission) private var admission
    @State private var directory = GraphOwnerDirectoryModel()
    @State private var selection: String?
    @State private var retry = 0
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        @Bindable var directory = directory
        let entries = directory.entries.filter { $0.id != excluding }
        let chosen = entries.first { $0.id == selection }
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            if !fixedKind {
                Picker("Directory", selection: $directory.kind) {
                    Text("People").tag(GraphOwnerIdentity.Kind.person)
                    Text("Companies").tag(GraphOwnerIdentity.Kind.company)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            TextField("Search", text: $directory.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(directory.kind == .person ? "Search People" : "Search Companies")
            Group {
                if directory.failed {
                    VStack(alignment: .leading) {
                        Text("Halo couldn’t load the directory.")
                        Button("Try Again") { retry += 1 }
                    }
                } else if directory.loading && entries.isEmpty {
                    ProgressView("Loading directory…")
                } else if entries.isEmpty {
                    Text(directory.query.isEmpty ? "Nobody else is here yet." : "No matches.")
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                } else {
                    List(entries, id: \.id, selection: $selection) { entry in
                        GraphDirectoryName(entry: entry, entries: directory.entries, store: store).tag(entry.id)
                    }
                    .accessibilityLabel(directory.kind == .person ? "People" : "Companies")
                    .overlay(alignment: .bottomTrailing) {
                        if directory.hasMore {
                            Button("Load More") { directory.loadMore() }
                                .disabled(directory.loading)
                                .padding(HaloTokens.Spacing.sm)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 160, maxHeight: 160, alignment: .topLeading)
            if failed {
                Text("This record changed. Choose again.").foregroundStyle(HaloTokens.Color.error.color)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button(confirmTitle) {
                    guard let chosen, access?.isCurrent != false else { return }
                    saving = true
                    Task { await save(chosen) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
        }
        .disabled(saving)
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 420)
        .task(id: retry) {
            directory.kind = kind
            await directory.observe(store)
        }
        .task(id: directory.request) { [request = directory.request] in
            await directory.load(request, from: store, admission: admission)
        }
        .onChange(of: selection) { failed = false }
    }

    private func save(_ owner: GraphOwnerIdentity) async {
        defer { saving = false }
        do {
            let set = try await confirm(owner)
            library.registerGraphIdentityUndo(changeSetID: set, name: undoName)
            library.readNames(24)
            if access?.isCurrent != false { dismiss() }
        } catch {
            failed = true
        }
    }
}
