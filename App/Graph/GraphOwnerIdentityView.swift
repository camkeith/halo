import HaloCore
import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphOwnerDirectoryRoot: View {
    let store: LocalStore
    let library: LibraryWindowModel
    var admission: GraphCanvasAdmission? = nil
    var contactsSource: (@MainActor () -> VaultContactsReadAccess?)? = nil

    @Environment(\.graphPresentationAccess) private var access
    @State private var newIdentity: GraphIdentityNameEdit?

    var body: some View {
        GraphOwnerDirectoryView(
            store: store,
            open: { identity in
                guard access?.isCurrent != false else { return }
                library.state.open(.graphIdentity(identity.id))
            },
            create: { kind in
                guard access?.isCurrent != false else { return }
                newIdentity = GraphIdentityNameEdit(action: .create(kind))
            },
            library: library, admission: admission, manageContacts: contactsAction, contactsSource: contactsSource
        )
        .sheet(item: $newIdentity) { edit in
            GraphIdentityNameSheet(edit: edit, store: store, library: library) { identity in
                guard access?.isCurrent != false else { return }
                library.state.open(.graphIdentity(identity.id))
            }
            .background(GraphProtectedTransient())
        }
    }
    private var contactsAction: (() -> Void)? {
        guard library.state.registry.shipped.contains(.sources) else { return nil }
        return { openSources() }
    }

    private func openSources() {
        guard access?.isCurrent != false else { return }
        library.state.select(.section(.sources))
    }
}

@MainActor
struct GraphOwnerIdentityView: View {
    let id: String
    let store: LocalStore
    let library: LibraryWindowModel
    let settings: GraphWindowSettings
    var graphInspector: ((GraphOwnerIdentity.Kind, GraphTimeFilter?) -> AnyView?)? = nil

    @Environment(\.graphPresentationAccess) private var access
    private enum Record {
        case loading, missing, failed
        case available(GraphOwnerIdentity)
    }

    @State private var record = Record.loading
    @State private var retry = 0
    @State private var showingGraph = false
    @State private var rename: GraphIdentityNameEdit?
    @State private var workplacePerson: GraphOwnerIdentity?
    @State private var workplaceEdit: GraphWorkplaceEdit?
    @State private var workplaceRequest: UUID?
    @State private var merging: GraphOwnerIdentity?
    @State private var splitting: GraphOwnerIdentity?
    @State private var forgetting: GraphOwnerIdentity?
    @State private var erasing = false

    #if DEBUG
        enum FixtureAction { case merge, split, forget, graph }
        /// Opens a sheet or the Graph inspector of the page on screen for `make snapshots`, as its control does.
        static var fixtureAction: ((FixtureAction) -> Void)?
    #endif

    private var relationshipTime: GraphTimeFilter {
        guard let dates = settings.relationshipDates, dates.identity == id else { return .during(nil) }
        return dates.filter
    }

    var body: some View {
        Group {
            switch record {
            case _ where erasing:
                ProgressView("Forgetting…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .available(let identity):
                ScrollView {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                        Text(identity.displayName)
                            .haloTextStyle(HaloTokens.Typography.titleMeeting)
                            .accessibilityAddTraits(.isHeader)
                        HStack {
                            Button("Rename…") {
                                guard access?.isCurrent != false else { return }
                                rename = GraphIdentityNameEdit(action: .rename(identity))
                            }
                            if identity.kind == .person {
                                Button("Add Workplace…") {
                                    guard access?.isCurrent != false else { return }
                                    workplacePerson = identity
                                }
                            }
                            if graphInspector?(identity.kind, nil) != nil {
                                Button("Graph") { showingGraph.toggle() }
                                    .help("Show what connects to this record")
                            }
                            Menu("More") {
                                Button("Merge…") { present { merging = identity } }
                                Button(
                                    identity.kind == .person ? "Split into Two People…" : "Split into Two Companies…"
                                ) {
                                    present { splitting = identity }
                                }
                                Divider()
                                Button("Move to Trash") { present { library.moveGraphIdentityToTrash(identity) } }
                                Button("Forget…", role: .destructive) { present { forgetting = identity } }
                            }
                            .fixedSize()
                            .accessibilityLabel("More for \(identity.displayName)")
                        }
                        GraphOwnerAliases(owner: identity, store: store, library: library)
                            .id(identity.revision)
                        GraphMergedRecords(owner: identity, store: store, library: library)
                            .id("merged:\(identity.revision)")
                        GraphOwnerTimelineView(
                            store: store, identityID: identity.id,
                            time: relationshipTime, onDateChange: { settings.relationshipDates = (id, $0) },
                            editWorkplace: prepareWorkplaceEdit
                        ) { route in
                            guard access?.isCurrent != false else { return }
                            library.state.open(route)
                        }
                    }
                    .padding(HaloTokens.Spacing.xl2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .inspector(isPresented: $showingGraph) {
                    let time = settings.relationshipDates.flatMap { $0.identity == id ? $0.filter : nil }
                    graphInspector?(identity.kind, time)
                        .inspectorColumnWidth(
                            min: HaloTokens.Layout.inspectorMin, ideal: HaloTokens.Layout.inspectorIdeal,
                            max: HaloTokens.Layout.inspectorMax)
                }
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missing:
                EmptyStateView(title: "Record unavailable", sentence: "This record is no longer in the directory.")
            case .failed:
                EmptyStateView(
                    title: "Couldn’t open this record", sentence: "Try reading it from the library again.",
                    actionTitle: "Try Again", action: { retry += 1 })
            }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: retry) { await observeIdentity() }
        .sheet(item: $rename) { edit in
            GraphIdentityNameSheet(edit: edit, store: store, library: library) { _ in }
                .background(GraphProtectedTransient())
        }
        .sheet(item: $workplacePerson) { person in
            GraphWorkplaceSheet(person: person, store: store, library: library)
                .background(GraphProtectedTransient())
        }
        .sheet(item: $workplaceEdit) { edit in
            GraphWorkplaceEditSheet(edit: edit, store: store, library: library)
                .background(GraphProtectedTransient())
        }
        .sheet(item: $merging) { owner in
            GraphIdentityPickerSheet(
                title: "Merge into \(owner.displayName)",
                message:
                    "Choose the record that is the same \(owner.kind == .person ? "person" : "company"). Its name, other names, workplaces and links move here. You can undo this or separate them later.",
                confirmTitle: "Merge", kind: owner.kind, excluding: owner.id, store: store, library: library,
                undoName: owner.kind == .person ? "Merge People" : "Merge Companies"
            ) { other in
                try await store.mergeGraphIdentity(other, into: owner, at: Date())
            }
            .background(GraphProtectedTransient())
        }
        .sheet(item: $splitting) { owner in
            GraphSplitSheet(owner: owner, store: store, library: library)
                .background(GraphProtectedTransient())
        }
        .sheet(item: $forgetting) { owner in
            HaloDestructiveConfirmation(
                title: "Forget \(owner.displayName)?",
                message:
                    "Halo erases this record now, with its other names, workplaces, links and pinned positions. You can’t undo this. Your notes and meetings keep the name, so Halo may suggest it again.",
                confirmTitle: "Forget", cancel: { forgetting = nil },
                confirm: {
                    forgetting = nil
                    present {
                        erasing = true
                        Task {
                            await library.forgetGraphIdentity(owner)
                            erasing = false
                        }
                    }
                }
            )
            .background(GraphProtectedTransient())
        }
    }

    private func present(_ action: () -> Void) {
        if access?.isCurrent != false { action() }
    }

    private func closeSheets() {
        rename = nil
        workplacePerson = nil
        workplaceEdit = nil
        merging = nil
        splitting = nil
        forgetting = nil
    }

    private func observeIdentity() async {
        let access = self.access
        record = .loading
        guard access?.isCurrent != false else { return }
        do {
            for try await item in try await store.observeOwnerGraphIdentity(id: id) {
                guard !Task.isCancelled, access?.isCurrent != false else { return }
                record = item.map(Record.available) ?? .missing
                if item == nil { closeSheets() }
                #if DEBUG
                    Self.fixtureAction = { action in
                        switch action {
                        case .merge: merging = item
                        case .split: splitting = item
                        case .forget: forgetting = item
                        case .graph: showingGraph = true
                        }
                    }
                #endif
            }
        } catch {
            guard !Task.isCancelled, access?.isCurrent != false else { return }
            record = .failed
            closeSheets()
        }
    }

    private func prepareWorkplaceEdit(
        _ evidenceID: String, scope: GraphEvidenceScope, time: GraphTimeFilter, action: GraphWorkplaceAction
    ) {
        let request = UUID()
        let access = self.access
        workplaceRequest = request
        Task {
            let target = try? await store.workplaceTarget(
                evidenceID: evidenceID, scope: scope, time: time, action: action)
            guard workplaceRequest == request, access?.isCurrent != false,
                library.state.path.last == .graphIdentity(id), relationshipTime == time
            else { return }
            workplaceRequest = nil
            guard let target else {
                library.host.postOutcome(.changeNotMade(.failed))
                return
            }
            workplaceEdit = GraphWorkplaceEdit(target: target, action: action)
        }
    }
}

@MainActor
private struct GraphWorkplaceSheet: View {
    let person: GraphOwnerIdentity
    let store: LocalStore
    let library: LibraryWindowModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.graphPresentationAccess) private var access
    @State private var directory = GraphOwnerDirectoryModel()
    @State private var companyID: String?
    @State private var starts = Date()
    @State private var includesTime = false
    @State private var retry = 0
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        @Bindable var directory = directory
        let calendar = library.state.calendar
        let company = directory.entries.first { $0.id == companyID }
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text("Add Workplace")
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Search Companies", text: $directory.query)
                .textFieldStyle(.roundedBorder)
            if directory.failed {
                Text("Halo couldn’t load the companies.")
                Button("Try Again") { retry += 1 }
            } else if directory.loading && directory.entries.isEmpty {
                ProgressView("Loading companies…")
            } else if directory.entries.isEmpty {
                Text(
                    directory.query.isEmpty
                        ? "Create a company in People to add a workplace." : "No matching companies.")
            } else {
                List(directory.entries, id: \.id, selection: $companyID) { company in
                    Text(company.displayName).tag(company.id)
                }
                .accessibilityLabel("Companies")
                .frame(height: 150)
                if directory.hasMore {
                    Button("Load More") { directory.loadMore() }
                        .disabled(directory.loading)
                }
            }
            DateField(
                "Starts", selection: $starts, mode: includesTime ? .dateAndTime : .date,
                timeZone: calendar.timeZone, preference: .recent, registersUndo: false
            )
            .id(includesTime)
            Toggle("Include time", isOn: $includesTime)
            if let error { Text(error).foregroundStyle(HaloTokens.Color.error.color) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Add") {
                    guard let company, access?.isCurrent != false else { return }
                    guard
                        let start = GraphRelationshipBound(
                            displayedDate: starts, includesTime: includesTime, calendar: calendar
                        )
                    else {
                        error = "Choose a valid start date."
                        return
                    }
                    saving = true
                    Task { await add(company, start: start) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(company == nil)
            }
        }
        .disabled(saving)
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 400)
        .task(id: retry) {
            directory.kind = .company
            await directory.observe(store)
        }
        .task(id: directory.request) { [request = directory.request] in
            await directory.load(request, from: store)
        }
        .onChange(of: directory.query) {
            companyID = nil
            error = nil
        }
        .onChange(of: companyID) { error = nil }
        .onChange(of: starts) { error = nil }
    }

    private func add(_ company: GraphOwnerIdentity, start: GraphRelationshipBound) async {
        defer { saving = false }
        guard access?.isCurrent != false else { return }
        do {
            let edit = try await store.createWorksAt(person: person, company: company, start: start, at: Date())
            library.registerGraphIdentityUndo(changeSetID: edit.changeSetID, name: "Add Workplace")
            if access?.isCurrent != false { dismiss() }
        } catch StoreError.conflict {
            error = "That workplace overlaps an existing one, or a record changed. Check the dates and try again."
        } catch StoreError.invalidQuery {
            error = "Choose a valid start date."
        } catch {
            self.error = "Halo couldn’t add the workplace. Try again."
        }
    }
}

private struct GraphWorkplaceEdit: Identifiable {
    let target: GraphWorkplaceTarget
    let action: GraphWorkplaceAction
    var id: String { target.id }
}

@MainActor
private struct GraphWorkplaceEditSheet: View {
    let edit: GraphWorkplaceEdit
    let store: LocalStore
    let library: LibraryWindowModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.graphPresentationAccess) private var access
    @State private var ends = Date()
    @State private var includesTime = false
    @State private var saving = false

    private var target: GraphWorkplaceTarget { edit.target }

    var body: some View {
        let calendar = library.state.calendar
        let start = target.relationship.start
        let end = GraphRelationshipBound(displayedDate: ends, includesTime: includesTime, calendar: calendar)
        let isInvalid = edit.action == .end && (end.map { $0.instant <= start.instant } ?? true)
        var style = Date.FormatStyle(date: .abbreviated, time: start.precision == .day ? .omitted : .shortened)
        style.timeZone = TimeZone(identifier: start.zone) ?? calendar.timeZone
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(edit.action.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            Text("\(target.person.displayName) · \(target.company.displayName)")
            if edit.action == .end {
                Text("Started \(start.instant.formatted(style))")
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                DateField(
                    "Until", selection: $ends, mode: includesTime ? .dateAndTime : .date,
                    timeZone: calendar.timeZone, preference: .recent, isInvalid: isInvalid, registersUndo: false
                )
                .id(includesTime)
                Toggle("Include time", isOn: $includesTime)
                if isInvalid {
                    Text("Choose an end after the start.")
                        .foregroundStyle(HaloTokens.Color.error.color)
                }
            } else {
                Text("Remove this workplace from People and Graph? You can undo this change.")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button(edit.action.title, role: edit.action == .remove ? .destructive : nil) {
                    guard !isInvalid, access?.isCurrent != false else { return }
                    saving = true
                    Task { await save(end) }
                }
                .keyboardShortcut(edit.action == .end ? .defaultAction : nil)
                .disabled(isInvalid)
            }
        }
        .disabled(saving)
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 400)
    }

    private func save(_ end: GraphRelationshipBound?) async {
        defer { saving = false }
        guard access?.isCurrent != false else { return }
        do {
            let change: GraphRelationshipEdit
            switch edit.action {
            case .end:
                guard let end else { return }
                change = try await store.endWorksAt(
                    id: target.id, expectedRevision: target.relationship.revision, person: target.person,
                    company: target.company, end: end, at: Date())
            case .remove:
                change = try await store.removeWorksAt(target, at: Date())
            }
            library.registerGraphIdentityUndo(changeSetID: change.changeSetID, name: edit.action.title)
            if access?.isCurrent != false { dismiss() }
        } catch {
            library.host.postOutcome(.changeNotMade(LibraryWindowModel.refusal(error)))
        }
    }
}

extension GraphRelationshipBound {
    init?(displayedDate: Date, includesTime: Bool, calendar: Calendar) {
        guard let interval = calendar.dateInterval(of: includesTime ? .minute : .day, for: displayedDate) else {
            return nil
        }
        self.init(
            instant: interval.start, zone: calendar.timeZone.identifier, precision: includesTime ? .instant : .day)
    }
}

@MainActor
private struct GraphOwnerAliases: View {
    let owner: GraphOwnerIdentity
    let store: LocalStore
    let library: LibraryWindowModel

    @Environment(\.graphPresentationAccess) private var access
    @Environment(\.graphAdmission) private var admission
    @State private var aliases = [GraphOwnerAlias]()
    @State private var edit: GraphIdentityNameEdit?
    @State private var failed = false
    @State private var retry = 0
    @State private var removing = false

    private var current: Bool {
        access?.isCurrent != false && library.state.path.last == .graphIdentity(owner.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            HStack {
                Text("Other names")
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .accessibilityAddTraits(.isHeader)
                Button("Add Name…") {
                    guard current else { return }
                    edit = GraphIdentityNameEdit(action: .addAlias(owner))
                }
            }
            ForEach(aliases) { alias in
                HStack {
                    Text(alias.spelling)
                    Button("Remove") {
                        guard current, !removing else { return }
                        removing = true
                        Task { await remove(alias) }
                    }
                    .accessibilityLabel("Remove the name \(alias.spelling)")
                    .disabled(removing)
                }
            }
            if aliases.isEmpty, !failed {
                Text(
                    owner.kind == .person
                        ? "Halo links this full name. Add a first name or nickname to link those too."
                        : "Halo links this exact name. Add a short name to link that too."
                )
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            }
            if failed {
                Text("Couldn’t load other names.")
                Button("Try Again") { if current { retry += 1 } }
            }
        }
        .sheet(item: $edit) { draft in
            GraphIdentityNameSheet(edit: draft, store: store, library: library) { _ in }
                .background(GraphProtectedTransient())
        }
        .task(id: retry) { await observe() }
    }

    private func observe() async {
        failed = false
        do {
            for try await _ in try await store.observeGraphTimelineChanges() {
                guard !Task.isCancelled, access?.isCurrent != false else { return }
                let rows = try await readAliases()
                guard !Task.isCancelled, current else { return }
                aliases = rows
            }
        } catch {
            guard !Task.isCancelled, access?.isCurrent != false else { return }
            aliases = []
            failed = true
        }
    }

    private func readAliases() async throws -> [GraphOwnerAlias] {
        let scope = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: true)
        for attempt in 0..<3 {
            try Task.checkCancellation()
            guard current else { throw CancellationError() }
            do {
                try await admission?.wait()
                return try await store.graphAliases(for: [owner.id], scope: scope, time: .during(nil))
            } catch StoreError.conflict where attempt < 2 {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        throw StoreError.conflict
    }

    private func remove(_ alias: GraphOwnerAlias) async {
        defer { removing = false }
        guard current else { return }
        do {
            let receipt = try await store.removeGraphAlias(alias, from: owner, at: Date())
            library.registerGraphIdentityUndo(changeSetID: receipt, name: "Remove Name")
        } catch {
            library.host.postOutcome(.changeNotMade(LibraryWindowModel.refusal(error)))
        }
    }
}

/// Records folded into this one, each with a way out.
@MainActor
private struct GraphMergedRecords: View {
    let owner: GraphOwnerIdentity
    let store: LocalStore
    let library: LibraryWindowModel

    @Environment(\.graphPresentationAccess) private var access
    @Environment(\.graphAdmission) private var admission
    @State private var merged = [GraphMergedIdentity]()
    @State private var separating = false

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if !merged.isEmpty {
                Text("Merged records")
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(merged) { item in
                    HStack {
                        Text("\(item.displayName), \(item.mergedAt.formatted(date: .abbreviated, time: .omitted))")
                        Button("Separate") {
                            guard access?.isCurrent != false, !separating else { return }
                            separating = true
                            Task { await separate(item) }
                        }
                        .accessibilityLabel("Separate \(item.displayName)")
                        .disabled(separating)
                    }
                }
            }
        }
        .task {
            do {
                for try await _ in try await store.observeGraphReviewChanges() {
                    let rows = try await GraphReviewModel.retrying {
                        try await admission?.wait()
                        return try await store.mergedGraphIdentities(into: owner.id)
                    }
                    guard !Task.isCancelled, access?.isCurrent != false else { return }
                    merged = rows
                }
            } catch {
                if !Task.isCancelled { merged = [] }
            }
        }
    }

    private func separate(_ item: GraphMergedIdentity) async {
        defer { separating = false }
        do {
            let set = try await store.separateGraphIdentity(item.id, from: owner, at: Date())
            library.registerGraphIdentityUndo(changeSetID: set, name: "Separate Records")
            library.readNames(24)
        } catch {
            library.host.postOutcome(.changeNotMade(LibraryWindowModel.refusal(error)))
        }
    }
}

/// Two people can share one name. A second record makes every shared mention a question for the owner.
@MainActor
private struct GraphSplitSheet: View {
    let owner: GraphOwnerIdentity
    let store: LocalStore
    let library: LibraryWindowModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.graphPresentationAccess) private var access
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        let person = owner.kind == .person
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(person ? "Split into Two People" : "Split into Two Companies")
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            Text(
                "Halo adds a second \(owner.displayName). Notes and meetings with this name wait in Inbox until you choose who each one means. Other names and workplaces stay on this record."
            )
            .fixedSize(horizontal: false, vertical: true)
            if failed {
                Text("Halo couldn’t split this record. Try again.").foregroundStyle(HaloTokens.Color.error.color)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Split") {
                    guard access?.isCurrent != false else { return }
                    saving = true
                    Task { await split() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(saving)
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 400)
    }

    private func split() async {
        defer { saving = false }
        do {
            let edit = try await store.createGraphIdentity(kind: owner.kind, displayName: owner.displayName, at: Date())
            library.registerGraphIdentityUndo(
                changeSetID: edit.changeSetID, name: owner.kind == .person ? "Split Person" : "Split Company")
            library.readNames(24)
            guard access?.isCurrent != false else { return }
            dismiss()
            if library.state.ownedSections.contains(.inbox) { library.state.select(.section(.inbox)) }
        } catch {
            failed = true
        }
    }
}

private struct GraphIdentityNameEdit: Identifiable {
    enum Action {
        case create(GraphOwnerIdentity.Kind)
        case rename(GraphOwnerIdentity)
        case addAlias(GraphOwnerIdentity)
    }

    let id = UUID()
    let action: Action

    var title: String {
        switch action {
        case .create(.person): "New Person"
        case .create(.company): "New Company"
        case .rename(let owner): owner.kind == .person ? "Rename Person" : "Rename Company"
        case .addAlias: "Add Name"
        }
    }
}

@MainActor
private struct GraphIdentityNameSheet: View {
    let edit: GraphIdentityNameEdit
    let store: LocalStore
    let library: LibraryWindowModel
    let onSave: (GraphOwnerIdentity) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.graphPresentationAccess) private var access
    @FocusState private var focused: Bool
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false

    private var current: Bool {
        guard access?.isCurrent != false else { return false }
        guard case .addAlias(let owner) = edit.action else { return true }
        return library.state.path.last == .graphIdentity(owner.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(edit.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Name", text: $name)
                .focused($focused)
                .onChange(of: name) { error = nil }
            if let error { Text(error).foregroundStyle(HaloTokens.Color.error.color) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(saving)
                Button("Save") {
                    guard current else { return }
                    saving = true
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 400)
        .task {
            if case .rename(let owner) = edit.action { name = owner.displayName }
            focused = true
        }
    }

    private func save() async {
        defer { saving = false }
        guard current else { return }
        do {
            let result: GraphIdentityEdit?
            switch edit.action {
            case .addAlias(let owner):
                let alias = try await store.confirmGraphAlias(name, for: owner, at: Date())
                library.registerGraphIdentityUndo(changeSetID: alias.revision, name: edit.title)
                library.readNames(24)
                if current { dismiss() }
                return
            case .rename(let owner):
                result = try await store.renameGraphIdentity(
                    id: owner.id, expectedRevision: owner.revision, to: name, at: Date())
            case .create(let kind):
                result = try await store.createGraphIdentity(kind: kind, displayName: name, at: Date())
            }
            if let result {
                library.registerGraphIdentityUndo(changeSetID: result.changeSetID, name: edit.title)
                library.readNames(24)
            }
            guard current else { return }
            dismiss()
            if let result { onSave(result.identity) }
        } catch StoreError.conflict {
            error = "This record changed. Close this sheet and try again."
        } catch StoreError.invalidText {
            error = "Enter a name up to 160 characters, without an email address."
        } catch {
            self.error = "Halo couldn’t save this record. Try again."
        }
    }
}
