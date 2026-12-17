import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Keep committed dates outside the protected view. Rebuilding a view must not widen its time scope.
@MainActor @Observable
final class GraphWindowSettings {
    var showsCanvas = true
    private(set) var layoutID = UUID()
    var layout: GraphCanvasScene.Layout = .strata {
        didSet {
            if layout != oldValue { layoutID = UUID() }
        }
    }
    var asOf: Date?
    var relationshipDates: (identity: String, filter: GraphTimeFilter)?
}

/// The canvas and accessible Graph list share one selection and Connections panel.
@MainActor
struct GraphSectionRoot: View {
    let library: LibraryWindowModel
    let store: LocalStore
    let admission: GraphCanvasAdmission?
    @Environment(\.graphPresentationAccess) private var access
    @Bindable var settings: GraphWindowSettings

    @State private var model: GraphSectionModel
    @State private var selectedID: String?
    @State private var showingDates = false
    @State private var retry = 0
    @State private var draft: Draft?

    init(
        library: LibraryWindowModel, store: LocalStore, reader: GraphStore, settings: GraphWindowSettings,
        admission: GraphCanvasAdmission? = nil
    ) {
        self.admission = admission
        self.settings = settings
        self.library = library
        self.store = store
        _model = State(initialValue: GraphSectionModel(store: store, reader: reader, admission: admission))
    }

    private struct Attempt: Equatable {
        let request: GraphSectionModel.Request
        let available: Bool
        let retry: Int
    }

    private struct Connections: Hashable {
        let node: String
        let scope: GraphEvidenceScope
        let time: GraphTimeFilter
    }

    private struct Draft {
        let presentationID: UUID
        let filter: GraphTimeFilter
    }

    private var request: GraphSectionModel.Request {
        let state = library.state
        let lens = state.effectiveLens
        let time = settings.asOf.map(GraphTimeFilter.asOf) ?? .during(lens.range)
        return GraphSectionModel.Request(
            query: lens.query, tagPaths: lens.tagPaths, includeNotes: state.registry.shipped.contains(.notes),
            includeMeetings: state.registry.shipped.contains(.meetings),
            ownerIdentities: state.registry.shipped.contains(.people), calendar: state.calendar, time: time)
    }

    var body: some View {
        let request = self.request
        let time = request.time
        let available = library.state.load == .ready
        VStack(alignment: .leading, spacing: 0) {
            if available {
                HStack {
                    Button(time.relationshipDateLabel) { showingDates = true }
                        .accessibilityLabel("Graph dates")
                        .accessibilityValue(time.relationshipDateLabel)
                        .popover(isPresented: $showingDates, arrowEdge: .bottom) {
                            GraphTimelineDateFilter(time: time, apply: apply)
                                .background(GraphProtectedTransient())
                        }
                    Spacer()
                    if admission != nil {
                        if settings.showsCanvas {
                            Picker("Graph layout", selection: $settings.layout) {
                                Text("Strata").tag(GraphCanvasScene.Layout.strata)
                                Text("Web").tag(GraphCanvasScene.Layout.web)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                            .disabled(draft.map { isCurrent($0.presentationID) } ?? false)
                        }
                        Picker("Graph view", selection: $settings.showsCanvas) {
                            Text("Canvas").tag(true)
                            Text("List").tag(false)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
                .padding(.horizontal, HaloTokens.Spacing.lg)
                .padding(.vertical, HaloTokens.Spacing.sm)
                Divider()
                let phase = model.phase(for: request)
                content(phase, time: time)
                    .frame(maxHeight: .infinity)
                if case .ready(let result) = phase {
                    let state = library.state
                    GraphTimeStripView(
                        filter: time,
                        extent: result.activity.extent(for: time, now: state.clock, calendar: state.calendar),
                        calendar: state.calendar, now: state.clock, buckets: result.activity.buckets,
                        onPreview: { filter in
                            guard isCurrent(result.presentationID) else { return }
                            if let filter {
                                draft = Draft(presentationID: result.presentationID, filter: filter)
                            } else if draft?.presentationID == result.presentationID {
                                draft = nil
                            }
                        },
                        onCommit: { filter in
                            if isCurrent(result.presentationID) { apply(filter) }
                        }
                    )
                    .id(result.presentationID)
                }
            } else {
                EmptyStateView(title: "Graph unavailable", sentence: "Open your library to see its connections.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task(id: Attempt(request: request, available: available, retry: retry)) {
            if available { await model.observe(request) } else { model.clear() }
        }
        .onDisappear { model.clear() }
    }

    private func apply(_ time: GraphTimeFilter) {
        guard access?.isCurrent != false else { return }
        draft = nil
        switch time {
        case .during(let range):
            settings.asOf = nil
            library.state.lens.range = range
        case .asOf(let instant):
            settings.asOf = instant
        }
        showingDates = false
    }

    private func isCurrent(_ id: UUID) -> Bool {
        guard access?.isCurrent != false, library.state.load == .ready,
            case .ready(let current) = model.phase(for: request)
        else {
            return false
        }
        return current.presentationID == id
    }

    @ViewBuilder private func content(_ phase: GraphSectionModel.Phase, time: GraphTimeFilter) -> some View {
        switch phase {
        case .loading:
            ProgressView("Loading Graph…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .invalidQuery(let problems):
            EmptyStateView(title: "Check your search", sentence: problems.joined(separator: " "))
        case .failed:
            EmptyStateView(
                title: "Couldn’t load Graph", sentence: "Try reading the connections again.", actionTitle: "Try Again",
                action: { retry += 1 })
        case .ready(let result):
            if result.nodes.isEmpty {
                EmptyStateView(title: "No matching connections", sentence: "Change the Graph dates or search.")
            } else {
                let layoutID = settings.layoutID
                HSplitView {
                    GraphBrowser(
                        result: result, model: model, admission: admission, calendar: library.state.calendar,
                        layout: settings.layout,
                        preview: draft?.presentationID == result.presentationID ? draft?.filter : nil,
                        showsCanvas: $settings.showsCanvas,
                        selectedID: $selectedID,
                        hasPreview: { draft?.presentationID == result.presentationID }
                    ) {
                        settings.layoutID == layoutID && isCurrent(result.presentationID)
                    }
                    .id(layoutID)
                    .id(result.presentationID)
                    .frame(minWidth: 200, idealWidth: 320)
                    ScrollView {
                        if let selectedID, result.nodes.contains(where: { $0.id == selectedID }) {
                            GraphOwnerTimelineView(
                                store: store, identityID: selectedID, scope: result.scope, time: time,
                                usesSharedDates: true
                            ) { route in
                                if isCurrent(result.presentationID) { library.state.open(route) }
                            }
                            .id(Connections(node: selectedID, scope: result.scope, time: time))
                            .padding(HaloTokens.Spacing.lg)
                        } else {
                            Text("Select an item to see its connections.")
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(HaloTokens.Spacing.lg)
                        }
                    }
                    .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

@MainActor @Observable
final class GraphSectionModel {
    struct Request: Equatable {
        let query: String
        let tagPaths: Set<String>
        let includeNotes: Bool
        let includeMeetings: Bool
        let ownerIdentities: Bool
        let calendar: Calendar
        var time: GraphTimeFilter
    }

    struct Content {
        let presentationID = UUID()
        let scope: GraphEvidenceScope
        let snapshot: GraphSnapshot
        let nodes: [GraphNodeSummary]
        let aliases: [String: [String]]
        let activity: GraphActivityTimeline
    }

    enum Phase {
        case loading, failed
        case invalidQuery([String])
        case ready(Content)
    }

    private let store: LocalStore
    private let reader: GraphStore
    private let admission: GraphCanvasAdmission?
    private var request: Request?
    private var observation = UUID()
    private var phase: Phase = .loading

    init(store: LocalStore, reader: GraphStore, admission: GraphCanvasAdmission? = nil) {
        self.store = store
        self.reader = reader
        self.admission = admission
    }

    func phase(for request: Request) -> Phase { request == self.request ? phase : .loading }

    @ObservationIgnored private var settled: GraphCanvasScene.Strata?
    @ObservationIgnored private(set) var previous: GraphCanvasScene.Strata?
    @ObservationIgnored private(set) var webPins: [String: SIMD2<Double>] = [:]

    func commitWebPin(node: String, position: SIMD2<Double>?, presentationID: UUID) -> Bool {
        guard position.map(GraphLayout.isValidPosition) != false, case .ready(let current) = phase,
            current.presentationID == presentationID, current.nodes.contains(where: { $0.id == node }),
            position != nil || webPins[node] != nil
        else { return false }
        webPins[node] = position
        return true
    }

    func remember(_ scene: GraphCanvasScene) {
        guard case .ready(let current) = phase, current.presentationID == scene.presentationID else { return }
        settled = scene.strata
        previous = nil
    }

    func clear() {
        settled = nil
        previous = nil
        webPins.removeAll()
        observation = UUID()
        request = nil
        phase = .loading
    }

    func observe(_ request: Request) async {
        guard !Task.isCancelled else { return }
        var candidate:
            (
                scope: GraphEvidenceScope, generation: VaultExportGeneration, strata: GraphCanvasScene.Strata?,
                pins: [String: SIMD2<Double>]
            )?
        if var prior = self.request, prior.time != request.time, case .ready(let current) = phase {
            prior.time = request.time
            if prior == request {
                candidate = (current.scope, current.snapshot.generation, settled, webPins)
            }
        }
        clear()
        self.request = request
        let id = observation
        do {
            let updates = try await reader.snapshotUpdates()
            for try await _ in updates {
                guard observation == id, !Task.isCancelled else { return }
                settled = nil
                previous = nil
                webPins.removeAll()
                phase = .loading
                let result = await load(request)
                guard observation == id, !Task.isCancelled else { return }
                if let candidate, case .ready(let content) = result,
                    content.scope == candidate.scope, content.snapshot.generation == candidate.generation
                {
                    previous = content.nodes.isEmpty ? nil : candidate.strata
                    webPins = candidate.pins
                }
                candidate = nil
                phase = result
            }
        } catch {
            guard observation == id, !Task.isCancelled else { return }
            clear()
            self.request = request
            phase = .failed
        }
    }

    private func load(_ request: Request) async -> Phase {
        for _ in 0..<3 {
            do {
                let sources = try await store.graphSourceScope(
                    query: request.query, tagPaths: request.tagPaths, includeNotes: request.includeNotes,
                    includeMeetings: request.includeMeetings, ownerIdentities: request.ownerIdentities,
                    calendar: request.calendar)
                let snapshot = try await reader.load(scope: sources.scope, time: request.time)
                guard snapshot.generation == sources.generation else { continue }
                let nodes = await Self.sorted(snapshot.nodes)
                var aliases = [String: [String]]()
                if sources.scope.ownerIdentities {
                    let ids = await Self.ownerIDs(in: nodes)
                    if !ids.isEmpty {
                        try await admission?.wait()
                        let confirmed = try await store.graphAliases(for: ids, scope: sources.scope, time: request.time)
                        for alias in confirmed {
                            aliases[alias.ownerID, default: []].append(alias.spelling)
                        }
                    }
                }
                let activity = try await GraphActivityTimeline.build(snapshot: snapshot, calendar: request.calendar)
                try Task.checkCancellation()
                guard try await store.vaultExportGeneration() == sources.generation else { continue }
                return .ready(
                    Content(
                        scope: sources.scope, snapshot: snapshot, nodes: nodes, aliases: aliases, activity: activity))
            } catch StoreError.conflict {
                continue
            } catch GraphSourceScopeError.invalidQuery(let problems) {
                return .invalidQuery(problems)
            } catch {
                return .failed
            }
        }
        return .failed
    }

    @concurrent nonisolated static func ownerIDs(in nodes: [GraphNodeSummary]) async -> Set<String> {
        Set(nodes.lazy.filter { $0.kind == .person || $0.kind == .organization }.map(\.id))
    }

    @concurrent private nonisolated static func sorted(_ nodes: [GraphNodeSummary]) async -> [GraphNodeSummary] {
        nodes.sorted { left, right in
            let compared = left.title.localizedStandardCompare(right.title)
            return compared == .orderedSame ? left.id < right.id : compared == .orderedAscending
        }
    }
}
