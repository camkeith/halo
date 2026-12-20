import SwiftUI

/// What the Memory section draws (add-agent-memory D7). The app writes every sentence.
public struct MemoryListState: Equatable, Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        /// The memory's id.
        public let id: String
        public let words: String
        /// "You told Halo, November 12. True since March 2024."
        public let line: String
        /// "Its call is in Trash, so Ask does not use it." or "The note has changed since."
        public let note: String?
        /// No answer reads it now.
        public let isGrey: Bool
        /// It ended, so it can only be read and forgotten.
        public let isPast: Bool

        public init(
            id: String, words: String, line: String, note: String? = nil, isGrey: Bool = false, isPast: Bool = false
        ) {
            self.id = id
            self.words = words
            self.line = line
            self.note = note
            self.isGrey = isGrey
            self.isPast = isPast
        }

        public var accessibilityLabel: String { [words, line, note].compactMap { $0 }.joined(separator: " ") }
    }

    public struct Group: Equatable, Sendable {
        public let title: String
        public let rows: [Row]

        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    /// Something about every memory: Use memory is off, the model did not pass, there is no more room.
    public struct Notice: Equatable, Sendable {
        public let text: String
        /// Its one action turns Use memory on.
        public let turnsOn: Bool

        public init(_ text: String, turnsOn: Bool = false) {
            self.text = text
            self.turnsOn = turnsOn
        }
    }

    public enum Load: Sendable { case loading, ready, failed }

    public var load: Load
    /// Only groups with rows.
    public var groups: [Group]
    public var notices: [Notice]
    /// The library holds a memory, shown or not.
    public var hasMemories: Bool
    public var showsPast: Bool
    public var isSearching: Bool

    public init(
        load: Load = .loading, groups: [Group] = [], notices: [Notice] = [], hasMemories: Bool = false,
        showsPast: Bool = false, isSearching: Bool = false
    ) {
        self.load = load
        self.groups = groups
        self.notices = notices
        self.hasMemories = hasMemories
        self.showsPast = showsPast
        self.isSearching = isSearching
    }

    public static let about =
        "Memory keeps the sentences you ask Halo to remember, encrypted on this Mac. "
        + "Halo refuses passwords and card numbers, and asks before it keeps a private fact. It can miss one."

    var isOff: Bool { notices.contains(where: \.turnsOn) }
}

public struct MemoryListActions {
    public var open: @MainActor (String) -> Void = { _ in }
    public var edit: @MainActor (String) -> Void = { _ in }
    public var end: @MainActor (String) -> Void = { _ in }
    public var forget: @MainActor (String) -> Void = { _ in }
    public var newMemory: @MainActor () -> Void = {}
    public var forgetAll: @MainActor () -> Void = {}
    public var showPast: @MainActor (Bool) -> Void = { _ in }
    public var turnOn: @MainActor () -> Void = {}
    public var tryAgain: @MainActor () -> Void = {}

    public init() {}
}

/// The Memory section's root: one list with its groups, the sentence about what it keeps, and the empty states.
public struct MemoryListView: View {
    private let state: MemoryListState
    private let actions: MemoryListActions
    @Binding private var selection: String?
    @State private var skeletonDue = false

    public init(state: MemoryListState, selection: Binding<String?>, actions: MemoryListActions) {
        self.state = state
        self.actions = actions
        _selection = selection
    }

    public var body: some View {
        content
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(action: actions.newMemory) { Label("New Memory", systemImage: "plus") }
                        .help("New Memory")
                    Menu {
                        Toggle(
                            "Show Past Memories",
                            isOn: Binding(get: { state.showsPast }, set: { actions.showPast($0) }))
                        Divider()
                        Button("Forget All Memories…", role: .destructive, action: actions.forgetAll)
                            .disabled(!state.hasMemories)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                    .help("More for Memory")
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch state.load {
        case .loading:
            Group {
                if skeletonDue { SkeletonRows() } else { Ground() }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { skeletonDue = true }
            }
        case .failed:
            EmptyStateView(
                title: "Couldn’t open your library", sentence: "Your memories are still on this Mac.",
                actionTitle: "Try Again", action: actions.tryAgain)
        case .ready where !state.groups.isEmpty:
            list
        case .ready where state.isSearching:
            EmptyStateView(title: "No matches", sentence: "No memory holds these words.")
        case .ready where state.isOff:
            EmptyStateView(
                title: "Nothing remembered yet",
                sentence: "Use memory is off. Ask saves nothing and reads nothing here until you turn it on.",
                actionTitle: "Turn On", action: actions.turnOn)
        case .ready:
            EmptyStateView(
                title: "Nothing remembered yet",
                sentence: "Tell Ask “remember that” and it appears here. \(MemoryListState.about)",
                actionTitle: "New Memory", action: actions.newMemory)
        }
    }

    private var list: some View {
        List(selection: $selection) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(MemoryListState.about)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(state.notices, id: \.text) { notice in
                    MemoryNoticeLine(notice: notice, turnOn: actions.turnOn)
                }
            }
            .padding(.top, HaloTokens.Spacing.md)
            .listRowInsets(LedgerInsets.row)
            .listRowSeparator(.hidden)
            .selectionDisabled()
            ForEach(state.groups, id: \.title) { group in
                Text(group.title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .padding(.top, HaloTokens.Spacing.lg)
                    .padding(.bottom, HaloTokens.Spacing.xs)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(LedgerInsets.row)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                ForEach(group.rows) { row in
                    MemoryRow(row: row)
                        .ledgerRow(selected: selection == row.id) {
                            selection = row.id
                            actions.open(row.id)
                        }
                        .accessibilityActions { menu(row) }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .tag(row.id)
                }
            }
        }
        .libraryListChrome()
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = row(ids.first) { menu(row) }
        } primaryAction: { ids in
            if let id = ids.first { actions.open(id) }
        }
        .onDeleteCommand {
            if let row = row(selection) { actions.forget(row.id) }
        }
    }

    private func row(_ id: String?) -> MemoryListState.Row? {
        state.groups.lazy.flatMap(\.rows).first { $0.id == id }
    }

    @ViewBuilder private func menu(_ row: MemoryListState.Row) -> some View {
        Button("Open") { actions.open(row.id) }
        if !row.isPast {
            Button("Edit…") { actions.edit(row.id) }
            Button("No Longer True…") { actions.end(row.id) }
        }
        Divider()
        Button("Forget…", role: .destructive) { actions.forget(row.id) }
    }
}

struct MemoryNoticeLine: View {
    let notice: MemoryListState.Notice
    let turnOn: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(.info)
            Text(notice.text)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if notice.turnsOn {
                Button("Turn On", action: turnOn).askControlStyle(AskPlainButtonStyle(appearance: .system))
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.md)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .background(HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
        .accessibilityElement(children: .contain)
    }
}

private struct MemoryRow: View {
    let row: MemoryListState.Row
    @Environment(\.ledgerSelected) private var selected
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            Text(verbatim: row.words)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(RowInk(token: row.isGrey ? HaloTokens.Color.ink2 : HaloTokens.Color.ink))
            Text(verbatim: [row.line, row.note].compactMap { $0 }.joined(separator: " "))
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .background {
            RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                .fill(HaloTokens.Color.selection.color.opacity(0.6))
                .padding(.horizontal, HaloTokens.Layout.contentInset - HaloTokens.Spacing.sm)
                .opacity(hovering && !selected ? 1 : 0)
                .animation(
                    reduceMotion
                        ? .linear(duration: HaloTokens.Motion.reduceMotionFade)
                        : .easeInOut(duration: HaloTokens.Motion.quick),
                    value: hovering
                )
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }
}
