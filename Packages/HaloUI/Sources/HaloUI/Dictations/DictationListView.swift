import SwiftUI

/// The Dictations section root (add-dictation-history D10, add-library-views D18): day sections of 48 pt rows in a
/// `List` with the system's selection, `ground` under the sidebar and the toolbar, the row menu, and the keyboard map
/// from `DictationsKeyCommand`; Return and a double-click open the detail. Empty, locked, history-off and no-match
/// states replace the rows; loading shows skeleton rows only after 300 ms. Gold appears only in a transcribing row's
/// Writing motion. With `focusSearch` the window's toolbar field supplies the query and ⌘F focuses it; without it
/// the list has its own search field (only where a query can act).
public struct DictationListView: View {
    private let state: DictationsViewState
    private let actions: DictationsActions
    private let focusSearch: (@MainActor () -> Void)?

    @State private var pendingDelete: String?
    @State private var showSkeleton = false
    @FocusState private var searchFocused: Bool

    public init(
        state: DictationsViewState, actions: DictationsActions, focusSearch: (@MainActor () -> Void)? = nil
    ) {
        self.state = state
        self.actions = actions
        self.focusSearch = focusSearch
    }

    public var body: some View {
        searchable(content)
            .confirmationDialog(
                DictationsCopy.deleteTitle,
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
            ) {
                Button(DictationsCopy.deleteButton, role: .destructive) {
                    if let id = pendingDelete { actions.delete(id) }
                    pendingDelete = nil
                }
            } message: {
                Text(DictationsCopy.deleteMessage)
            }
    }

    /// The search field, only where a query can change what is on screen (no dead control).
    @ViewBuilder private func searchable(_ view: some View) -> some View {
        if focusSearch == nil, state.emptyKind.showsSearch {
            view
                .searchable(
                    text: Binding(get: { state.query }, set: { actions.search($0) }),
                    prompt: Text(DictationsCopy.searchPrompt)
                )
                .searchFocused($searchFocused)
        } else {
            view
        }
    }

    @ViewBuilder private var content: some View {
        switch state.emptyKind {
        case .none, .historyOffWithRecovered:
            list
        case .loading:
            skeleton
        case .noMatches, .searchFailed, .empty, .historyOff, .libraryLocked:
            DictationsEmptyStateView(kind: state.emptyKind, actions: actions)
        }
    }

    private var list: some View {
        List(selection: Binding(get: { state.selection }, set: { actions.select($0) })) {
            if state.emptyKind == .historyOffWithRecovered {
                Section { banner }
            }
            ForEach(state.sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        DictationRowView(row: row).tag(row.id)
                    }
                } header: {
                    Text(Self.header(section.styledTitle))
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let row = row(id) { menu(row) }
        } primaryAction: { ids in
            if let id = ids.first { actions.open(id) }
        }
        .onDeleteCommand { key(.delete) }
        .onCommand(#selector(NSText.copy(_:))) { key(.commandC) }
        .onKeyPress(.space) { key(.space) ? .handled : .ignored }
        .onKeyPress(.upArrow) { key(.up) ? .handled : .ignored }
        .onKeyPress(.downArrow) { key(.down) ? .handled : .ignored }
        .onKeyPress(phases: .down) { press in
            guard press.modifiers == .command, press.characters == "f" else { return .ignored }
            return key(.commandF) ? .handled : .ignored
        }
    }

    private var banner: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            StatusGlyph(.info)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Text(DictationsCopy.historyOffLine)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let title = state.emptyKind.actionTitle {
                    Button(title) { actions.openPrivacySettings() }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                }
            }
        }
        .padding(.vertical, HaloTokens.Spacing.xs)
        .selectionDisabled()
    }

    /// Skeleton rows, only after 300 ms (DESIGN.md loading states). They do not move.
    private var skeleton: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if showSkeleton {
                    ForEach(0..<6, id: \.self) { index in
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                            bar(width: index.isMultiple(of: 2) ? 220 : 180)
                            bar(width: 120)
                        }
                        .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.listRow, alignment: .leading)
                    }
                }
            }
            .padding(HaloTokens.Layout.contentInset)
        }
        .scrollDisabled(true)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .accessibilityHidden(true)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            showSkeleton = true
        }
    }

    private func bar(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.xs)
            .fill(HaloTokens.Color.sunken.color)
            .frame(width: width, height: 10)
    }

    @ViewBuilder private func menu(_ row: DictationRowState) -> some View {
        ForEach(Array(row.menu.enumerated()), id: \.offset) { _, item in
            switch item {
            case .copy: Button(item.title) { actions.copy(row.id) }
            case .play: Button(item.title) { actions.play(row.id) }
            case .transcribe: Button(item.title) { actions.transcribe(row.id) }
            case .retry(let engines) where engines.count == 1:
                Button(item.title) { actions.retry(row.id, engines[0].id) }
            case .retry(let engines):
                Menu(item.title) {
                    ForEach(engines) { engine in
                        Button(engine.name) { actions.retry(row.id, engine.id) }
                    }
                }
            case .toggleAIEdit: Button(item.title) { actions.toggleAIEdit(row.id) }
            case .delete:
                Divider()
                Button(item.title, role: .destructive) { pendingDelete = row.id }
            }
        }
    }

    private func row(_ id: String) -> DictationRowState? {
        state.sections.lazy.flatMap(\.rows).first { $0.id == id }
    }

    /// Runs the keyboard map for a key pressed while the list has focus. Returns true when it acted.
    @discardableResult private func key(_ key: DictationsKeyCommand.Key) -> Bool {
        guard let command = DictationsKeyCommand.action(for: key, focus: .list) else { return false }
        let selected = state.selection.flatMap(row)
        switch command {
        case .selectNext, .selectPrevious:
            guard let next = state.neighbor(of: state.selection, offset: command == .selectNext ? 1 : -1) else {
                return false
            }
            actions.select(next)
        case .open:
            guard let selected else { return false }
            actions.open(selected.id)
        case .copy:
            guard let selected, selected.hasText else { return false }
            actions.copy(selected.id)
        case .playPause:
            guard let selected, let play = state.detail?.play, state.detail?.id == selected.id else { return false }
            if play.isPlaying { actions.pause() } else { actions.play(selected.id) }
        case .confirmDelete:
            guard let selected, selected.menu.contains(.delete) else { return false }
            pendingDelete = selected.id
        case .search:
            if let focusSearch { focusSearch() } else { searchFocused = true }
        }
        return true
    }

    /// The day header with its numeric date fields in Martian Mono (D10); the weekday and month names stay in the
    /// header's face.
    static func header(_ styled: AttributedString) -> AttributedString {
        var result = styled
        for run in styled.runs {
            guard let field = run.foundation.dateField, field != .weekday, field != .month else { continue }
            result[run.range].font = HaloFonts.font(HaloTokens.Typography.monoMeta)
        }
        return result
    }
}

/// An empty, locked, history-off or no-match state of the section with its one action: in the list column, or across
/// the whole section when there is no list (`DictationsEmptyKind.fillsSection`).
public struct DictationsEmptyStateView: View {
    private let kind: DictationsEmptyKind
    private let actions: DictationsActions

    public init(kind: DictationsEmptyKind, actions: DictationsActions) {
        self.kind = kind
        self.actions = actions
    }

    public var body: some View {
        EmptyStateView(
            title: kind.title ?? "",
            sentence: kind.sentence ?? "",
            actionTitle: kind.actionTitle,
            action: kind.action.map { action in { @MainActor in perform(action) } }
        )
    }

    private func perform(_ action: DictationsEmptyKind.Action) {
        switch action {
        case .openPrivacySettings: actions.openPrivacySettings()
        case .openDiagnostics: actions.openDiagnostics()
        case .clearSearch: actions.search("")
        }
    }
}

/// One 48 pt row: the preview, then time, app, duration and one marker. VoiceOver reads the computed label. On the
/// focused list's graphite selection (`backgroundProminence` increased) the words turn `onGraphite`, as the system's
/// own row text does, so they stay readable.
private struct DictationRowView: View {
    let row: DictationRowState

    private func ink(_ token: ColorToken) -> RowInk { RowInk(token: token) }

    var body: some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(row.preview)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(ink(row.hasText ? HaloTokens.Color.ink : HaloTokens.Color.ink3))
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Text(row.time)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .monospacedDigit()
                        .foregroundStyle(ink(HaloTokens.Color.ink3))
                    if let app = row.app { meta(app) }
                    if let duration = row.duration { meta(duration) }
                    if let marker = row.marker {
                        HStack(spacing: HaloTokens.Spacing.xxs) {
                            StatusGlyph(marker.status)
                            meta(marker.title)
                        }
                    } else if let fineness = row.compactFineness {
                        meta(fineness)
                    }
                }
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if row.transcribing { TranscribingMark(size: 16) }
        }
        .frame(minHeight: HaloTokens.Layout.listRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    private func meta(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(ink(HaloTokens.Color.ink2))
    }
}

/// A row's ink, resolved where it is drawn: `onGraphite` over the focused graphite selection, the token otherwise.
private struct RowInk: ShapeStyle {
    let token: ColorToken

    func resolve(in environment: EnvironmentValues) -> Color {
        (environment.backgroundProminence == .increased ? HaloTokens.Color.onGraphite : token).color
    }
}
