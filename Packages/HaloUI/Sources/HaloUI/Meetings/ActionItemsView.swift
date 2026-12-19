import SwiftUI

/// The Action items section: what the person added from every meeting's suggestions, by status. Each row is the same record the
/// meeting's Summary tab shows, so a change in one place shows in the other.
public struct ActionItemsViewState: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var action: MeetingActionState
        public var meetingID: String
        /// "Weekly planning · Dec 18".
        public var meeting: String
        public var id: String { action.id }

        public init(action: MeetingActionState, meetingID: String, meeting: String) {
            self.action = action
            self.meetingID = meetingID
            self.meeting = meeting
        }
    }

    public struct Group: Equatable, Sendable, Identifiable {
        public var status: MeetingActionStatus
        public var rows: [Row]
        public var id: MeetingActionStatus { status }
    }

    public var groups: [Group]

    /// To do and Waiting by date, undated last; Done newest meeting first, as given.
    public init(rows: [Row]) {
        groups = MeetingActionStatus.allCases.compactMap { status in
            let matching = rows.filter { $0.action.status == status }
            guard !matching.isEmpty else { return nil }
            guard status != .done else { return Group(status: status, rows: matching) }
            let dated = matching.filter { $0.action.dueDay != nil }
                .enumerated()
                .sorted { ($0.element.action.dueDay ?? "", $0.offset) < ($1.element.action.dueDay ?? "", $1.offset) }
                .map(\.element)
            return Group(status: status, rows: dated + matching.filter { $0.action.dueDay == nil })
        }
    }

    public static let emptyTitle = "Nothing to do yet"
    public static let emptyDetail =
        "Halo suggests action items on each meeting's page. The ones you add are listed here."
}

public struct ActionItemsView: View {
    private let state: ActionItemsViewState
    private let perform: @MainActor @Sendable (MeetingSummaryAction) -> Void
    private let open: @MainActor (_ meetingID: String, _ anchor: MeetingSummaryAnchor?) -> Void
    @State private var showsDone: Bool
    @FocusState private var pageFocused: Bool

    public init(
        state: ActionItemsViewState, showsDone: Bool = false,
        perform: @escaping @MainActor @Sendable (MeetingSummaryAction) -> Void,
        open: @escaping @MainActor (_ meetingID: String, _ anchor: MeetingSummaryAnchor?) -> Void
    ) {
        self.state = state
        self.perform = perform
        self.open = open
        _showsDone = State(initialValue: showsDone)
    }

    public var body: some View {
        ScrollView {
            if state.groups.isEmpty {
                VStack(spacing: HaloTokens.Spacing.sm) {
                    Text(ActionItemsViewState.emptyTitle)
                        .haloTextStyle(HaloTokens.Typography.titleEmpty)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .accessibilityAddTraits(.isHeader)
                    Text(ActionItemsViewState.emptyDetail)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, HaloTokens.Spacing.xl6 * 2)
            } else {
                LazyVStack(alignment: .leading, spacing: HaloTokens.Spacing.xl2) {
                    ForEach(state.groups) { group in
                        section(group)
                    }
                }
                .padding(.horizontal, HaloTokens.Spacing.xl3)
                .padding(.vertical, HaloTokens.Spacing.xl2)
                .frame(maxWidth: HaloTokens.Layout.readingMeasure + 2 * HaloTokens.Spacing.xl3, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // The page takes the first focus, not the first item's text, where a stray key would replace it.
        .focusable()
        .focusEffectDisabled()
        .focused($pageFocused)
        .defaultFocus($pageFocused, true)
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(LibrarySection.actionItems.title)
    }

    @ViewBuilder private func section(_ group: ActionItemsViewState.Group) -> some View {
        let hidden = group.status == .done && !showsDone
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Text(group.status.title)
                    .haloTextStyle(HaloTokens.Typography.heading)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .accessibilityAddTraits(.isHeader)
                Text(group.rows.count, format: .number)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                if group.status == .done {
                    Button(showsDone ? "Hide" : "Show") { showsDone.toggle() }
                        .buttonStyle(HaloButtonStyle(.plain, size: .small))
                        .accessibilityLabel(showsDone ? "Hide done items" : "Show done items")
                }
            }
            if !hidden {
                ForEach(group.rows) { row in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        MeetingActionRow(action: row.action, perform: perform) { anchor in
                            open(row.meetingID, anchor)
                        }
                        Button(row.meeting) { open(row.meetingID, nil) }
                            .buttonStyle(.plain)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .padding(.leading, HaloTokens.Spacing.xl2)
                            .accessibilityLabel("Open \(row.meeting)")
                    }
                }
            }
        }
    }
}
