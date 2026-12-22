import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// The main window's owner seam (design.md D3, D18): another change returns its view for an item or a section root
/// here, so HaloUI never imports its types. Nil keeps the built-in view. `add-dictation-history` owns the Dictations
/// section root (its list) and the dictation item view (its detail), pushed onto the window's navigation stack.
/// `add-meeting-capture` owns the meeting item view (its page, D16) once the library opens meetings; the Meetings
/// section root is the library's own list.
enum LibraryOwnerViews {
    /// A window with no library (a test host's own launch) has no section that reads one through its owner.
    nonisolated static let liveRegistry = LibrarySectionRegistry(
        shipped: LibrarySectionRegistry.shipping.shipped.subtracting([.ask, .memory, .people, .graph, .inbox, .sources])
    )

    /// The sections whose root an owner supplies, for `LibraryWindowState.ownedSections`: Dictations
    /// (add-dictation-history), Calendar (add-calendar-views D2) and Action items (add-meeting-notes).
    static let sections: Set<LibrarySection> = [.dictations, .calendar, .actionItems]

    /// The live owners. Missing owners (a test host, a snapshot run) leave their references to the built-in view.
    /// A note opens once `notes` has a context (the library opened, add-notes-editor D18).
    static func make(
        library: LibraryWindowModel, dictations: DictationsModel?, calendar: CalendarSection? = nil,
        ask: AskSession? = nil, memory: (@MainActor () -> MemoryModel?)? = nil,
        notes: @escaping @MainActor () -> NoteViewContext? = { nil },
        sources: (@MainActor () -> AnyView?)? = nil, graphStore: LocalStore? = nil,
        graphAdmission: GraphCanvasAdmission? = nil, graphWarmUp: GraphWarmUp? = nil,
        calendarSource: (@MainActor () -> GraphCalendarSourceAccess?)? = nil,
        contactsSource: (@MainActor () -> VaultContactsReadAccess?)? = nil
    ) -> @MainActor (LibraryItemRef) -> AnyView? {
        let graphReads: @Sendable () async throws -> Void = graphAdmission?.layoutWait ?? { @Sendable in }
        let graph =
            library.state.ownedSections.contains(.graph)
            ? graphStore.map { GraphStore(store: $0, wait: graphReads) } : nil
        let graphSettings = GraphWindowSettings()
        if let graph { graphWarmUp?.attach(reader: graph, settings: graphSettings) }
        let actions: DictationsActions? = dictations.map { Self.actions(library: library, dictations: $0) }
        let focusSearch: @MainActor () -> Void = { [weak library] in
            guard let library, library.state.destination == .section(.dictations), library.state.path.isEmpty else {
                return
            }
            library.perform(.search)
        }
        let graphInspector: (GraphFocus, GraphTimeFilter?) -> AnyView? = { [weak library] focus, time in
            guard let graphStore, let graph, let library else { return nil }
            return AnyView(
                GraphProtectedPresentation(fence: graphStore.graphPresentationFence) {
                    AnyView(
                        GraphLocalInspector(
                            library: library, store: graphStore, reader: graph, settings: graphSettings,
                            focus: focus, time: time, admission: graphAdmission))
                }
                .id(focus))
        }
        return { [weak library] ref in
            switch ref {
            case .askCitation(let replyID, let number):
                guard let ask, let library else { return nil }
                return AnyView(
                    AskCitedSourceRoot(session: ask, replyID: replyID, number: number) { id, segment in
                        if let context = library.meetingPages {
                            MeetingItemRoot(id: id, context: context, library: library, citedSegmentID: segment)
                                .id(segment)
                        }
                    })
            case .section(.graph):
                guard let graphStore, let graph, let library else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphSectionRoot(
                        library: library, store: graphStore, reader: graph, settings: graphSettings,
                        admission: graphAdmission, calendarSource: calendarSource)
                }
            case .localGraph(let local):
                guard let graphStore, let graph, let library else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphSectionRoot(
                        library: library, store: graphStore, reader: graph, settings: graphSettings,
                        admission: graphAdmission, local: local, calendarSource: calendarSource)
                }
            case .section(.inbox):
                guard let graphStore, let library, library.state.ownedSections.contains(.inbox) else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphInboxView(store: graphStore, library: library, admission: graphAdmission)
                }
            case .section(.people):
                guard let graphStore, let library, library.state.ownedSections.contains(.people) else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphOwnerDirectoryRoot(
                        store: graphStore, library: library, admission: graphAdmission, contactsSource: contactsSource)
                }
            case .graphIdentity(let id):
                guard let graphStore, let library, library.state.ownedSections.contains(.people) else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphOwnerIdentityView(id: id, store: graphStore, library: library, settings: graphSettings) {
                        kind, time in
                        graphInspector(kind == .person ? .person(id) : .company(id), time)
                    }
                }
            case .graphCitation(let evidenceID, let scope, let time):
                guard let graphStore, let library,
                    !library.state.ownedSections.isDisjoint(with: [.people, .graph])
                else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphCitedSourceRoot(store: graphStore, evidenceID: evidenceID, scope: scope, time: time)
                }
            case .localGraphCitation(let citation):
                guard let graphStore, let graph, let library else { return nil }
                return protected(graphStore, ref: ref, admission: graphAdmission) {
                    GraphCitedSourceRoot(
                        store: graphStore, evidenceID: citation.evidenceID, scope: citation.scope, time: citation.time,
                        local: .init(
                            citation: citation, library: library, reader: graph, settings: graphSettings,
                            admission: graphAdmission))
                }
            case .section(.sources):
                return sources?()
            case .section(.ask):
                guard let ask, let library else { return nil }
                return AnyView(AskOwnerView(session: ask, library: library, dictations: dictations))
            case .section(.memory):
                return memory?().map { AnyView(MemorySectionRoot(model: $0)) }
            case .memory(let id):
                return memory?().map { AnyView(MemoryItemRoot(model: $0, id: id).id(id)) }
            case .section(.dictations):
                guard let dictations, let actions else { return nil }
                return AnyView(DictationsSectionRoot(model: dictations, actions: actions, focusSearch: focusSearch))
            case .item(.dictation, let id):
                guard let dictations, let actions else { return nil }
                return AnyView(DictationItemRoot(model: dictations, id: id, actions: actions))
            case .section(.calendar):
                // The section draws without the library; its search reads the Lens while the library lives.
                guard let calendar else { return nil }
                return AnyView(
                    CalendarSectionView(
                        section: calendar,
                        query: Binding(
                            get: { library?.state.lens.query ?? "" }, set: { library?.state.lens.query = $0 })))
            case .item(.meeting, let id):
                // Read at each call: the context arrives when the library opens, after the window may exist.
                guard let library, let context = library.meetingPages else { return nil }
                return AnyView(
                    MeetingItemRoot(id: id, context: context, library: library) {
                        graphInspector(.meeting(id), nil)
                    }
                    .id(id))
            case .section(.actionItems):
                guard let library, let summaries = library.meetingPages?.summaries,
                    let store = library.meetingPages?.store as? LocalStore
                else { return nil }
                return AnyView(ActionItemsRoot(library: library, store: store, editor: summaries.editor))
            case .item(.note, let id):
                guard let context = notes() else { return nil }
                return AnyView(
                    NoteItemView(host: context.makeHost(noteID: id)) { time in graphInspector(.note(id), time) }
                        .id(id))
            default:
                return nil
            }
        }
    }

    static func protected<Content: View>(
        _ store: LocalStore, ref: LibraryItemRef, admission: GraphCanvasAdmission?,
        @ViewBuilder content: @escaping () -> Content
    ) -> AnyView {
        AnyView(
            GraphProtectedPresentation(fence: store.graphPresentationFence) {
                AnyView(content().environment(\.graphAdmission, admission))
            }
            // The host starts below the toolbar, so the ground under the toolbar and the sidebar is drawn here.
            .background { ColumnGround() }
            .id(ref))
    }

    /// Fixed owners for snapshot entries and tests: `state` drawn with no-op actions, never a store.
    /// `meeting` is the page drawn for any meeting item.
    static func fixed(
        _ state: DictationsViewState, actions: DictationsActions = DictationsActions(),
        meeting: MeetingViewState? = nil, dialog: MeetingViewDialog? = nil, summary: MeetingSummaryViewState? = nil,
        tab: MeetingTab? = nil, cited: String? = nil, actionItems: ActionItemsViewState? = nil,
        playback: MeetingPlaybackController? = nil, showsChapters: Bool = false
    ) -> @MainActor (LibraryItemRef) -> AnyView? {
        { ref in
            switch ref {
            case .section(.dictations):
                AnyView(
                    DictationListView(state: state, actions: actions, focusSearch: {}))
            case .item(.dictation, let id):
                AnyView(DictationDetailColumn(detail: state.detail?.id == id ? state.detail : nil, actions: actions))
            case .item(.meeting, _):
                meeting.map {
                    AnyView(
                        MeetingItemColumn(
                            state: $0, actions: MeetingViewActions(), playback: playback, dialog: dialog,
                            citedSegmentID: cited, summary: summary, tab: tab, showsChapters: showsChapters,
                            chapterRoom: playback != nil))
                }
            case .section(.actionItems):
                actionItems.map {
                    AnyView(ActionItemsView(state: $0, showsDone: true, perform: { _ in }, open: { _, _ in }))
                }
            default:
                nil
            }
        }
    }

    /// Correct… for `id` from a menu (add-personalization D11): pushes its detail unless it shows, and asks the
    /// detail for the sheet.
    static func requestCorrect(_ id: String, library: LibraryWindowModel, dictations: DictationsModel) {
        guard dictations.canCorrect(id: id) else { return }
        if library.state.path.last != .item(.dictation, id) { library.state.open(.item(.dictation, id)) }
        dictations.requestCorrect(id: id)
    }

    /// The dictation Edit › Correct Dictation… acts on: the shown detail's, or the list's selection in Dictations;
    /// nil when there is none or it has no text to correct.
    static func correctableDictation(library: LibraryWindowModel, dictations: DictationsModel?) -> String? {
        guard let dictations, library.state.overlay == nil else { return nil }
        let id: String? =
            if case .item(.dictation, let item)? = library.state.path.last {
                item
            } else if library.state.path.isEmpty, library.state.destination == .section(.dictations) {
                dictations.selection
            } else {
                nil
            }
        return id.flatMap { dictations.canCorrect(id: $0) ? $0 : nil }
    }

    /// The dictation the Controls menu plays (add-transcript-player D13): the shown detail's, or the one selected in
    /// Dictations; nil elsewhere and when its audio is gone. The List, the Calendar and search results select in the
    /// library's state, history's own list in its model.
    static func playableDictation(library: LibraryWindowModel, dictations: DictationsModel?) -> String? {
        guard let dictations, library.state.overlay == nil else { return nil }
        let state = library.state
        let id: String? =
            if case .item(.dictation, let item)? = state.path.last {
                item
            } else if !state.path.isEmpty || state.destination != .section(.dictations) {
                nil
            } else if state.mode == .timeline, !state.showsSearchResults {
                dictations.selection
            } else if case .item(.dictation, let item)? = state.orderedSelection.first, state.selection.count == 1 {
                item
            } else {
                nil
            }
        return id.flatMap { dictations.canPlay(id: $0) ? $0 : nil }
    }

    /// The model's actions, with Open pushing the detail and a successful Move to Trash popping that dictation's
    /// detail.
    private static func actions(library: LibraryWindowModel, dictations: DictationsModel) -> DictationsActions {
        var actions = dictations.actions
        if MemoryOffer.isEnabled {
            actions.remember = { [weak library] id, words in
                library?.host.remember(MemoryRequest(words, in: MemoryItem(.dictation, id: id)))
            }
        }
        actions.open = { [weak library] id in
            guard let library, library.state.path.isEmpty else { return }
            library.state.open(.item(.dictation, id))
        }
        actions.requestCorrect = { [weak library, weak dictations] id in
            guard let library, let dictations else { return }
            requestCorrect(id, library: library, dictations: dictations)
        }
        actions.delete = { [weak library, weak dictations] id in
            Task {
                guard let dictations else { return }
                await dictations.delete(id: id)
                guard !dictations.summaries.contains(where: { $0.id == id }) else { return }
                library?.state.path.removeAll { $0 == .item(.dictation, id) }
            }
        }
        // Delete Immediately… asks in the window, which erases it and pops its detail (add-trash-everywhere D5).
        actions.deleteImmediately = { [weak library] id in
            library?.state.alert = .deleteImmediately(rowIDs: [LibraryWindowState.rowID(.dictation, id)])
        }
        return actions
    }
}

/// The Dictations section root over the live model. The window's toolbar field searches the library, and its
/// results replace this root while a query is active (D3, D9); ⌘F in the list focuses that field.
private struct DictationsSectionRoot: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverRunning
    let model: DictationsModel
    let actions: DictationsActions
    let focusSearch: @MainActor () -> Void

    var body: some View {
        DictationListView(
            state: model.state(voiceOverRunning: voiceOverRunning), actions: actions, focusSearch: focusSearch)
    }
}

/// One dictation's detail, pushed over the list. It selects its dictation in the model, so the list keeps the
/// selection on Back.
private struct DictationItemRoot: View {
    let model: DictationsModel
    let id: String
    let actions: DictationsActions

    var body: some View {
        let detail = model.state.detail
        DictationDetailColumn(detail: detail?.id == id ? detail : nil, actions: actions)
            .task(id: id) { await model.select(id: id) }
    }
}

/// The detail, or the ground in its own scroll view while it loads (fix-main-window-chrome D3).
struct DictationDetailColumn: View {
    let detail: DictationDetailState?
    var actions = DictationsActions()

    var body: some View {
        Group {
            if let detail {
                DictationDetailView(state: detail, actions: actions)
                    .ignoresSafeArea()
            } else {
                DictationNoSelectionView()
            }
        }
        .navigationTitle(ItemKind.dictation.title)
    }
}

/// One meeting's page, pushed over the Meetings list (add-meeting-capture D16). It reads the meeting while shown,
/// puts renames on the window's undo stack, and leaves the stack when the meeting moves to Trash.
private struct MeetingItemRoot: View {
    let library: LibraryWindowModel
    let citedSegmentID: String?
    let graphInspector: (() -> AnyView?)?
    @State private var model: MeetingPageModel
    @State private var showingGraph = false
    /// The moment Action items opened this meeting at: shown in the transcript, and played once the audio is ready.
    @State private var opened: MeetingSummaryAnchor?
    @State private var plays: Bool
    @Environment(\.undoManager) private var undoManager

    init(
        id: String, context: MeetingPageContext, library: LibraryWindowModel, citedSegmentID: String? = nil,
        graphInspector: (() -> AnyView?)? = nil
    ) {
        self.library = library
        self.graphInspector = graphInspector
        self.citedSegmentID = citedSegmentID
        _model = State(initialValue: MeetingPageModel(id: id, context: context))
        let anchor = library.meetingCitation.flatMap { $0.meetingID == id ? $0.anchor : nil }
        _opened = State(initialValue: anchor)
        _plays = State(initialValue: anchor != nil)
    }

    /// Remember… on a line once the transcript is final, so the line it names stays.
    private var actions: MeetingViewActions {
        var actions = model.actions
        actions.memoriesOfLine = { [library, id = model.id] in library.memories(goingWithLine: $0, ofMeeting: id) }
        guard MemoryOffer.isEnabled, model.input?.phase == .done else { return actions }
        actions.remember = { [library, id = model.id] segment, words in
            library.host.remember(MemoryRequest(words, in: MemoryItem(.meeting, id: id, blockID: segment)))
        }
        return actions
    }

    var body: some View {
        Group {
            if let state = model.state {
                let panel = model.input?.phase == .done ? graphInspector?() : nil
                MeetingItemColumn(
                    state: state, actions: actions, playback: model.playback,
                    citedSegmentID: opened?.segmentIDs.first ?? citedSegmentID, summary: model.summary,
                    chapterRoom: MeetingChapterMapping.canShowChapters(model.input, hasPlayer: model.playback != nil)
                )
                .toolbar {
                    if panel != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Graph", systemImage: "sidebar.trailing") { showingGraph.toggle() }
                                .help("Show the meeting’s Graph inspector")
                        }
                    }
                }
                .inspector(isPresented: $showingGraph) {
                    panel
                        .inspectorColumnWidth(
                            min: HaloTokens.Layout.inspectorMin, ideal: HaloTokens.Layout.inspectorIdeal,
                            max: HaloTokens.Layout.inspectorMax)
                }
            } else {
                // Before the first read: the page's ground in its own scroll view, so the column never shows a band.
                ScrollView { Color.clear }
                    .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
                    .accessibilityHidden(true)
            }
        }
        .onAppear {
            model.undoManager = undoManager
            model.connectDeletion(to: library)
            model.start()
            library.meetingCitation = nil
        }
        .onDisappear { model.stop() }
        .task(id: model.playback?.refreshRevision) {
            guard let revision = model.playback?.refreshRevision, revision != 0 else { return }
            await model.refresh()
        }
        .task(id: model.playback?.ready) {
            guard plays, let opened, model.playback?.ready == true else { return }
            plays = false
            model.play(from: opened)
        }
        .task(id: model.waitsForMemory) {
            while model.waitsForMemory, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await model.refresh()
            }
        }
        .alert(
            model.redactFailure?.title ?? "",
            isPresented: Binding(get: { model.redactFailure != nil }, set: { if !$0 { model.redactFailure = nil } }),
            presenting: model.redactFailure
        ) { _ in
            Button("OK") {}
        } message: {
            Text($0.message)
        }
    }
}

/// Action items over the live store: what people took on in every meeting, each opening its meeting at the moment it
/// was said (add-meeting-notes).
private struct ActionItemsRoot: View {
    let library: LibraryWindowModel
    let store: LocalStore
    let editor: MeetingSummaryEditor
    @State private var items: [ActionItemRecord]?

    var body: some View {
        Group {
            if let items {
                ActionItemsView(
                    state: ActionItemsViewState(rows: items.map(Self.row)),
                    perform: { action in Task { await editor.apply(action) } },
                    open: { [weak library] meeting, anchor in
                        library?.meetingCitation = anchor.map { (meeting, $0) }
                        library?.state.open(.item(.meeting, meeting))
                    })
            } else {
                ScrollView { Color.clear }
                    .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            }
        }
        .task {
            do {
                for try await next in try await store.observeActionItems() {
                    items = next
                    let open = next.count { $0.line.status != .done }
                    library.state.ownerSubtitles[.actionItems] = open == 0 ? "" : "\(open) to do"
                }
            } catch {
                items = []
            }
        }
    }

    static func row(_ record: ActionItemRecord) -> ActionItemsViewState.Row {
        let day = record.meetingDate.formatted(.dateTime.month(.abbreviated).day())
        return .init(
            action: MeetingSummaryMapping.action(
                record.line,
                speakers: .init(
                    speakers: record.speakers.map(MeetingPageModel.speaker), callLabel: record.othersLabel,
                    inPerson: record.inPerson)),
            meetingID: record.meetingID,
            meeting: "\(record.meetingTitle ?? MeetingViewState.defaultTitle) \u{00B7} \(day)")
    }
}

/// The meeting page as an item column: its own scroll view, with the ground under the sidebar and the toolbar.
struct MeetingItemColumn: View {
    let state: MeetingViewState
    let actions: MeetingViewActions
    var playback: MeetingPlaybackController? = nil
    var dialog: MeetingViewDialog? = nil
    var citedSegmentID: String? = nil
    var summary: MeetingSummaryViewState? = nil
    var tab: MeetingTab? = nil
    /// Opens the Chapters list at once, for the snapshot fixtures.
    var showsChapters = false
    /// Whether the page has the chapter strip's room; `MeetingView` takes it when the page opens with it, or when it
    /// turns true while the page is open (the final pass finished), and keeps it.
    var chapterRoom = false

    var body: some View {
        let owned = playback.flatMap { $0.meetingID == state.id ? $0 : nil }
        MeetingView(
            state: state, actions: actions, dialog: dialog, citedSegmentID: citedSegmentID, summary: summary, tab: tab,
            replay: owned?.reader,
            chapters: owned.map {
                MeetingChapterStrip(hasChapters: !$0.shownChapters.isEmpty, current: $0.currentChapter)
            },
            chapterRoom: chapterRoom
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let playback, playback.meetingID != nil {
                MeetingReplayBar(playback: playback, showsChapters: showsChapters)
            }
        }
    }
}
