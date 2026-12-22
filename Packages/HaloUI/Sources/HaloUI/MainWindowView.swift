import SwiftUI

extension EnvironmentValues {
    /// The window's Lens, for an owner's section root that wants to honor it (design.md D3).
    @Entry public var libraryLens: Lens = .allTime
}

/// The main window (design.md D1 to D3): the registry-driven sidebar and one detail column holding a navigation
/// stack. The stack's root is the destination's collection at full width, and items push. The App owns the state
/// and passes a binding; store work goes through `actions`, and `ownerView` lets another change supply an item view
/// or a section root without HaloUI importing its types.
public struct MainWindowView: View {
    @Binding private var state: LibraryWindowState
    private let columnVisibility: Binding<NavigationSplitViewVisibility>?
    private let actions: LibraryActions
    private let sidebarAccessory: AnyView?
    private let sidebarFooterAccessory: AnyView?
    private let submitSearch: () -> Void
    private let trashPresentation: @MainActor (AnyView) -> AnyView
    private let ownerView: @MainActor (LibraryItemRef) -> AnyView?

    @State private var dictationViewport = DictationTimelineViewport()
    @State private var searchPresented = false
    @State private var localColumnVisibility: NavigationSplitViewVisibility = .automatic
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        state: Binding<LibraryWindowState>, actions: LibraryActions = .none,
        columnVisibility: Binding<NavigationSplitViewVisibility>? = nil,
        sidebarAccessory: AnyView? = nil, sidebarFooterAccessory: AnyView? = nil,
        submitSearch: @escaping () -> Void = {},
        trashPresentation: @escaping @MainActor (AnyView) -> AnyView = { $0 },
        ownerView: @escaping @MainActor (LibraryItemRef) -> AnyView? = { _ in nil }
    ) {
        _state = state
        self.columnVisibility = columnVisibility
        self.actions = actions
        self.sidebarAccessory = sidebarAccessory
        self.sidebarFooterAccessory = sidebarFooterAccessory
        self.submitSearch = submitSearch
        self.trashPresentation = trashPresentation
        self.ownerView = ownerView
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: columnVisibility ?? $localColumnVisibility) {
            LibrarySidebar(
                state: $state, actions: actions, accessory: sidebarAccessory, footerAccessory: sidebarFooterAccessory
            )
            .navigationSplitViewColumnWidth(
                min: HaloTokens.Layout.sidebarMin,
                ideal: HaloTokens.Layout.sidebarIdeal,
                max: HaloTokens.Layout.sidebarMax
            )
        } detail: {
            NavigationStack(path: stackPath) {
                LibraryDetailRoot(
                    state: $state, actions: actions, trashPresentation: trashPresentation, ownerView: ownerView,
                    searchPresented: searchPresented,
                    canOpen: canOpen
                )
                .environment(\.dictationTimelineViewport, dictationViewport)
                .navigationTitle(state.title)
                .navigationSubtitle(state.subtitle)
                .navigationDestination(for: LibraryRoute.self) { route in
                    itemView(route)
                }
            }
            // Ask owns its routes. Do not let its empty stack write back over a pushed library item.
            .id(ownsAsk)
            .overlay(alignment: .top) {
                overlay.animation(overlayAnimation, value: state.overlay)
            }
            .overlay(alignment: .bottom) {
                LibraryNoticeView(notice: state.notice, reduceMotion: reduceMotion) { action in
                    state.notice = nil
                    switch action {
                    case .showCalendar, .backToCalendar: state.select(.section(.calendar))
                    case nil: break
                    }
                }
            }
            .toolbar {
                // Record, or Stop Recording while a meeting is open, in Meetings and on its pages (DESIGN.md "Main
                // window"); on the stack, so a pushed meeting keeps it.
                if state.registry.shipped.contains(.meetings) && state.section == .meetings {
                    ToolbarItem(placement: .primaryAction) {
                        RecordMeetingButton(open: state.meetingOpen, hint: state.recordMeetingHint) {
                            actions.recordMeeting()
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                UndoNoticeHost(notice: $state.trashNotice, undo: actions.undoNotice)
            }
        }
        .searchable(text: searchText, isPresented: $searchPresented, placement: .toolbar, prompt: "Search")
        .searchFocused($searchFocused)
        .onSubmit(of: .search, submitSearch)
        .onChange(of: state.focusSearchRequest) {
            searchPresented = true
            searchFocused = true
        }
        .sheet(item: $state.sheet) { sheet in
            OrganizationSheet(sheet: sheet, state: state, actions: actions) { state.sheet = nil }
        }
        // Delete Now and Empty Trash use Halo's own sheet, not the system dialog: its destructive button measured
        // below 4.5:1 (#119, #177).
        .sheet(item: alert(destructive: true)) { alert in
            let copy = state.copy(for: alert)
            HaloDestructiveConfirmation(
                title: copy.title, message: copy.message, confirmTitle: copy.confirm,
                cancel: { state.alert = nil }, confirm: { confirm(alert) }, extra: actions.memories(alert))
        }
        .alert(
            undoable.wrappedValue.map { state.copy(for: $0).title } ?? "",
            isPresented: Binding(
                get: { undoable.wrappedValue != nil }, set: { if !$0 { undoable.wrappedValue = nil } }),
            presenting: undoable.wrappedValue
        ) { alert in
            Button(state.copy(for: alert).confirm) { confirm(alert) }
            Button("Cancel", role: .cancel) {}
        } message: { alert in
            if let message = state.copy(for: alert).message { Text(message) }
        }
        .task(id: state.path) {
            guard state.path.isEmpty else { return }
            await dictationViewport.restoreOnReturn(
                showingTimeline: state.destination == .section(.dictations) && state.mode == .timeline
                    && !state.isSearching)
        }
        .environment(\.libraryLens, state.effectiveLens)
        // The hosting controller makes this the window's minimum size (design.md R17).
        .frame(minWidth: HaloTokens.Layout.mainWindowWidthMin, minHeight: HaloTokens.Layout.mainWindowHeightMin)
    }

    private var searchText: Binding<String> {
        Binding(
            get: { state.lens.query },
            set: { text in
                guard state.lens.query != text else { return }
                if state.showsOwnedChat, !text.trimmingCharacters(in: .whitespaces).isEmpty { state.back() }
                state.lens.query = text
            })
    }

    /// Ask routes inside its owner so its first send can dock the existing composer instead of replacing it. The
    /// library's stack writes through `libraryStackPath`, which ignores a write once Ask owns the section.
    private var stackPath: Binding<[LibraryRoute]> {
        ownsAsk ? .constant([]) : $state.libraryStackPath
    }

    private var ownsAsk: Bool {
        state.destination == .section(.ask) && state.ownedSections.contains(.ask)
    }

    /// A dictation always has the built-in item view; any other kind opens only when its owner supplies one (D3).
    private func canOpen(_ route: LibraryRoute) -> Bool {
        guard case .item(let kind, let id) = route else { return false }
        if kind == .chat { return state.ownedSections.contains(.ask) && state.registry.shipped.contains(.ask) }
        return kind == .dictation || ownerView(.item(kind, id)) != nil
    }

    @ViewBuilder private func itemView(_ route: LibraryRoute) -> some View {
        switch route {
        case .item(let kind, let id):
            if let owned = ownerView(.item(kind, id)) {
                owned
            } else if kind == .dictation, let item = state.item(.dictation, id) {
                LibraryItemView(
                    item: item, text: state.texts[id], calendar: state.calendar,
                    copied: state.copied.contains(LibraryWindowState.rowID(.dictation, id))
                ) {
                    actions.copyDictations([id])
                }
            } else {
                Ground()
            }
        case .graphIdentity(let id):
            graphView(.graphIdentity(id))
        case .localGraph(let local):
            graphView(.localGraph(local))
        case .localGraphCitation(let citation):
            graphView(.localGraphCitation(citation))
        case .graphCitation(let evidenceID, let scope, let time):
            graphView(.graphCitation(evidenceID: evidenceID, scope: scope, time: time))
        case .askCitation(let replyID, let number):
            if let owned = ownerView(.askCitation(replyID: replyID, number: number)) { owned } else { Ground() }
        case .memory(let id):
            if let owned = ownerView(.memory(id)) { owned } else { Ground() }
        case .askChatList:
            // The Ask owner draws this route inside its own stack.
            Ground()
        }
    }

    /// These pages sit in their own native host, which a title does not cross, so the section names them here.
    private func graphView(_ ref: LibraryItemRef) -> some View {
        Group {
            if let owned = ownerView(ref) { owned } else { Ground() }
        }
        .navigationTitle(state.title)
        .navigationSubtitle("")
    }

    @ViewBuilder private var overlay: some View {
        if let mode = state.overlay {
            ZStack(alignment: .top) {
                // A click outside closes the overlay.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { state.overlay = nil }
                    .accessibilityHidden(true)
                CommandOverlay(
                    mode: mode, context: state.paletteContext,
                    catalog: OverlayCatalog(snapshot: state.snapshot, registry: state.registry)
                ) { effect in
                    handle(effect)
                }
                .padding(.top, HaloTokens.Layout.paletteTopInset)
                .padding(.horizontal, HaloTokens.Layout.contentInset)
            }
            .id(mode)
            // In: a 2 pt rise and a fade over `quick`; out: a fade. Reduce Motion: a 120 ms fade both ways (D10).
            .transition(
                reduceMotion
                    ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 2)), removal: .opacity))
        }
    }

    private var overlayAnimation: Animation {
        reduceMotion
            ? .linear(duration: HaloTokens.Motion.reduceMotionFade)
            : .easeOut(duration: HaloTokens.Motion.quick)
    }

    private func handle(_ effect: CommandOverlayState.Effect) {
        switch effect {
        case .none:
            return
        case .close:
            state.overlay = nil
        case .run(let target):
            if case .item(let kind, let id) = target, !canOpen(.item(kind, id)) {
                state.overlay = nil
                return
            }
            if let command = state.run(target) { actions.command(command) }
        }
    }

    /// The open confirmation whose change can be undone, which keeps the system alert.
    private var undoable: Binding<LibraryAlert?> { alert(destructive: false) }

    /// The open confirmation when its button is (or is not) destructive; nil otherwise.
    private func alert(destructive: Bool) -> Binding<LibraryAlert?> {
        Binding(
            get: { state.alert.flatMap { state.copy(for: $0).isDestructive == destructive ? $0 : nil } },
            set: { state.alert = $0 })
    }

    private func confirm(_ alert: LibraryAlert) {
        guard state.canConfirm(alert) else { return }
        state.alert = nil
        switch alert {
        case .deleteFolder(let id):
            if state.destination == .folder(id) { state.select(.section(.folders)) }
            actions.deleteFolder(id)
        case .deleteTag(let id):
            if let path = state.snapshot.tags.first(where: { $0.id == id })?.path, state.destination == .tag(path) {
                state.select(.section(.tags))
            }
            actions.deleteTag(id)
        case .deleteGraphIdentityNow(let rowID):
            state.selection.remove(rowID)
            actions.deleteNow(rowID)
        case .deleteNow(let id, let kind):
            let rowID = LibraryWindowState.rowID(kind, id)
            state.selection.remove(rowID)
            actions.deleteNow(rowID)
        case .emptyTrash:
            state.selection = []
            actions.emptyTrash()
        case .deleteChat(let id, _):
            actions.deleteChat(id)
        case .deleteImmediately(let rowIDs):
            state.selection.subtract(rowIDs)
            actions.deleteImmediately(rowIDs)
        }
    }
}

/// The stack's root: search results while a query is active (in every section), an owner's section root, Trash,
/// or the collection in its mode with the load, empty and filtered-empty states (D3, D9, D20).
private struct LibraryDetailRoot: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let trashPresentation: @MainActor (AnyView) -> AnyView
    let ownerView: @MainActor (LibraryItemRef) -> AnyView?
    let searchPresented: Bool
    let canOpen: (LibraryRoute) -> Bool

    @State private var skeletonDue = false

    var body: some View {
        let owned = ownedRoot
        content(owned: owned)
            // Command-F in Calendar or a list focuses the toolbar search. The root can still receive the key
            // while an item is pushed; leave it available for Find in Note (add-notes-editor) in that case.
            .onKeyPress(phases: .down) { press in
                guard state.path.isEmpty, press.modifiers == .command, press.characters == "f" else {
                    return .ignored
                }
                state.focusSearchRequest += 1
                return .handled
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if searchPresented && !state.isSearching && !state.searchHints.isEmpty && state.section != .memory {
                    SearchHintRow(hints: state.searchHints)
                }
            }
            .toolbar {
                // The section title leads the toolbar; the view-mode picker follows it with the trailing items, as
                // in Finder, Mail and Notes (owner 2026-12-13). It stays while searching, where it still chooses days or
                // kinds, so the search field never changes width under the pointer.
                if state.availableModes.count > 1 && hasCollection {
                    ToolbarItem(placement: .primaryAction) {
                        ViewModePicker(state: $state)
                    }
                }
                if state.registry.showsNoteActions && owned == nil && state.section != .trash
                    && state.mode == .list
                {
                    ToolbarItem(placement: .primaryAction) {
                        OrganizeMenu(state: $state)
                    }
                }
                if state.destination == .section(.trash) {
                    TrashToolbar(state: $state, actions: actions)
                }
            }
            .task(id: state.load) {
                skeletonDue = false
                guard state.load == .loading else { return }
                try? await Task.sleep(for: .seconds(state.skeletonDelay))
                if !Task.isCancelled { skeletonDue = true }
            }
    }

    /// Modes switch only a collection that is drawn: no picker over a load, an error or an empty library.
    private var hasCollection: Bool {
        switch state.body(elapsed: .infinity) {
        case .items, .filteredEmpty: true
        case .blank, .skeleton, .unavailable, .empty: false
        }
    }

    /// The owner's view for the section root, when it supplies one.
    private var ownedRoot: AnyView? {
        guard case .section(let section) = state.destination else { return nil }
        return ownerView(.section(section))
    }

    @ViewBuilder private func content(owned: AnyView?) -> some View {
        if let owned, state.section == .calendar {
            // Calendar draws its own period views, header and search list (add-calendar-views D2, D3).
            owned
        } else if let owned, state.section == .graph || state.section == .memory {
            // Memory searches its own sentences (add-agent-memory D7).
            owned
        } else if let owned, state.section == .inbox {
            owned.safeAreaInset(edge: .top, spacing: 0) { LensBar(state: $state) }
        } else if state.showsSearchResults {
            // Every section searches with the library's language and results, an owned one included (D9, D18). A
            // range or tags that narrow the results stay in view, with Clear, above them.
            Group {
                if let search = state.search {
                    SearchResultsView(
                        state: $state, results: search, actions: actions, canOpen: canOpen,
                        asTimeline: state.resultsAsTimeline)
                } else {
                    Ground()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if state.lens.showsClear { LensBar(state: $state) }
            }
        } else if state.isSearching && !state.showsOwnedChat {
            // A query over a library that could not be read: why, with Try Again (D20).
            collection
        } else if state.showsHomeOverview {
            // Home's Overview, before the collection: a Lens range left on the Timeline must not hide it, and it has
            // no Lens bar of its own (add-home-dashboard D3). The App supplies the live page; without an owner (a
            // test host, a snapshot of the state alone) the state's own value is drawn.
            if let overview = ownerView(.homeOverview) {
                overview
            } else {
                HomeOverviewView(state: $state, overview: state.homeOverview(), actions: actions)
            }
        } else if let owned, state.section == .ask || state.section == .actionItems {
            owned
        } else if let owned, state.mode == .timeline || !hasCollection {
            ownedTimeline(owned)
        } else if state.destination == .section(.trash) {
            trashPresentation(AnyView(TrashView(state: $state, actions: actions)))
        } else {
            collection
        }
    }

    /// An owner's root as the section's Timeline: the Lens bar above its rows, which it narrows to the Lens range
    /// (`libraryLens`), or the library's filtered-empty state when the range holds none. The owner's own empty,
    /// locked and history-off states draw without the Lens.
    @ViewBuilder private func ownedTimeline(_ owned: AnyView) -> some View {
        if case .filteredEmpty = state.body(elapsed: .infinity) {
            collection
        } else {
            owned
                .safeAreaInset(edge: .top, spacing: 0) {
                    if state.body(elapsed: .infinity) == .items { LensBar(state: $state) }
                }
        }
    }

    @ViewBuilder private var collection: some View {
        switch state.body(elapsed: skeletonDue ? .infinity : 0) {
        case .blank:
            Ground()
        case .skeleton:
            SkeletonRows()
        case .unavailable(let copy):
            LibraryUnavailableView(copy: copy, tryAgain: actions.tryAgain)
        case .empty(let copy):
            // With no action there is no title, so no button.
            EmptyStateView(
                title: copy.title, sentence: copy.sentence, actionTitle: copy.action?.title,
                actionHint: copy.action == .recordMeeting ? state.recordMeetingHint : nil
            ) {
                if let action = copy.action { perform(action) }
            }
        case .filteredEmpty(let filtered):
            EmptyStateView(
                title: filtered.title, sentence: filtered.sentence, actionTitle: filtered.actionTitle
            ) {
                clear(filtered.action)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                LensBar(state: $state)
            }
        case .items:
            switch state.mode {
            case .list: LibraryTableView(state: $state, rows: state.listRows, actions: actions, canOpen: canOpen)
            default: LibraryTimelineView(state: $state, actions: actions, canOpen: canOpen)
            }
        }
    }

    private func perform(_ action: EmptyStateCopy.Action) {
        switch action {
        case .dictationSettings: actions.openDictationSettings()
        case .tryAgain: actions.tryAgain()
        case .newNote:
            if case .folder(let id) = state.destination { actions.newNote(id) } else { actions.newNote(nil) }
        case .recordMeeting: actions.recordMeeting()
        }
    }

    private func clear(_ action: FilteredEmpty.Action) {
        switch action {
        case .showAllTime: state.lens.range = nil
        case .clearTags: state.lens.tagPaths = []
        case .showAllKinds: state.kinds.choose(.all, in: state.section)
        }
    }
}

/// The leading toolbar picker: the section's modes by name, as a segmented control, each with its Option-Command
/// chord in the help tag (D4).
private struct ViewModePicker: View {
    @Binding var state: LibraryWindowState

    var body: some View {
        Picker("View", selection: Binding(get: { state.mode }, set: { state.setMode($0) })) {
            ForEach(state.availableModes, id: \.self) { mode in
                Text(mode.title)
                    .help("View as \(mode.title) (\(LibraryShortcuts.viewMode(mode).display))")
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// The empty, focused search field's hints: operators that can match a visible kind (D9). They wrap, never cut.
private struct SearchHintRow: View {
    let hints: [String]

    var body: some View {
        FlowRow(spacing: HaloTokens.Spacing.md) {
            Text("Try")
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            ForEach(hints, id: \.self) { hint in
                Text(hint)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HaloTokens.Color.ground.color)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Search operators: " + hints.joined(separator: ", "))
    }
}

/// The ground alone, under the safe areas: the first 300 ms of a load and a query waiting for its first answer.
struct Ground: View {
    var body: some View {
        HaloTokens.Color.ground.color
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

#Preview("Light") {
    @Previewable @State var state = LibraryWindowState()
    let _ = try? HaloFonts.registerBundledFonts()
    MainWindowView(state: $state)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    @Previewable @State var state = LibraryWindowState()
    let _ = try? HaloFonts.registerBundledFonts()
    MainWindowView(state: $state)
        .preferredColorScheme(.dark)
}

/// The Meetings toolbar's Record, or Stop Recording while a meeting records or is paused. Ink, never gold: the bar's
/// dot is what says Halo is listening.
private struct RecordMeetingButton: View {
    let open: Bool
    let hint: String?
    let action: @MainActor () -> Void

    var body: some View {
        let title = open ? "Stop Recording" : "Record"
        Button(action: action) {
            Label(title, systemImage: open ? "stop.circle" : "record.circle")
        }
        .help(hint.map { "\(title) (\($0))" } ?? title)
        .accessibilityLabel(open ? "Stop recording meeting" : "Record a meeting")
    }
}
