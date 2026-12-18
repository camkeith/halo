import HaloCore
import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphOwnerDirectoryRoot: View {
    let store: LocalStore
    let library: LibraryWindowModel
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
            manageContacts: contactsAction, contactsSource: contactsSource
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
    var graphInspector: ((GraphTimeFilter?) -> AnyView?)? = nil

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

    private var relationshipTime: GraphTimeFilter {
        guard let dates = settings.relationshipDates, dates.identity == id else { return .during(nil) }
        return dates.filter
    }

    var body: some View {
        Group {
            switch record {
            case .available(let identity):
                ScrollView {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                        Text(identity.displayName)
                            .haloTextStyle(HaloTokens.Typography.headline)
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
                                if graphInspector?(nil) != nil {
                                    Button("Graph") { showingGraph.toggle() }
                                        .help("Show the person’s Graph inspector")
                                }
                            }
                            Button("Move to Trash") {
                                guard access?.isCurrent != false else { return }
                                library.moveGraphIdentityToTrash(identity)
                            }
                        }
                        GraphOwnerAliases(owner: identity, store: store, library: library)
                            .id(identity.revision)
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
                    graphInspector?(time)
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
    }

    private func observeIdentity() async {
        let access = self.access
        record = .loading
        guard access?.isCurrent != false else { return }
        do {
            for try await item in try await store.observeOwnerGraphIdentity(id: id) {
                guard !Task.isCancelled, access?.isCurrent != false else { return }
                record = item.map(Record.available) ?? .missing
                if item == nil {
                    rename = nil
                    workplacePerson = nil
                    workplaceEdit = nil
                }
            }
        } catch {
            guard !Task.isCancelled, access?.isCurrent != false else { return }
            record = .failed
            rename = nil
            workplacePerson = nil
            workplaceEdit = nil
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
                Text("Current aliases").accessibilityAddTraits(.isHeader)
                Button("Add Alias…") {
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
                    .accessibilityLabel("Remove alias \(alias.spelling)")
                    .disabled(removing)
                }
            }
            if failed {
                Text("Couldn’t load aliases.")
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
            library.registerGraphIdentityUndo(changeSetID: receipt, name: "Remove Alias")
        } catch {
            library.host.postOutcome(.changeNotMade(LibraryWindowModel.refusal(error)))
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
        case .addAlias: "Add Alias"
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
                if current { dismiss() }
                return
            case .rename(let owner):
                result = try await store.renameGraphIdentity(
                    id: owner.id, expectedRevision: owner.revision, to: name, at: Date())
            case .create(let kind):
                result = try await store.createGraphIdentity(kind: kind, displayName: name, at: Date())
            }
            if let result { library.registerGraphIdentityUndo(changeSetID: result.changeSetID, name: edit.title) }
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
