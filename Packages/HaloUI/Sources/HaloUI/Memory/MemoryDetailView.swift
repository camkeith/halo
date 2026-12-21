import SwiftUI

/// One memory's page (add-agent-memory D7). The app writes every sentence.
public struct MemoryDetailState: Equatable, Sendable {
    /// A place that holds the words: where they came from, or where they are said too.
    public struct Place: Equatable, Identifiable, Sendable {
        public let id: String
        public let symbol: String
        public let title: String
        /// "Note · November 12 · In Trash"
        public let line: String
        public let canOpen: Bool

        public init(id: String, symbol: String, title: String, line: String, canOpen: Bool) {
            self.id = id
            self.symbol = symbol
            self.title = title
            self.line = line
            self.canOpen = canOpen
        }
    }

    public struct Version: Equatable, Identifiable, Sendable {
        public let id: String
        public let words: String
        /// "True from March 2024 to November 12." or "Corrected on November 12."
        public let line: String

        public init(id: String, words: String, line: String) {
            self.id = id
            self.words = words
            self.line = line
        }
    }

    public var words: String
    /// "Fact" or "How Halo answers".
    public var kind: String
    public var dates: String
    /// "The note has changed since.", "Its call is in Trash…"
    public var notes: [String]
    /// "Halo forgets this when you delete this call." with Keep. Nil when nothing would take it.
    public var goesWith: String?
    /// It ended, so it can only be read and forgotten.
    public var isPast: Bool
    public var sources: [Place]
    public var alsoIn: [Place]
    public var earlier: [Version]

    public init(
        words: String, kind: String, dates: String, notes: [String] = [], goesWith: String? = nil,
        isPast: Bool = false, sources: [Place] = [], alsoIn: [Place] = [], earlier: [Version] = []
    ) {
        self.words = words
        self.kind = kind
        self.dates = dates
        self.notes = notes
        self.goesWith = goesWith
        self.isPast = isPast
        self.sources = sources
        self.alsoIn = alsoIn
        self.earlier = earlier
    }
}

public struct MemoryDetailActions {
    public var edit: @MainActor () -> Void = {}
    public var end: @MainActor () -> Void = {}
    public var forget: @MainActor () -> Void = {}
    public var keep: @MainActor () -> Void = {}
    public var open: @MainActor (MemoryDetailState.Place.ID) -> Void = { _ in }
    public var removeVersion: @MainActor (MemoryDetailState.Version.ID) -> Void = { _ in }

    public init() {}
}

public struct MemoryDetailView: View {
    private let state: MemoryDetailState
    private let actions: MemoryDetailActions

    public init(state: MemoryDetailState, actions: MemoryDetailActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                    Text(verbatim: state.words)
                        .haloTextStyle(HaloTokens.Typography.heading)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    secondary("\(state.kind). \(state.dates)")
                    ForEach(state.notes, id: \.self) { note in
                        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                            StatusGlyph(.info)
                            secondary(note)
                        }
                    }
                    HStack(spacing: HaloTokens.Spacing.xs) {
                        if !state.isPast {
                            button("Edit…", actions.edit)
                            button("No Longer True…", actions.end)
                        }
                        button("Forget…", actions.forget)
                    }
                    // The labels, not their hover fills, align with the text above.
                    .padding(.leading, -HaloTokens.Spacing.sm)
                }
                section("Where it came from", state.sources) {
                    place($0)
                } footer: {
                    if let goesWith = state.goesWith {
                        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                            secondary(goesWith)
                            Spacer(minLength: HaloTokens.Spacing.sm)
                            button("Keep", actions.keep)
                                .accessibilityHint("Keeps this memory when its source is deleted")
                        }
                    }
                }
                section("Also said in", state.alsoIn) {
                    place($0)
                } footer: {
                }
                section("Earlier", state.earlier) {
                    version($0)
                } footer: {
                }
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder private func section<Item: Identifiable>(
        _ title: String, _ items: [Item], @ViewBuilder row: @escaping (Item) -> some View,
        @ViewBuilder footer: () -> some View
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                    ForEach(items) { row($0) }
                    footer()
                }
                .padding(HaloTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
            }
        }
    }

    private func place(_ place: MemoryDetailState.Place) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Image(systemName: place.symbol)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(verbatim: place.title)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(2)
                secondary(place.line)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: HaloTokens.Spacing.sm)
            let open = button("Open") { actions.open(place.id) }.accessibilityLabel("Open \(place.title)")
            // Rows without it are as tall as the others.
            if place.canOpen { open } else { open.hidden() }
        }
    }

    private func version(_ version: MemoryDetailState.Version) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(verbatim: version.words)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                secondary(version.line)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: HaloTokens.Spacing.sm)
            button("Remove This Version…") { actions.removeVersion(version.id) }
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(verbatim: text)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action).askControlStyle(AskPlainButtonStyle(appearance: .system))
    }
}
