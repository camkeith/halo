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
    /// Strata and Web were picked by a person or a saved view, not by `suggestLayout`.
    var layoutChosen = false
    /// Hide hubs: an opt-in canvas filter (D4, add-graph-view O2). It changes what the canvas draws and so
    /// which links the layout pulls on, which is why it retires the presented layout. Graph as list, Find and
    /// Connections stay complete over the same scope (D5).
    var hideHubs = false {
        didSet {
            if hideHubs != oldValue { layoutID = UUID() }
        }
    }
    var asOf: Date?

    /// Strata stacks months. While everything happened in one month it is a single line, so Web opens first.
    func suggestLayout(for snapshot: GraphSnapshot, calendar: Calendar) {
        guard !layoutChosen, layout == .strata, let first = snapshot.proofs.first?.observedAt,
            let month = calendar.dateInterval(of: .month, for: first),
            snapshot.proofs.allSatisfy({ $0.observedAt >= month.start && $0.observedAt < month.end })
        else { return }
        layout = .web
    }

    #if DEBUG
        /// The newest window's settings, for `make snapshots`.
        static weak var latest: GraphWindowSettings?
        init() { Self.latest = self }
    #endif
    var localDates: [UUID: GraphTimeFilter] = [:]

    /// Everything a saved view keeps except its Lens, which belongs to the library.
    func open(_ view: GraphNamedViewSettings) {
        asOf = view.asOf
        layoutChosen = true
        layout = view.layout == .web ? .web : .strata
        hideHubs = view.hideHubs
        showsCanvas = view.mode == .canvas
    }

    /// The committed dates of the global Graph.
    func globalTime(in state: LibraryWindowState) -> GraphTimeFilter {
        asOf.map(GraphTimeFilter.asOf) ?? .during(state.effectiveLens.range)
    }

    /// Commits dates for the global Graph. A moment is Graph's own; a range is the library's.
    func commit(_ time: GraphTimeFilter, in library: LibraryWindowModel) {
        switch time {
        case .during(let range):
            asOf = nil
            library.state.lens.range = range
        case .asOf(let instant):
            asOf = instant
        }
    }

    /// Opens the global Graph on the dates a local Graph shows, for the hubs that one leaves out. Hide hubs goes off,
    /// or the canvas would leave them out as well. A Lens that already gives these dates keeps its preset.
    func openGraph(at time: GraphTimeFilter, in library: LibraryWindowModel) {
        guard library.state.ownedSections.contains(.graph) else { return }
        hideHubs = false
        if globalTime(in: library.state) != time { commit(time, in: library) }
        library.state.select(.section(.graph))
    }

    func time(for local: LocalGraphRoute, lensRange: DateInterval?) -> GraphTimeFilter {
        let override = localDates[local.id]
        let time = override ?? local.time
        if case .during = time, override != nil || local.followsLens { return .during(lensRange) }
        return time
    }
    var relationshipDates: (identity: String, filter: GraphTimeFilter)?
}

/// The canvas and accessible Graph list share one selection and Connections panel.
@MainActor
struct GraphSectionRoot: View {
    let library: LibraryWindowModel
    let store: LocalStore
    let admission: GraphCanvasAdmission?
    let local: LocalGraphRoute?
    private let calendarSource: (@MainActor () -> GraphCalendarSourceAccess?)?
    @Environment(\.graphPresentationAccess) private var access
    @Bindable var settings: GraphWindowSettings

    @State private var model: GraphSectionModel
    @State private var selectedID: String?
    @State private var depth = GraphLocalRank.Depth.one
    @State private var showingDates = false
    @State private var retry = 0
    @State private var draft: Draft?
    @State private var playback: Playback?

    private struct Playback: Equatable {
        let presentationID: UUID
        let id = UUID()
    }

    private let playReader: GraphStore

    init(
        library: LibraryWindowModel, store: LocalStore, reader: GraphStore, settings: GraphWindowSettings,
        admission: GraphCanvasAdmission? = nil, local: LocalGraphRoute? = nil,
        calendarSource: (@MainActor () -> GraphCalendarSourceAccess?)? = nil
    ) {
        self.calendarSource = calendarSource
        playReader = reader
        self.local = local
        self.admission = admission
        self.settings = settings
        self.library = library
        self.store = store
        _model = State(initialValue: GraphSectionModel(store: store, reader: reader, admission: admission))
    }

    fileprivate struct Attempt: Equatable {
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
        let time =
            local.map { settings.time(for: $0, lensRange: library.state.effectiveLens.range) }
            ?? settings.globalTime(in: library.state)
        var request = GraphSectionModel.Request(library.state, time: time, focus: local?.focus, depth: depth)
        if local == nil, library.state.section == .graph, library.state.path.isEmpty, request.allowsCalendar,
            let source = calendarSource?(), source.generation != nil, source.mayProceed()
        {
            request.calendarAccess = source
        }
        return request
    }

    var body: some View {
        let request = self.request
        let time = request.time
        let available = library.state.load == .ready && ownsCurrentRoute
        let phase = model.phase(for: request)
        let playID: UUID? = {
            guard available, local == nil, admission != nil, settings.showsCanvas,
                library.state.section == .graph, library.state.path.isEmpty,
                case .ready(let result) = phase, !result.nodes.isEmpty
            else { return nil }
            return result.presentationID
        }()
        let previewing = playback != nil && playback?.presentationID == playID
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
                    if let playID {
                        Button("Play", systemImage: "play.fill") {
                            guard isCurrent(playID) else { return }
                            playback = Playback(presentationID: playID)
                        }
                        .disabled(draft?.presentationID == playID)
                    }
                    if local == nil, library.state.section == .graph, library.state.path.isEmpty {
                        GraphNamedViewsButton(
                            store: store, presentationID: namedViewPresentationID,
                            prepare: { try await model.preparePlayback(presentationID: $0) },
                            isCurrent: isCurrentNamedView,
                            capture: { GraphNamedViewSettings(name: $0, lens: library.state.lens, window: settings) },
                            apply: openNamedView,
                            registerUndo: { library.registerGraphIdentityUndo(changeSetID: $0, name: $1) })
                    }
                    Spacer()
                    if local != nil {
                        Picker("Connection depth", selection: $depth) {
                            Text("1").tag(GraphLocalRank.Depth.one)
                            Text("2").tag(GraphLocalRank.Depth.two)
                            Text("3").tag(GraphLocalRank.Depth.three)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .disabled(draft.map { isCurrent($0.presentationID) } ?? false)
                    }
                    if local == nil, admission != nil, settings.showsCanvas, case .ready(let result) = phase,
                        !result.hubIDs.isEmpty
                    {
                        Toggle("Hide hubs", isOn: $settings.hideHubs)
                            .toggleStyle(.button)
                            .help(
                                "Hides the most connected items from the canvas. Graph as list, Find and "
                                    + "Connections still show every one."
                            )
                            .disabled(draft.map { isCurrent($0.presentationID) } ?? false)
                    }
                    if admission != nil {
                        Picker(
                            "Graph layout",
                            selection: Binding(
                                get: { settings.layout },
                                set: {
                                    settings.layoutChosen = true
                                    settings.layout = $0
                                })
                        ) {
                            Text("Strata").tag(GraphCanvasScene.Layout.strata)
                            Text("Web").tag(GraphCanvasScene.Layout.web)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .disabled(draft.map { isCurrent($0.presentationID) } ?? false)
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
                content(phase, time: time)
                    .frame(maxHeight: .infinity)
                if case .ready(let result) = phase, !isStart(result) {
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
        .disabled(previewing)
        .accessibilityHidden(previewing)
        .overlay {
            if previewing, let session = playback, let admission, case .ready(let result) = phase {
                let layoutID = settings.layoutID
                GraphPlayOverlay(
                    result: result, reader: playReader, admission: admission, calendarAccess: request.calendarAccess,
                    generation: { try await model.preparePlayback(presentationID: result.presentationID) },
                    calendar: request.calendar, layout: settings.layout, hideHubs: settings.hideHubs,
                    webPins: model.webPins, strataPins: model.strataPins, now: library.state.clock,
                    isCurrent: {
                        playback == session && settings.layoutID == layoutID && settings.showsCanvas
                            && library.state.path.isEmpty && library.state.section == .graph
                            && isCurrent(result.presentationID)
                    },
                    finish: { filter in
                        guard playback == session else { return }
                        playback = nil
                        if let filter, isCurrent(result.presentationID) { apply(filter) }
                    }
                )
                .id(session.id)
            }
        }
        .onChange(of: playID, initial: true) { _, id in
            playback = nil
            if id != nil, case .ready(let result) = phase {
                settings.suggestLayout(for: result.snapshot, calendar: library.state.calendar)
            }
        }
        .onChange(of: settings.layoutID) { _, _ in playback = nil }
        .task(id: Attempt(request: request, available: available, retry: retry)) {
            if available { await model.observe(request) } else { model.clear() }
        }
        .onDisappear {
            playback = nil
            model.clear()
            if let local, !library.state.path.contains(.localGraph(local)) { settings.localDates[local.id] = nil }
        }
    }

    private var namedViewPresentationID: UUID? {
        guard case .ready(let result) = model.phase(for: request), isCurrentNamedView(result.presentationID)
        else { return nil }
        return result.presentationID
    }

    private func isCurrentNamedView(_ id: UUID) -> Bool {
        local == nil && draft == nil && playback == nil && library.state.section == .graph
            && library.state.path.isEmpty && isCurrent(id)
    }

    private func openNamedView(_ view: GraphNamedViewSettings) {
        draft = nil
        selectedID = nil
        settings.open(view)
        library.state.lens = view.lens
    }

    private func apply(_ time: GraphTimeFilter) {
        guard access?.isCurrent != false, ownsCurrentRoute else { return }
        draft = nil
        if let local { settings.localDates[local.id] = time }
        settings.commit(time, in: library)
        showingDates = false
    }

    private var ownsCurrentRoute: Bool {
        guard let local else { return true }
        return local.isCurrent(in: library.state.path)
    }

    /// Nothing is connected at any date, so there is no time to move through. A filter that hides everything keeps
    /// its controls.
    private func isStart(_ result: GraphSectionModel.Content) -> Bool {
        result.nodes.isEmpty && local == nil
            && request
                == GraphSectionModel.Request(reviewing: library.state).with(calendarAccess: request.calendarAccess)
    }

    private func isCurrent(_ id: UUID) -> Bool {
        guard access?.isCurrent != false, library.state.load == .ready, ownsCurrentRoute,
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
        case .focusUnavailable:
            EmptyStateView(title: "Item unavailable in Graph", sentence: "The item is outside the current Graph scope.")
        case .failed:
            EmptyStateView(
                title: "Couldn’t load Graph", sentence: "Try reading the connections again.", actionTitle: "Try Again",
                action: { retry += 1 })
        case .ready(let result):
            if isStart(result) {
                GraphStartView(store: store, library: library, admission: admission)
            } else if result.nodes.isEmpty {
                EmptyStateView(
                    title: "No matching connections", sentence: "Change the Graph dates or search.",
                    actionTitle: time == .during(nil) ? nil : "Show All Time", action: { apply(.during(nil)) })
            } else {
                let layoutID = settings.layoutID
                let selection = Binding(
                    get: { result.nodes.contains { $0.id == selectedID } ? selectedID : result.focusID },
                    set: { selectedID = $0 })
                HSplitView {
                    GraphBrowser(
                        result: result, model: model, library: library, admission: admission,
                        calendar: library.state.calendar,
                        layout: settings.layout, hideHubs: local == nil && settings.hideHubs,
                        preview: playback?.presentationID == result.presentationID
                            ? result.snapshot.time
                            : (draft?.presentationID == result.presentationID ? draft?.filter : nil),
                        showsCanvas: $settings.showsCanvas,
                        selectedID: selection,
                        hasPreview: {
                            playback?.presentationID == result.presentationID
                                || draft?.presentationID == result.presentationID
                        }
                    ) {
                        settings.layoutID == layoutID && isCurrent(result.presentationID)
                    }
                    .id(layoutID)
                    .id(result.presentationID)
                    .frame(minWidth: 240, maxWidth: .infinity)
                    .layoutPriority(1)
                    ScrollView {
                        if let selectedID = selection.wrappedValue, let local {
                            let mayLeave = {
                                isCurrent(result.presentationID) && draft?.presentationID != result.presentationID
                            }
                            GraphLocalConnections(
                                result: result, selectedID: selectedID, local: local, depth: depth,
                                openGraph: { if mayLeave() { settings.openGraph(at: time, in: library) } }
                            ) { route in
                                if mayLeave() { library.state.open(route) }
                            }
                            .disabled(draft?.presentationID == result.presentationID)
                            .padding(HaloTokens.Spacing.lg)
                        } else if let selectedID = selection.wrappedValue, result.calendarIDs.contains(selectedID) {
                            GraphInvitationConnections(snapshot: result.snapshot, selectedID: selectedID)
                                .id(result.presentationID)
                                .padding(HaloTokens.Spacing.lg)
                        } else if let selectedID = selection.wrappedValue {
                            GraphOwnerTimelineView(
                                store: store, identityID: selectedID, scope: result.scope, time: time,
                                usesSharedDates: true,
                                calendarSnapshot: result.snapshot.hasRecordingLink(selectedID) ? result.snapshot : nil
                            ) { route in
                                if playback == nil, isCurrent(result.presentationID) { library.state.open(route) }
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
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 380, maxHeight: .infinity)
                }
            }
        }
    }
}

/// A library without connections: what fills the Graph, and the names that can start it.
@MainActor
private struct GraphStartView: View {
    let store: LocalStore
    let library: LibraryWindowModel
    let admission: GraphCanvasAdmission?

    @Environment(\.graphPresentationAccess) private var access
    @State private var review = GraphReviewModel()

    private var isCurrent: Bool {
        access?.isCurrent != false && library.state.section == .graph && library.state.path.isEmpty
            && library.state.load == .ready
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Text("No connections yet")
                        .haloTextStyle(HaloTokens.Typography.titleEmpty)
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        "Halo connects people and companies to the notes and finished meetings that mention them, and notes to the notes they link. Dictations stay out."
                    )
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                    if library.state.ownedSections.contains(.people) {
                        Button("Open People") { if isCurrent { library.state.select(.section(.people)) } }
                            .buttonStyle(HaloButtonStyle(.secondary))
                            .padding(.top, HaloTokens.Spacing.sm)
                    }
                }
                if let failure = review.actionFailure {
                    Text(failure).foregroundStyle(HaloTokens.Color.error.color)
                }
                GraphNameSuggestionsView(
                    model: review, store: store, library: library, limit: 5, isCurrent: { isCurrent })
                if review.suggestions.isEmpty, review.reading {
                    Text("Reading your notes and meetings for names…")
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await review.observe(.init(reviewing: library.state), in: store, admission: admission) }
        .task(id: review.reading) { await review.keepReading(store, wake: library.readNames) }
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
        var folderID: String? = nil
        var focus: GraphFocus? = nil
        var depth: GraphLocalRank.Depth = .one
        var exclusions: Set<String> = []
        var calendarAccess: GraphCalendarSourceAccess? = nil

        func with(calendarAccess: GraphCalendarSourceAccess?) -> Self {
            var copy = self
            copy.calendarAccess = calendarAccess
            return copy
        }

        var allowsCalendar: Bool {
            query.isEmpty && tagPaths.isEmpty && folderID == nil && focus == nil && exclusions.isEmpty
                && includeNotes && includeMeetings && ownerIdentities
        }
    }

    struct Content {
        let presentationID = UUID()
        let fenceID: UUID
        let scope: GraphEvidenceScope
        let snapshot: GraphSnapshot
        let nodes: [GraphNodeSummary]
        let aliases: [String: [String]]
        let activity: GraphActivityTimeline
        let focusID: String?
        let rank: GraphLocalRank.Result?
        /// The hubs of the frame the degrees were measured in: presentation metadata for the Hide hubs chip
        /// and the canvas rule, never a change to eligibility.
        var hubIDs: Set<String> = []
        /// Hubs a local rank left out next to the items it shows.
        var leftOutHubs = 0
        var calendarIDs: Set<String> = []
    }

    enum Phase {
        case loading, failed, focusUnavailable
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
        Self.routes.add(self)
    }

    func phase(for request: Request) -> Phase {
        guard request == self.request, request.calendarAccess?.mayProceed() != false else { return .loading }
        return phase
    }

    @ObservationIgnored private var settled: GraphCanvasScene.Strata?
    @ObservationIgnored private(set) var previous: GraphCanvasScene.Strata?
    @ObservationIgnored private(set) var webPins: [String: SIMD2<Double>] = [:]
    @ObservationIgnored private(set) var webPositions: [String: SIMD2<Double>] = [:]

    @ObservationIgnored private(set) var strataPins: [String: Double] = [:]
    @ObservationIgnored private(set) var strataPositions: [String: SIMD2<Double>] = [:]
    @ObservationIgnored private var layoutGeneration: VaultExportGeneration?
    @ObservationIgnored private var checkpoint: Task<Void, Never>?
    @ObservationIgnored private var pin: Task<Void, Never>?
    @ObservationIgnored var cameras: [GraphCanvasScene.Layout: GraphCamera] = [:]
    private(set) var pinFailed = false

    private func access(_ content: Content) -> GraphLayoutAccess {
        GraphLayoutAccess(
            scope: content.scope, time: content.snapshot.time,
            generation: layoutGeneration ?? content.snapshot.generation, presentationID: content.fenceID)
    }

    // Vault generations include cache writes. Only advance peers that held the exact pre-write
    // generation, and only for a successful non-journaled checkpoint on their own store.
    private static let routes = NSHashTable<GraphSectionModel>.weakObjects()
    private var peers: [GraphSectionModel] { Self.routes.allObjects.filter { $0.store === store } }
    @ObservationIgnored private var foregroundReads = 0
    /// A graph is being read or saved somewhere. Reading names for a waiting page would make it start over.
    static var isReading: Bool { routes.allObjects.contains { $0.foregroundReads > 0 || $0.writing } }
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var restored = Set<GraphCanvasScene.Layout>()

    #if DEBUG
        @ObservationIgnored private var measuredRestore: (UUID, Int)?
        @ObservationIgnored private var measuredCheckpoint: (UUID, Int)?
        @ObservationIgnored private var measuredWebCheckpoint: (UUID, Int)?

        static func measuredWebRows(store: LocalStore, scope: UUID) -> Int? {
            routes.allObjects.first { $0.store === store && $0.measuredWebCheckpoint?.0 == scope }?
                .measuredWebCheckpoint?.1
        }

        static func measuredStrataRows(store: LocalStore, scope: UUID, checkpoint: Bool) -> Int? {
            for route in routes.allObjects where route.store === store {
                guard case .ready(let live) = route.phase, live.presentationID == scope,
                    live.fenceID == store.graphPresentationFence.presentationID
                else { continue }
                let receipt = checkpoint ? route.measuredCheckpoint : route.measuredRestore
                if receipt?.0 == scope { return receipt?.1 }
            }
            return nil
        }
    #endif

    private func waitForCheckpoint() async {
        for peer in peers where peer.writing { await peer.checkpoint?.value }
    }

    func restore(_ layout: GraphCanvasScene.Layout, content: Content, selection: String? = nil) async throws {
        if let selection, content.calendarIDs.contains(selection) { throw CancellationError() }
        foregroundReads += 1
        defer { foregroundReads -= 1 }
        await waitForCheckpoint()
        try Task.checkCancellation()
        guard case .ready(let live) = phase, live.presentationID == content.presentationID,
            content.fenceID == store.graphPresentationFence.presentationID
        else { throw CancellationError() }
        if restored.contains(layout) {
            try await admission?.wait()
            guard try await store.vaultExportGeneration() == (layoutGeneration ?? content.snapshot.generation),
                store.graphPresentationFence.presentationID == content.fenceID
            else { throw StoreError.conflict }
            return
        }
        let grant = access(content)
        var positions = [String: SIMD2<Double>]()
        var pins = positions
        let count = selection == nil ? content.nodes.count : 1
        for start in stride(from: 0, to: count, by: 64) {
            try await admission?.wait()
            let ids: Set<String>
            if let selection {
                guard content.nodes.contains(where: { $0.id == selection }) else { throw CancellationError() }
                ids = [selection]
            } else {
                ids = Set(content.nodes[start..<min(start + 64, count)].map(\.id))
            }
            let eligible = ids.subtracting(content.calendarIDs)
            if eligible.isEmpty { continue }
            let rows = try await store.graphLayout(layout == .web ? .web : .strata, ids: eligible, access: grant)
            for row in rows {
                positions[row.id] = SIMD2(row.x, row.y ?? 0)
                if row.pinned { pins[row.id] = positions[row.id] }
            }
        }
        try Task.checkCancellation()
        guard case .ready(let current) = phase, current.presentationID == content.presentationID,
            store.graphPresentationFence.presentationID == content.fenceID, pin == nil
        else { throw CancellationError() }
        if layout == .web {
            webPositions.merge(positions) { prior, _ in prior }
            webPins.merge(pins) { _, saved in saved }
        } else {
            #if DEBUG
                if selection == nil { measuredRestore = (content.presentationID, positions.count) }
            #endif
            strataPositions.merge(positions) { prior, _ in prior }
            strataPins.merge(pins.mapValues { $0.x }) { _, saved in saved }
        }
        if selection == nil { restored.insert(layout) }
    }

    func preparePlayback(presentationID: UUID) async throws -> VaultExportGeneration {
        let pending = checkpoint
        cancelCheckpoint()
        await pending?.value
        try Task.checkCancellation()
        guard case .ready(let live) = phase, live.presentationID == presentationID,
            live.fenceID == store.graphPresentationFence.presentationID, pin == nil
        else { throw StoreError.conflict }
        return layoutGeneration ?? live.snapshot.generation
    }

    private func cancelCheckpoint() {
        checkpoint?.cancel()
    }

    func saveSettled(_ scene: GraphCanvasScene, current: @escaping () -> Bool) {
        guard case .ready(let content) = phase, content.presentationID == scene.presentationID,
            pin == nil, current()
        else { return }
        let prior = checkpoint
        prior?.cancel()
        checkpoint = Task(priority: .utility) {
            await prior?.value
            do {
                try await Task.sleep(for: .milliseconds(350))
                let web = scene.webPositions != nil
                #if DEBUG
                    var saved = 0
                #endif
                for start in stride(from: 0, to: scene.nodes.count, by: 64) {
                    guard current(), !peers.contains(where: { $0.foregroundReads > 0 || $0.pin != nil }) else {
                        return
                    }
                    try await admission?.wait()
                    try Task.checkCancellation()
                    guard current() else { return }
                    var batch = [GraphLayoutPosition]()
                    for i in start..<min(start + 64, scene.nodes.count) {
                        let id = scene.nodes[i].id
                        if content.calendarIDs.contains(id) || !scene.presentation.nodes[i] { continue }
                        if web ? webPins[id] != nil : strataPins[id] != nil { continue }
                        let point = scene.positions[i]
                        batch.append(GraphLayoutPosition(id: id, x: point.x, y: web ? point.y : nil, pinned: false))
                    }
                    if batch.isEmpty { continue }
                    guard !peers.contains(where: { $0.foregroundReads > 0 || $0.writing || $0.pin != nil }) else {
                        return
                    }
                    let before = layoutGeneration ?? content.snapshot.generation
                    writing = true
                    defer { writing = false }
                    let next = try await store.checkpointGraphLayout(
                        web ? .web : .strata, positions: batch, access: access(content))
                    #if DEBUG
                        saved += batch.count
                    #endif
                    for peer in peers {
                        guard case .ready(let live) = peer.phase, live.fenceID == content.fenceID,
                            (peer.layoutGeneration ?? live.snapshot.generation) == before
                        else { continue }
                        peer.layoutGeneration = next
                    }
                    for peer in peers { await peer.reader.advance(from: before, to: next) }
                }
                #if DEBUG
                    if current() {
                        if web {
                            measuredWebCheckpoint = (content.presentationID, saved)
                        } else {
                            measuredCheckpoint = (content.presentationID, saved)
                        }
                    }
                #endif
            } catch {
                // Optional warm starts stop at the first cancellation or generation conflict.
            }
        }
    }

    func savePin(
        _ layout: GraphCanvasScene.Layout, node: String, position: SIMD2<Double>?, presentationID: UUID,
        current: @escaping () -> Bool, undo: @escaping (String, String) -> Void
    ) -> Bool {
        guard pin == nil, case .ready(let content) = phase, content.presentationID == presentationID,
            !content.calendarIDs.contains(node), content.nodes.contains(where: { $0.id == node }),
            current(), admission?.allowed != false,
            content.fenceID == store.graphPresentationFence.presentationID
        else { return false }
        let web = layout == .web
        let old = web ? webPins[node] : strataPins[node].map { SIMD2($0, 0) }
        guard let point = position ?? old, GraphLayout.isValidPosition(point),
            position == nil || old == nil || old?.x != point.x || (web && old?.y != point.y)
        else { return false }
        let row = GraphLayoutPosition(id: node, x: point.x, y: web ? point.y : nil, pinned: position != nil)
        if web {
            guard commitWebPin(node: node, position: position, presentationID: presentationID) else { return false }
        } else {
            strataPins[node] = position?.x
        }
        // Let a transaction already on the writer return its generation before submitting the pin.
        if !writing { cancelCheckpoint() }
        let pending = checkpoint
        pinFailed = false
        pin = Task {
            defer {
                if case .ready(let live) = phase, live.presentationID == presentationID { pin = nil }
            }
            await pending?.value
            await waitForCheckpoint()
            do {
                guard current(), admission?.allowed != false else { throw CancellationError() }
                try Task.checkCancellation()
                let receipt = try await store.setGraphPin(
                    web ? .web : .strata, position: row, access: access(content), at: Date())
                if case .ready(let live) = phase, live.presentationID == presentationID {
                    layoutGeneration = receipt.generation
                }
                undo(receipt.changeSetID, row.pinned ? "Pin Position" : "Unpin Position")
            } catch {
                guard case .ready(let live) = phase, live.presentationID == presentationID else { return }
                pinFailed = true
                await reader.invalidate()
            }
        }
        return true
    }

    func commitWebPin(node: String, position: SIMD2<Double>?, presentationID: UUID) -> Bool {
        guard position.map(GraphLayout.isValidPosition) != false, case .ready(let current) = phase,
            current.presentationID == presentationID, current.nodes.contains(where: { $0.id == node }),
            !current.calendarIDs.contains(node), position != nil || webPins[node] != nil
        else { return false }
        webPins[node] = position
        return true
    }

    func remember(_ scene: GraphCanvasScene) {
        guard case .ready(let current) = phase, current.presentationID == scene.presentationID else { return }
        // A hidden item keeps the place it had. The settled scene has none for it.
        if let strata = scene.strata {
            strataPositions.merge(strata.points) { _, settled in settled }
            settled = strata
            previous = nil
        }
        if let points = scene.webPositions { webPositions.merge(points) { _, settled in settled } }
    }

    private func retireLayout() {
        cancelCheckpoint()
        pin?.cancel()
        pin = nil
        layoutGeneration = nil
        restored.removeAll()
        strataPins.removeAll()
        strataPositions.removeAll()
    }

    func clear() {
        retireLayout()
        cameras.removeAll()
        pinFailed = false
        settled = nil
        previous = nil
        webPins.removeAll()
        webPositions.removeAll()
        observation = UUID()
        request = nil
        phase = .loading
    }

    /// What a committed date change keeps from the presentation before it, while scope and generation match.
    private struct Carried {
        let scope: GraphEvidenceScope
        let generation: VaultExportGeneration
        let nodes: [GraphNodeSummary]
        let strata: GraphCanvasScene.Strata?
        let webPins: [String: SIMD2<Double>]
        let webPositions: [String: SIMD2<Double>]
        let strataPins: [String: Double]
        let strataPositions: [String: SIMD2<Double>]
        let restored: Set<GraphCanvasScene.Layout>
    }

    func observe(_ request: Request) async {
        guard !Task.isCancelled else { return }
        var candidate: Carried?
        if var prior = self.request, prior.time != request.time, case .ready(let current) = phase {
            prior.time = request.time
            if prior == request, pin == nil, current.fenceID == store.graphPresentationFence.presentationID {
                candidate = Carried(
                    scope: current.scope, generation: layoutGeneration ?? current.snapshot.generation,
                    nodes: current.nodes, strata: settled, webPins: webPins, webPositions: webPositions,
                    strataPins: strataPins, strataPositions: strataPositions, restored: restored)
            }
        }
        clear()
        self.request = request
        let id = observation
        do {
            let updates = try await reader.snapshotUpdates()
            for try await _ in updates {
                guard observation == id, !Task.isCancelled else { return }
                retireLayout()
                settled = nil
                previous = nil
                webPins.removeAll()
                webPositions.removeAll()
                // An empty Graph has nothing to withdraw. Keep it still while names are being read.
                if case .ready(let current) = phase, current.nodes.isEmpty {} else { phase = .loading }
                let result = await load(request, sorted: candidate?.nodes ?? [])
                guard observation == id, !Task.isCancelled else { return }
                if let candidate, case .ready(let content) = result,
                    content.scope == candidate.scope, content.snapshot.generation == candidate.generation
                {
                    previous = content.nodes.isEmpty ? nil : candidate.strata
                    for node in content.nodes {
                        if let point = candidate.webPositions[node.id] { webPositions[node.id] = point }
                        if webPins[node.id] == nil { webPins[node.id] = candidate.webPins[node.id] }
                    }
                    // Every saved place of a narrower range was already read, and the generation says none changed.
                    let known = Set(candidate.nodes.map(\.id))
                    if content.nodes.allSatisfy({ known.contains($0.id) }) {
                        for node in content.nodes {
                            strataPins[node.id] = candidate.strataPins[node.id]
                            strataPositions[node.id] = candidate.strataPositions[node.id]
                        }
                        restored = candidate.restored
                    }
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

    #if DEBUG
        /// Every read of this library fails, for `make snapshots`.
        static weak var fixtureFailingStore: LocalStore?
    #endif

    private func load(_ request: Request, sorted prior: [GraphNodeSummary]) async -> Phase {
        #if DEBUG
            if Self.fixtureFailingStore === store { return .failed }
        #endif
        foregroundReads += 1
        defer { foregroundReads -= 1 }
        await waitForCheckpoint()
        for _ in 0..<3 {
            do {
                // Undo can notify observers before withdrawal ends. Scope reads await exclusive admission.
                let sources = try await request.sourceScope(in: store)
                guard let fenceID = store.graphPresentationFence.presentationID else { continue }
                var snapshot: GraphSnapshot
                let rank: GraphLocalRank.Result?
                var hubIDs = Set<String>()
                var leftOutHubs = 0
                if let focus = request.focus {
                    try await admission?.wait()
                    let local = try await reader.localNeighborhood(
                        focusID: focus.nodeID, depth: request.depth, excluding: request.exclusions,
                        scope: sources.scope, time: request.time)
                    guard try await store.vaultExportGeneration() == sources.generation else { continue }
                    guard let local,
                        local.snapshot.nodes.contains(where: { $0.id == focus.nodeID && $0.kind == focus.kind })
                    else { return .focusUnavailable }
                    snapshot = local.snapshot
                    rank = local.ranking
                    hubIDs = local.hubIDs
                    leftOutHubs = local.leftOutHubs
                } else {
                    snapshot = try await reader.load(scope: sources.scope, time: request.time)
                    rank = nil
                }
                guard snapshot.generation == sources.generation else { continue }
                let libraryNodes = snapshot.nodes
                if request.allowsCalendar, let access = request.calendarAccess {
                    let wait: @Sendable () async throws -> Void = { [admission] in
                        try await admission?.wait()
                        guard access.mayProceed() else { throw CancellationError() }
                    }
                    let invitations = try await GraphCalendarProjection.read(
                        store: store, access: access, time: request.time, wait: wait)
                    var budget = GraphCalendarProjection.Budget()
                    let recordings = try await GraphCalendarProjection.recordings(
                        for: invitations, store: store, access: access, scope: sources.scope,
                        time: request.time, budget: &budget, wait: wait)
                    snapshot = try await snapshot.including(invitations, recordings: recordings)
                }
                if request.focus == nil { hubIDs = await Self.hubs(in: snapshot) }
                let nodes = await Self.sorted(snapshot.nodes, prior: prior)
                var aliases = [String: [String]]()
                if sources.scope.ownerIdentities {
                    let ids = await Self.ownerIDs(in: libraryNodes)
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
                let content = Content(
                    fenceID: fenceID, scope: sources.scope, snapshot: snapshot, nodes: nodes, aliases: aliases,
                    activity: activity, focusID: request.focus?.nodeID, rank: rank, hubIDs: hubIDs,
                    leftOutHubs: leftOutHubs,
                    calendarIDs: Set(
                        snapshot.nodes.dropFirst(libraryNodes.count).filter { $0.kind != .meeting }.map(\.id)))
                guard request.calendarAccess?.mayProceed() != false else { return .failed }
                guard store.graphPresentationFence.presentationID == fenceID else { continue }
                return .ready(content)
            } catch StoreError.conflict {
                continue
            } catch is GraphCalendarProjection.Overflow {
                return .invalidQuery(["Too many Calendar connections. Choose a shorter date range."])
            } catch GraphSourceScopeError.invalidQuery(let problems) {
                return .invalidQuery(problems)
            } catch {
                return .failed
            }
        }
        return .failed
    }

    /// Hub classification runs off the main actor: it sorts the committed frame's accepted degrees.
    @concurrent private nonisolated static func hubs(in snapshot: GraphSnapshot) async -> Set<String> {
        snapshot.hubIDs
    }

    @concurrent nonisolated static func ownerIDs(in nodes: [GraphNodeSummary]) async -> Set<String> {
        Set(nodes.lazy.filter { $0.kind == .person || $0.kind == .organization }.map(\.id))
    }

    /// The list's order. A narrower range keeps the order it had, which spares a large library a second sort by title.
    @concurrent nonisolated static func sorted(
        _ nodes: [GraphNodeSummary], prior: [GraphNodeSummary]
    ) async -> [GraphNodeSummary] {
        if prior.count >= nodes.count, !nodes.isEmpty {
            let wanted = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = prior.filter { wanted[$0.id] == $0 }
            if kept.count == nodes.count { return kept }
        }
        return nodes.sorted { left, right in
            let compared = left.title.localizedStandardCompare(right.title)
            return compared == .orderedSame ? left.id < right.id : compared == .orderedAscending
        }
    }
}

extension GraphSectionModel.Request {
    func sourceScope(in store: LocalStore) async throws -> GraphSourceScope {
        try await store.graphSourceScope(
            query: query, tagPaths: tagPaths, includeNotes: includeNotes, includeMeetings: includeMeetings,
            ownerIdentities: ownerIdentities, calendar: calendar, folderID: folderID)
    }

    @MainActor init(
        _ state: LibraryWindowState, time: GraphTimeFilter, focus: GraphFocus?, depth: GraphLocalRank.Depth = .one
    ) {
        let lens = state.effectiveLens
        let folderID: String?
        if case .folder(let id) = state.destination { folderID = id } else { folderID = nil }
        self.init(
            query: lens.query, tagPaths: lens.tagPaths, includeNotes: state.registry.shipped.contains(.notes),
            includeMeetings: state.registry.shipped.contains(.meetings),
            ownerIdentities: state.registry.shipped.contains(.people), calendar: state.calendar, time: time,
            folderID: folderID, focus: focus, depth: depth)
    }
}

extension GraphFocus {
    var nodeID: String {
        switch self {
        case .note(let id): "note:\(id)"
        case .meeting(let id): "meeting:\(id)"
        case .person(let id), .company(let id): id
        }
    }

    fileprivate var kind: GraphNodeSummary.Kind {
        switch self {
        case .note: .note
        case .meeting: .meeting
        case .person: .person
        case .company: .organization
        }
    }
}

/// Note, Meeting, Person and Company inspectors mount the same depth-one projection used by their full Graph route.
@MainActor
struct GraphLocalInspector: View {
    let library: LibraryWindowModel
    let settings: GraphWindowSettings
    let focus: GraphFocus
    let time: GraphTimeFilter?
    let admission: GraphCanvasAdmission?
    @Environment(\.graphPresentationAccess) private var access
    @State private var model: GraphSectionModel
    @State private var showsCanvas = true
    @State private var selectedID: String?
    @State private var retry = 0

    init(
        library: LibraryWindowModel, store: LocalStore, reader: GraphStore, settings: GraphWindowSettings,
        focus: GraphFocus, time: GraphTimeFilter?, admission: GraphCanvasAdmission?
    ) {
        self.library = library
        self.settings = settings
        self.focus = focus
        self.time = time
        self.admission = admission
        _model = State(initialValue: GraphSectionModel(store: store, reader: reader, admission: admission))
    }

    private var request: GraphSectionModel.Request {
        let time = self.time ?? settings.asOf.map(GraphTimeFilter.asOf) ?? .during(library.state.effectiveLens.range)
        return GraphSectionModel.Request(library.state, time: time, focus: focus)
    }

    var body: some View {
        let request = self.request
        let available = library.state.load == .ready && library.state.path.last == focus.origin
        Group {
            if available, case .ready(let result) = model.phase(for: request), let focusID = result.focusID {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Button("Show in Graph") {
                        guard isCurrent(result.presentationID) else { return }
                        let local = LocalGraphRoute(
                            focus: focus, time: result.snapshot.time, followsLens: time == nil && settings.asOf == nil)
                        library.state.open(.localGraph(local))
                    }
                    .accessibilityIdentifier("graph.local.open")
                    if !showsCanvas, admission != nil {
                        Button("Show Canvas") { showsCanvas = true }
                            .accessibilityIdentifier("graph.local.canvas")
                    }
                    GraphBrowser(
                        result: result, model: model, library: library, admission: admission,
                        calendar: request.calendar,
                        layout: .strata, hideHubs: false, preview: nil, showsCanvas: $showsCanvas,
                        selectedID: Binding(
                            get: { result.nodes.contains { $0.id == selectedID } ? selectedID : focusID },
                            set: { selectedID = $0 }),
                        hasPreview: { false }, isCurrent: { isCurrent(result.presentationID) }
                    )
                    .id(result.presentationID)
                    .frame(minHeight: 140)
                    GraphRankLimits(rank: result.rank, leftOutHubs: result.leftOutHubs) {
                        guard isCurrent(result.presentationID) else { return }
                        settings.openGraph(at: request.time, in: library)
                    }
                }
                .padding(HaloTokens.Spacing.sm)
            } else if available {
                switch model.phase(for: request) {
                case .loading: ProgressView("Loading Graph…")
                case .invalidQuery(let problems): Text(problems.joined(separator: " "))
                case .failed:
                    VStack {
                        Text("Couldn’t load Graph")
                        Button("Try Again") { retry += 1 }
                    }
                case .focusUnavailable, .ready:
                    Text("No matching connections for this item.")
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
        }
        .task(id: GraphSectionRoot.Attempt(request: request, available: available, retry: retry)) {
            if available { await model.observe(request) } else { model.clear() }
        }
        .onDisappear { model.clear() }
    }

    private func isCurrent(_ id: UUID) -> Bool {
        guard access?.isCurrent == true, library.state.load == .ready, library.state.path.last == focus.origin,
            case .ready(let content) = model.phase(for: request)
        else { return false }
        return content.presentationID == id
    }
}

private struct GraphRankLimits: View {
    let rank: GraphLocalRank.Result?
    let leftOutHubs: Int
    let openGraph: () -> Void

    var body: some View {
        if let rank {
            if leftOutHubs > 0 {
                Text(
                    leftOutHubs == 1
                        ? "One hub is left out. Open Graph to see it."
                        : "\(leftOutHubs) hubs are left out. Open Graph to see them.")
                Button("Open Graph", action: openGraph)
                    .accessibilityIdentifier("graph.local.global")
            }
            if rank.resultsTruncated { Text("Showing up to 150 items.") }
            if rank.edgeVisitsTruncated || rank.inspectionsTruncated {
                Text("Graph reached its relationship scan limit.")
            }
        }
    }
}

private struct GraphLocalConnections: View {
    let result: GraphSectionModel.Content
    let selectedID: String
    let local: LocalGraphRoute
    let depth: GraphLocalRank.Depth
    let openGraph: () -> Void
    let open: (LibraryRoute) -> Void

    var body: some View {
        let snapshot = result.snapshot
        let slots = snapshot.nodes.firstIndex { $0.id == selectedID }.map { Set(snapshot.incidentEdges(at: $0)) } ?? []
        let proofs = snapshot.proofs.reversed().filter { slots.contains($0.edge) }
        LazyVStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text("Connections")
                .haloTextStyle(HaloTokens.Typography.headline)
                .accessibilityAddTraits(.isHeader)
            GraphRankLimits(rank: result.rank, leftOutHubs: result.leftOutHubs, openGraph: openGraph)
            if proofs.isEmpty { Text("No matching relationships.") }
            ForEach(proofs, id: \.id) { proof in
                let edge = snapshot.edges[proof.edge]
                let labels = GraphRelationshipLabels(
                    source: snapshot.nodes[edge.source], target: snapshot.nodes[edge.target], predicate: edge.predicate,
                    status: edge.status, evidenceKind: proof.source, time: proof.time)
                if proof.source == .owner {
                    relationship(labels)
                } else {
                    Button {
                        open(
                            .localGraphCitation(
                                LocalGraphCitation(
                                    route: local, depth: depth.rawValue, evidenceID: proof.id, scope: result.scope,
                                    time: snapshot.time)))
                    } label: {
                        relationship(labels)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the cited source")
                    .accessibilityIdentifier("graph.local.evidence.\(proof.id)")
                }
                Divider()
            }
        }
    }

    private func relationship(_ labels: GraphRelationshipLabels) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(labels.relationship).haloTextStyle(HaloTokens.Typography.body)
            Text(labels.validity).foregroundStyle(HaloTokens.Color.ink2.color)
            Text(labels.provenance).foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A separate surface keeps the committed camera and pins intact. Only Apply crosses into Lens.
private struct GraphPlayOverlay: View {
    let result: GraphSectionModel.Content
    let reader: GraphStore
    let admission: GraphCanvasAdmission
    let calendarAccess: GraphCalendarSourceAccess?
    let generation: @MainActor () async throws -> VaultExportGeneration
    let calendar: Calendar
    let layout: GraphCanvasScene.Layout
    let hideHubs: Bool
    /// A full month keeps its pinned items here too.
    let webPins: [String: SIMD2<Double>]
    let strataPins: [String: Double]
    let now: Date
    let isCurrent: @MainActor @Sendable () -> Bool
    let finish: (GraphTimeFilter?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentation = GraphPresentation()
    @State private var play: GraphPlay?
    @State private var renderer: GraphCanvasRenderer?
    @State private var displayed: GraphTimeFilter?
    @State private var failed = false

    var body: some View {
        VStack {
            HStack {
                Text("Preview")
                if let displayed { Text(displayed.relationshipDateLabel) }
                Spacer()
                Button("Cancel") { finish(nil) }
                    .keyboardShortcut(.cancelAction)
            }
            if failed {
                Text("Couldn’t preview these dates. Try a shorter range.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let play, let renderer {
                GraphCanvasSurface(
                    presentation: presentation, pausedChanged: { _ in }, renderer: renderer,
                    admission: admission, isCurrent: isCurrent, preview: play.current.time,
                    selectedID: .constant(nil), failed: { failed = true }, hasPreview: { true }
                )
                .accessibilityHidden(true)
                HStack {
                    Button("Previous") { self.play?.step(forward: false) }.disabled(play.index == 0)
                    Button(play.playing ? "Pause" : "Play") { self.play?.toggle() }
                    Button("Next") { self.play?.step(forward: true) }.disabled(play.atEnd)
                    Spacer()
                    Button("Apply") {
                        guard isCurrent(), displayed == self.play?.current.time else { return }
                        finish(displayed)
                    }
                }
                .disabled(displayed != play.current.time)
                .task(id: play.playing && displayed == play.current.time ? play.index : nil) {
                    guard play.playing, displayed == play.current.time else { return }
                    do {
                        try await Task.sleep(for: GraphPlay.cadence)
                        try await admission.wait()
                        try Task.checkCancellation()
                        if isCurrent(), self.play?.index == play.index { self.play?.tick() }
                    } catch {}
                }
            } else {
                ProgressView("Preparing preview…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(HaloTokens.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HaloTokens.Color.ground.color)
        .task(priority: .utility) { await prepare() }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced, play?.playing == true { play?.toggle() }
        }
        .onDisappear {
            presentation.previewPresented = nil
            presentation.view?.retire()
            renderer = nil
            play = nil
        }
    }

    private func prepare() async {
        let window: DateInterval
        switch result.snapshot.time {
        case .during(let range?):
            window = range
        case .during(nil):
            window = result.activity.extent(for: result.snapshot.time, now: now, calendar: calendar)
        case .asOf(let end):
            let start = calendar.date(byAdding: .day, value: -7, to: end) ?? end
            window = DateInterval(start: start, end: end)
        }
        do {
            let wait: @Sendable () async throws -> Void = { [admission, isCurrent] in
                try await admission.wait()
                guard await isCurrent() else { throw CancellationError() }
            }
            let currentGeneration = try await generation()
            var prepared = try await reader.preparePlay(
                scope: result.scope, generation: currentGeneration, presentationID: result.presentationID,
                window: window, reduceMotion: reduceMotion, calendarAccess: calendarAccess, wait: wait)
            guard isCurrent() else { return }
            let scene = try await GraphCanvasScene.build(
                snapshot: prepared.union, calendar: calendar, presentationID: prepared.presentationID,
                layout: layout, hubIDs: result.hubIDs, hideHubs: hideHubs, webPins: webPins,
                strataPins: strataPins, wait: admission.layoutWait)
            try await admission.wait()
            let candidate = try await GraphCanvasRenderer(
                scene: scene, snapshot: prepared.union, playMasks: prepared.masks)
            try await admission.wait()
            try Task.checkCancellation()
            guard isCurrent() else { return }
            presentation.previewPresented = { [displayed = $displayed] filter in
                displayed.wrappedValue = filter
            }
            if reduceMotion, prepared.playing { prepared.toggle() }
            renderer = candidate
            play = prepared
        } catch {
            if !Task.isCancelled, isCurrent() { failed = true }
        }
    }
}
