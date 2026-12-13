import SwiftUI

/// The Dictations section root (add-dictation-history D10, add-library-views D18): the library ledger's day headers
/// and rows in a `List` with the system's selection, `ground` under the sidebar and the toolbar, the row menu, and the
/// keyboard map from `DictationsKeyCommand`; Return and a click open the detail. Empty, locked and history-off
/// states replace the rows; loading shows skeleton rows only after 300 ms. Gold appears only in a transcribing row's
/// Writing motion. Search and the Lens are the library's: the window's toolbar field supplies the query, ⌘F calls
/// `focusSearch`, and the rows are narrowed to the window's Lens range (`libraryLens`).
public struct DictationListView: View {
    private let allRows: DictationsViewState
    private let actions: DictationsActions
    private let focusSearch: @MainActor () -> Void

    @Environment(\.libraryLens) private var lens
    @State private var pendingDelete: String?
    @State private var showSkeleton = false
    @Environment(\.dictationTimelineViewport) private var viewport

    /// The rows inside the Lens range.
    private var state: DictationsViewState { allRows.within(lens.range) }

    /// `deleting` opens the Delete confirmation for that dictation; the snapshot fixtures use it.
    public init(
        state: DictationsViewState, actions: DictationsActions, focusSearch: @escaping @MainActor () -> Void,
        deleting: String? = nil
    ) {
        allRows = state
        self.actions = actions
        self.focusSearch = focusSearch
        _pendingDelete = State(initialValue: deleting)
    }

    public var body: some View {
        content
            // Halo's own sheet, not the system dialog: its destructive button measured below 4.5:1 (#119, #177).
            .sheet(isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
                HaloDestructiveConfirmation(
                    title: DictationsCopy.deleteTitle, message: DictationsCopy.deleteMessage,
                    confirmTitle: DictationsCopy.deleteButton,
                    cancel: { pendingDelete = nil },
                    confirm: {
                        if let id = pendingDelete { actions.delete(id) }
                        pendingDelete = nil
                    })
            }
    }

    @ViewBuilder private var content: some View {
        switch state.emptyKind {
        case .none, .historyOffWithRecovered:
            list
        case .loading:
            skeleton
        case .empty, .historyOff, .libraryLocked, .libraryOutOfSpace, .unavailable:
            DictationsEmptyStateView(kind: state.emptyKind, actions: actions)
        }
    }

    /// The library's ledger (add-library-views D5): day headers as plain rows and `TimelineRowView` rows, so
    /// Dictations, Home and the search results read as one list.
    private var list: some View {
        let state = self.state
        return List(selection: Binding(get: { state.selection }, set: { actions.select($0) })) {
            if state.emptyKind == .historyOffWithRecovered {
                banner
                    .listRowInsets(LedgerInsets.row)
                    .listRowSeparator(.hidden)
            }
            ForEach(state.sections) { section in
                let positions = section.fieldGroupPositions
                DayHeaderRow(header: section.header, date: section.date)
                ForEach(section.rows.enumerated(), id: \.element.id) { index, row in
                    let position = positions[index]
                    let open: @MainActor () -> Void = {
                        viewport?.open(row.id)
                        actions.select(row.id)
                        actions.open(row.id)
                    }
                    TimelineRowView(
                        time: row.time, title: AttributedString(row.preview), caption: row.app.map { .text($0) },
                        ledger: row.ledger, copied: state.copiedIDs.contains(row.id) || state.copiedID == row.id,
                        label: position?.accessibilityLabel(for: row) ?? row.accessibilityLabel,
                        titleInk: row.hasText ? HaloTokens.Color.ink : HaloTokens.Color.ink3,
                        transcribing: row.transcribing,
                        copy: copyAction(row),
                        open: open
                    )
                    .overlay(alignment: .leading) {
                        if let position {
                            Rectangle()
                                .fill(RowInk(token: HaloTokens.Color.rule))
                                .frame(width: 1)
                                .padding(.top, position.ordinal == 1 ? HaloTokens.Spacing.sm : 0)
                                .padding(.bottom, position.ordinal == position.count ? HaloTokens.Spacing.sm : 0)
                                .offset(
                                    x: HaloTokens.Layout.contentInset + HaloTokens.Layout.transcriptTimestampGutter
                                        + HaloTokens.Spacing.xs
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .ledgerRow(selected: state.selection == row.id, open: open)
                    .tag(row.id)
                }
            }
        }
        .libraryListChrome()
        .background {
            if let viewport { DictationViewportProbe(viewport: viewport, selection: state.selection) }
        }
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

    /// Copy for a row with text; an untranscribed row has nothing to copy.
    private func copyAction(_ row: DictationRowState) -> (@MainActor () -> Void)? {
        guard row.hasText else { return nil }
        let copy = actions.copy
        let id = row.id
        return { copy(id) }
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
            case .correct:
                Button(item.title) { actions.requestCorrect(row.id) }
                    .keyboardShortcut("e", modifiers: .command)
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
            focusSearch()
        }
        return true
    }

}

/// An empty, locked or history-off state of the section with its one action: in the list column, or across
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
        case .openDictationSettings: actions.openDictationSettings()
        case .tryAgain: actions.tryAgain()
        }
    }
}

/// A row's ink, resolved where it is drawn: `onGraphite` over the focused graphite selection (`ledgerRow`), the token
/// otherwise, including on the unfocused selection token. The library's rows use it too, so every list reads the same
/// on the selection.
struct RowInk: ShapeStyle {
    let token: ColorToken

    func resolve(in environment: EnvironmentValues) -> Color {
        (environment.ledgerOnGraphite ? HaloTokens.Color.onGraphite : token).color
    }
}
