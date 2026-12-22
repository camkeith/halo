import HaloData
import HaloUI
import SwiftUI

/// The Graph's saved views store explicit filters and display settings.
struct GraphNamedViewsButton: View {
    let store: LocalStore
    let presentationID: UUID?
    let prepare: (UUID) async throws -> VaultExportGeneration
    let isCurrent: (UUID) -> Bool
    let capture: (String) -> GraphNamedViewSettings
    let apply: (GraphNamedViewSettings) -> Void
    let registerUndo: (String, String) -> Void

    @State private var showing = false
    @State private var views: [GraphNamedView] = []
    @State private var name = ""
    @State private var error: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Button("Saved Views") {
            showing = true
            reload()
        }
        .disabled(presentationID == nil || operation != nil)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text("Saved Graph Views").font(.headline)
                Text(
                    "A view saves the date range, tags, As Of date, layout, Canvas or List, and whether hubs "
                        + "are hidden. It does not save what you typed in Find."
                )
                .foregroundStyle(.secondary)
                if let error {
                    Text(error)
                    Button("Refresh", action: reload)
                }
                HStack {
                    TextField("View name", text: $name)
                    Button("Save Current View", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !views.isEmpty {
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(views) { view in
                                HStack {
                                    Button {
                                        open(view)
                                    } label: {
                                        Text(view.settings.name)
                                    }
                                    .accessibilityHint("Opens the saved view and clears Graph search")
                                    Spacer()
                                    Menu {
                                        Button("Replace with Current View") { replace(view) }
                                        Button("Delete Saved View", role: .destructive) { delete(view) }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                    }
                                    .accessibilityLabel("Manage \(view.settings.name)")
                                    .fixedSize()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 200)
                }
            }
            .disabled(operation != nil || presentationID == nil)
            .padding(HaloTokens.Spacing.md)
            .frame(width: 330)
            .background(GraphProtectedTransient())
        }
        .onChange(of: showing) {
            if !showing {
                operation?.cancel()
                views = []
                name = ""
                error = nil
            }
        }
        .onDisappear { operation?.cancel() }
    }

    private func run(
        error message: String,
        action: @escaping (UUID, VaultExportGeneration) async throws -> Void
    ) {
        guard operation == nil, let id = presentationID, isCurrent(id) else { return }
        error = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                let generation = try await prepare(id)
                try Task.checkCancellation()
                guard isCurrent(id) else { throw StoreError.conflict }
                try await action(id, generation)
            } catch is CancellationError {
                return
            } catch {
                if showing, !Task.isCancelled { self.error = message }
            }
        }
    }

    private func reload() {
        run(error: "Couldn’t load saved views. Refresh to try again.") { id, generation in
            let loaded = try await store.graphNamedViews(generation: generation)
            try Task.checkCancellation()
            guard isCurrent(id) else { throw StoreError.conflict }
            views = loaded
        }
    }

    private func save() {
        let settings = capture(name)
        run(error: "Couldn’t save the view. Check its name and tags, then try again.") { _, generation in
            let saved = try await store.saveGraphNamedView(settings, generation: generation, at: .now)
            registerUndo(saved.changeSetID, "Save Graph View")
            guard showing, !Task.isCancelled else { return }
            views.append(saved.view)
            sortViews()
            name = ""
        }
    }

    private func open(_ view: GraphNamedView) {
        run(error: "Couldn’t open this view. It or one of its tags may have changed.") { id, generation in
            let verified = try await store.openGraphNamedView(view, generation: generation)
            guard try await store.vaultExportGeneration() == generation else { throw StoreError.conflict }
            try Task.checkCancellation()
            guard showing, isCurrent(id) else { throw StoreError.conflict }
            apply(verified.settings)
            showing = false
        }
    }

    private func replace(_ view: GraphNamedView) {
        let settings = capture(view.settings.name)
        run(error: "Couldn’t replace this view. Refresh to check for changes.") { _, generation in
            let saved = try await store.saveGraphNamedView(
                settings, replacing: view, generation: generation, at: .now)
            registerUndo(saved.changeSetID, "Replace Graph View")
            guard showing, !Task.isCancelled else { return }
            views.removeAll { $0.id == view.id }
            views.append(saved.view)
            sortViews()
        }
    }

    private func delete(_ view: GraphNamedView) {
        run(error: "Couldn’t delete this view. Refresh to check for changes.") { _, generation in
            let deleted = try await store.deleteGraphNamedView(view, generation: generation, at: .now)
            registerUndo(deleted.changeSetID, "Delete Graph View")
            if showing, !Task.isCancelled { views.removeAll { $0.id == view.id } }
        }
    }

    private func sortViews() {
        views.sort { ($0.settings.name, $0.id) < ($1.settings.name, $1.id) }
    }
}

extension GraphNamedViewSettings {
    init(name: String, lens: Lens, window: GraphWindowSettings) {
        let range: GraphNamedViewRange
        if let preset = lens.rangePreset {
            range = .relative(preset)
        } else if let fixed = lens.range {
            range = .fixed(start: fixed.start, endExclusive: fixed.end)
        } else {
            range = .all
        }
        self.init(
            name: name, range: range, asOf: window.asOf, tagPaths: lens.tagPaths,
            layout: window.layout == .web ? .web : .strata, mode: window.showsCanvas ? .canvas : .list,
            hideHubs: window.hideHubs)
    }

    var lens: Lens {
        var lens = Lens(tagPaths: tagPaths)
        switch range {
        case .all: break
        case .fixed(let start, let end): lens.range = DateInterval(start: start, end: end)
        case .relative(let preset): lens.rangePreset = preset
        }
        return lens
    }
}
