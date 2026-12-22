import HaloCore
import HaloData
import HaloUI
import SwiftUI

@MainActor
struct GraphOwnerTimelineView: View {
    let store: LocalStore
    let identityID: String
    let usesSharedDates: Bool
    let calendarSnapshot: GraphSnapshot?
    let onDateChange: (GraphTimeFilter) -> Void
    let editWorkplace: ((String, GraphEvidenceScope, GraphTimeFilter, GraphWorkplaceAction) -> Void)?
    let open: (LibraryRoute) -> Void

    @Environment(\.graphPresentationAccess) private var access
    @Environment(\.graphAdmission) private var admission
    @State private var timeline: GraphOwnerTimelineModel
    @State private var showingDates = false
    @State private var retry = 0

    init(
        store: LocalStore, identityID: String, scope: GraphEvidenceScope = GraphOwnerTimelineModel.scope,
        time: GraphTimeFilter = .during(nil), usesSharedDates: Bool = false, calendarSnapshot: GraphSnapshot? = nil,
        onDateChange: @escaping (GraphTimeFilter) -> Void = { _ in },
        editWorkplace: ((String, GraphEvidenceScope, GraphTimeFilter, GraphWorkplaceAction) -> Void)? = nil,
        open: @escaping (LibraryRoute) -> Void
    ) {
        self.store = store
        self.identityID = identityID
        self.usesSharedDates = usesSharedDates
        self.calendarSnapshot = calendarSnapshot
        self.onDateChange = onDateChange
        self.editWorkplace = editWorkplace
        self.open = open
        _timeline = State(initialValue: GraphOwnerTimelineModel(scope: scope, time: time))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            HStack {
                Text(usesSharedDates ? "Connections" : "Relationships")
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !usesSharedDates {
                    Button(timeline.time.relationshipDateLabel) { showingDates = true }
                        .accessibilityHint("Change the relationship dates")
                        .popover(isPresented: $showingDates, arrowEdge: .bottom) {
                            GraphTimelineDateFilter(time: timeline.time) { time in
                                guard access?.isCurrent != false else { return }
                                timeline.apply(time)
                                onDateChange(time)
                                showingDates = false
                            }
                            .background(GraphProtectedTransient())
                        }
                }
            }
            if let calendarSnapshot {
                GraphInvitationConnections(snapshot: calendarSnapshot, selectedID: identityID)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(timeline.rows, id: \.evidenceID) { row in
                    let labels = GraphRelationshipLabels(row)
                    if row.evidenceKind == .owner {
                        HStack {
                            relationship(labels, isOwner: true)
                                .accessibilityElement(children: .combine)
                            if let editWorkplace {
                                ForEach([GraphWorkplaceAction.end, .remove], id: \.self) { action in
                                    if timeline.canEditWorkplace(row, action: action) {
                                        Button("\(action.title)…") {
                                            guard access?.isCurrent != false else { return }
                                            editWorkplace(row.evidenceID, timeline.readScope, timeline.time, action)
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        Button {
                            guard access?.isCurrent != false else { return }
                            if let route = timeline.citation(for: row.evidenceID) { open(route) }
                        } label: {
                            relationship(labels, isOwner: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(labels.relationship)
                        .accessibilityValue(labels.validity)
                        .accessibilityIdentifier("graph.timeline.evidence.\(row.evidenceID)")
                        .accessibilityHint("Opens the cited source")
                    }
                    Divider()
                }
            }
            if timeline.failed {
                Text("Halo couldn’t load these relationships.")
                Button("Try Again") { retry += 1 }
            } else if timeline.loading {
                ProgressView("Loading relationships…")
            } else if timeline.rows.isEmpty, calendarSnapshot == nil {
                Text(
                    usesSharedDates || timeline.time != .during(nil)
                        ? "No matching relationships."
                        : "Nothing links here yet. Notes and finished meetings that use this name appear with their dates."
                )
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            } else if timeline.hasMore {
                Button("Load More") { timeline.loadMore() }
            }
        }
        .task(id: retry) { await timeline.observe(store) }
        .task(id: timeline.request) { [request = timeline.request] in
            await timeline.load(request, from: store, identityID: identityID, admission: admission)
        }
        .onDisappear { timeline.suspend() }
    }

    private func relationship(_ labels: GraphRelationshipLabels, isOwner: Bool) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(labels.relationship)
                .haloTextStyle(HaloTokens.Typography.body)
            Text(labels.validity)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            if isOwner {
                Text(labels.provenance)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct GraphRelationshipLabels {
    let relationship: String
    let validity: String
    let provenance: String

    init(_ row: GraphNeighbor) {
        self.init(
            source: row.source, target: row.target, predicate: row.predicate,
            status: row.status, evidenceKind: row.evidenceKind, time: row.time)
    }

    init(_ detail: GraphSnapshot.EdgeDetail) {
        self.init(
            source: detail.source, target: detail.target, predicate: detail.predicate,
            status: detail.status, evidenceKind: detail.proof.source, time: detail.proof.time)
    }

    init(
        source: GraphNodeSummary, target: GraphNodeSummary, predicate: GraphNeighbor.Predicate,
        status: GraphNeighbor.Status, evidenceKind: GraphEvidenceLocation.Source.Kind?, time: GraphEvidenceTime
    ) {
        let englishPredicate = predicate.rawValue.replacingOccurrences(of: "_", with: " ").lowercased()
        let predicateLabel =
            // Calendar evidence is an invitation, never presence (add-knowledge-graph D3).
            (evidenceKind == nil || evidenceKind == .calendar) && predicate == .attended
            ? String(localized: "Invited") : String(localized: String.LocalizationValue(englishPredicate))
        relationship = String(localized: "\(source.title) · \(predicateLabel) · \(target.title)")
        let date: String
        switch time {
        case .point(let point):
            date = Self.moment(point)
        case .interval(let start, let end):
            let first = Self.moment(start)
            if let end {
                // A mention in a meeting lasts for its line: the minute it was said is enough.
                let last = Self.moment(end)
                date = first == last ? first : String(localized: "\(first) to \(last)")
            } else {
                date = String(localized: "From \(first)")
            }
        }
        switch status {
        case .accepted: validity = date
        case .ended: validity = String(localized: "\(date) · Ended")
        case .superseded: validity = String(localized: "\(date) · Superseded")
        }
        switch evidenceKind {
        case nil, .calendar:
            provenance =
                predicate == .occurrenceOf
                ? String(localized: "Recorded Calendar occurrence")
                : String(localized: "Calendar invitation · Attendance unknown")
        case .note: provenance = String(localized: "From a note")
        case .meeting: provenance = String(localized: "From a meeting")
        case .owner: provenance = String(localized: "Added in People")
        }
    }

    /// A day's start stands for the whole day: workplaces are entered as dates, and "12:00 AM" was never said.
    private static func moment(_ date: Date) -> String {
        let wholeDay = Calendar.current.startOfDay(for: date) == date
        return date.formatted(date: .abbreviated, time: wholeDay ? .omitted : .shortened)
    }
}

extension GraphWorkplaceAction {
    var title: String {
        switch self {
        case .end: "End Workplace"
        case .remove: "Remove Workplace"
        }
    }
}

extension GraphTimeFilter {
    var relationshipDateLabel: String {
        switch self {
        case .during(nil): "All time"
        case .during(let range?):
            "\(range.start.formatted(date: .abbreviated, time: .shortened)) until \(range.end.formatted(date: .abbreviated, time: .shortened))"
        case .asOf(let date): "As of \(date.formatted(date: .abbreviated, time: .shortened))"
        }
    }
}

@MainActor
struct GraphTimelineDateFilter: View {
    private enum Mode: Hashable { case allTime, during, asOf }

    let apply: (GraphTimeFilter) -> Void
    @State private var mode: Mode
    @State private var start: Date
    @State private var end: Date

    init(time: GraphTimeFilter, apply: @escaping (GraphTimeFilter) -> Void) {
        self.apply = apply
        let now = Date.now
        let lastWeek = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        switch time {
        case .during(nil):
            _mode = State(initialValue: .allTime)
            _start = State(initialValue: lastWeek)
            _end = State(initialValue: now)
        case .during(let range?):
            _mode = State(initialValue: .during)
            _start = State(initialValue: range.start)
            _end = State(initialValue: range.end)
        case .asOf(let date):
            _mode = State(initialValue: .asOf)
            _start = State(initialValue: Calendar.current.date(byAdding: .day, value: -7, to: date) ?? date)
            _end = State(initialValue: date)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Picker("Relationship dates", selection: $mode) {
                Text("All time").tag(Mode.allTime)
                Text("During").tag(Mode.during)
                Text("As of").tag(Mode.asOf)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if mode == .during {
                DateField("From", selection: $start, registersUndo: false)
                DateField("Until", selection: $end, isInvalid: start >= end, registersUndo: false)
            } else if mode == .asOf {
                DateField("As of", selection: $end, preference: .recent, registersUndo: false)
            }
            Button("Apply") {
                switch mode {
                case .allTime: apply(.during(nil))
                case .during: apply(.during(DateInterval(start: start, end: end)))
                case .asOf: apply(.asOf(end))
                }
            }
            .disabled(mode == .during && start >= end)
        }
        .padding(HaloTokens.Spacing.lg)
        .frame(width: 300)
    }
}

@MainActor
@Observable
final class GraphOwnerTimelineModel {
    /// People timelines may cite retained Notes and finalized Meetings in the local library.
    static let scope = GraphEvidenceScope(notes: .all, meetings: .all, relationScopes: ["owner"], ownerIdentities: true)

    let readScope: GraphEvidenceScope
    private(set) var time: GraphTimeFilter
    private(set) var rows: [GraphNeighbor] = []
    private(set) var loading = true
    private(set) var failed = false
    private(set) var request = 0
    private(set) var observing = false

    private var next: GraphTimelineCursor?
    var hasMore: Bool { next != nil }

    init(scope: GraphEvidenceScope = GraphOwnerTimelineModel.scope, time: GraphTimeFilter = .during(nil)) {
        readScope = scope
        self.time = time
    }

    func observe(_ store: LocalStore) async {
        suspend()
        do {
            let changes = try await store.observeGraphTimelineChanges()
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

    func apply(_ time: GraphTimeFilter) {
        guard self.time != time else { return }
        self.time = time
        reset()
    }

    func citation(for evidenceID: String) -> LibraryRoute? {
        // Only a note or a meeting has words to open.
        guard
            rows.contains(where: {
                $0.evidenceID == evidenceID && ($0.evidenceKind == .note || $0.evidenceKind == .meeting)
            })
        else { return nil }
        return .graphCitation(evidenceID: evidenceID, scope: readScope, time: time)
    }

    func canEditWorkplace(_ row: GraphNeighbor, action: GraphWorkplaceAction) -> Bool {
        guard time == .during(nil), row.evidenceKind == .owner, row.predicate == .worksAt else { return false }
        return row.status == .accepted || action == .remove
    }

    func suspend() {
        observing = false
        reset()
    }

    func loadMore() {
        guard !loading, hasMore else { return }
        loading = true
        request += 1
    }

    func load(
        _ requested: Int, from store: LocalStore, identityID: String, admission: GraphCanvasAdmission? = nil
    ) async {
        guard observing, loading, requested == request else { return }
        let query = GraphNeighborQuery(
            nodeID: identityID, scope: readScope, time: time, includeMentions: true)
        var cursor = next
        var restarts = 0
        while requested == request, !Task.isCancelled {
            do {
                try await admission?.wait()
                let page = try await store.graphTimeline(query, after: cursor)
                guard requested == request, !Task.isCancelled else { return }
                cursor = page.next
                if page.rows.isEmpty, cursor != nil { continue }
                next = cursor
                rows.append(contentsOf: page.rows)
                loading = false
                return
            } catch StoreError.conflict where restarts < 2 {
                guard requested == request, !Task.isCancelled else { return }
                restarts += 1
                rows = []
                next = nil
                cursor = nil
            } catch {
                guard requested == request, !Task.isCancelled else { return }
                fail()
                return
            }
        }
    }

    private func reset() {
        rows = []
        next = nil
        loading = true
        failed = false
        request += 1
    }

    private func fail() {
        reset()
        loading = false
        failed = true
    }
}
