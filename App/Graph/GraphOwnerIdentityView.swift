import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphOwnerDirectoryRoot: View {
    let store: LocalStore
    let library: LibraryWindowModel

    @Environment(\.graphPresentationAccess) private var access
    @State private var newIdentity: GraphIdentityNameEdit?

    var body: some View {
        GraphOwnerDirectoryView(store: store) { identity in
            guard access?.isCurrent != false else { return }
            library.state.open(.graphIdentity(identity.id))
        } create: { kind in
            guard access?.isCurrent != false else { return }
            newIdentity = GraphIdentityNameEdit(kind: kind, existing: nil)
        }
        .sheet(item: $newIdentity) { edit in
            GraphIdentityNameSheet(edit: edit, store: store, library: library) { identity in
                guard access?.isCurrent != false else { return }
                library.state.open(.graphIdentity(identity.id))
            }
            .background(GraphProtectedTransient())
        }
    }
}

@MainActor
struct GraphOwnerIdentityView: View {
    let id: String
    let store: LocalStore
    let library: LibraryWindowModel
    let settings: GraphWindowSettings

    @Environment(\.graphPresentationAccess) private var access
    private enum Record {
        case loading, missing, failed
        case available(GraphOwnerIdentity)
    }

    @State private var record = Record.loading
    @State private var retry = 0
    @State private var rename: GraphIdentityNameEdit?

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
                                rename = GraphIdentityNameEdit(kind: identity.kind, existing: identity)
                            }
                            Button("Move to Trash") {
                                guard access?.isCurrent != false else { return }
                                library.moveGraphIdentityToTrash(identity)
                            }
                        }
                        GraphOwnerTimelineView(
                            store: store, identityID: identity.id,
                            time: settings.relationshipDates?.identity == id
                                ? settings.relationshipDates?.filter ?? .during(nil) : .during(nil),
                            onDateChange: { settings.relationshipDates = (id, $0) }
                        ) { route in
                            guard access?.isCurrent != false else { return }
                            library.state.open(route)
                        }
                    }
                    .padding(HaloTokens.Spacing.xl2)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
    }

    private func observeIdentity() async {
        let access = self.access
        record = .loading
        guard access?.isCurrent != false else { return }
        do {
            for try await item in try await store.observeOwnerGraphIdentity(id: id) {
                guard !Task.isCancelled, access?.isCurrent != false else { return }
                record = item.map(Record.available) ?? .missing
                if item == nil { rename = nil }
            }
        } catch {
            guard !Task.isCancelled, access?.isCurrent != false else { return }
            record = .failed
            rename = nil
        }
    }
}

private struct GraphIdentityNameEdit: Identifiable {
    let id = UUID()
    let kind: GraphOwnerIdentity.Kind
    let existing: GraphOwnerIdentity?

    var title: String {
        switch (kind, existing == nil) {
        case (.person, true): "New Person"
        case (.company, true): "New Company"
        case (.person, false): "Rename Person"
        case (.company, false): "Rename Company"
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
                    guard access?.isCurrent != false else { return }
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
            name = edit.existing?.displayName ?? ""
            focused = true
        }
    }

    private func save() async {
        defer { saving = false }
        guard access?.isCurrent != false else { return }
        do {
            let result: GraphIdentityEdit?
            if let existing = edit.existing {
                result = try await store.renameGraphIdentity(
                    id: existing.id, expectedRevision: existing.revision, to: name, at: Date())
            } else {
                result = try await store.createGraphIdentity(kind: edit.kind, displayName: name, at: Date())
            }
            if let result { library.registerGraphIdentityUndo(changeSetID: result.changeSetID, name: edit.title) }
            guard access?.isCurrent != false else { return }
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
