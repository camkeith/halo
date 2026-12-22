import HaloCore
import SwiftUI

/// What the meeting page does. The App routes each closure to the meeting coordinator and the store.
public struct MeetingViewActions: Sendable {
    public var rename: @MainActor @Sendable (String) -> Void
    public var setLanguage: @MainActor @Sendable (String) -> Void
    public var setInPerson: @MainActor @Sendable (Bool) -> Void
    public var pause: @MainActor @Sendable () -> Void
    public var resume: @MainActor @Sendable () -> Void
    public var stop: @MainActor @Sendable () -> Void
    public var perform: @MainActor @Sendable (MeetingNoteAction) -> Void
    /// The new call audio label; empty goes back to "Others".
    public var renameCallAudio: @MainActor @Sendable (String) -> Void
    public var delete: @MainActor @Sendable () -> Void
    /// A line's id and words, for Memory (add-agent-memory D4). Nil hides Remember….
    public var remember: (@MainActor @Sendable (String, String) -> Void)?
    /// The memories that redacting a line would take. Nil while Memory is not offered.
    public var memoriesOfLine: (@MainActor @Sendable (_ segmentID: String) -> DeletionExtra?)?
    /// Erase what one transcript row says, with its audio and everything written from this meeting.
    public var redact: @MainActor @Sendable (_ segmentID: String) -> Void
    public var summary: @MainActor @Sendable (MeetingSummaryAction) -> Void
    /// The Speakers sheet's Save: the changed names by speaker id, nil clearing one (add-meeting-speakers).
    public var nameSpeakers: @MainActor @Sendable ([String: String?]) -> Void
    /// Marks the meeting as one whose voices may be compared and writes its final transcript again.
    public var tellSpeakersApart: @MainActor @Sendable () -> Void
    public var downloadSpeakerModel: @MainActor @Sendable () -> Void
    /// Remove on a marked moment, by its id (add-notch-meetings D14).
    public var removeMark: @MainActor @Sendable (String) -> Void
    /// Called as the lazy stack builds a row (the long-meeting test counts them).
    public var rowAppeared: (@MainActor @Sendable (String) -> Void)?

    public init(
        rename: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setLanguage: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        setInPerson: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        pause: @escaping @MainActor @Sendable () -> Void = {},
        resume: @escaping @MainActor @Sendable () -> Void = {},
        stop: @escaping @MainActor @Sendable () -> Void = {},
        perform: @escaping @MainActor @Sendable (MeetingNoteAction) -> Void = { _ in },
        renameCallAudio: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        delete: @escaping @MainActor @Sendable () -> Void = {},
        redact: @escaping @MainActor @Sendable (_ segmentID: String) -> Void = { _ in },
        summary: @escaping @MainActor @Sendable (MeetingSummaryAction) -> Void = { _ in },
        nameSpeakers: @escaping @MainActor @Sendable ([String: String?]) -> Void = { _ in },
        tellSpeakersApart: @escaping @MainActor @Sendable () -> Void = {},
        downloadSpeakerModel: @escaping @MainActor @Sendable () -> Void = {},
        removeMark: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        rowAppeared: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.rename = rename
        self.setLanguage = setLanguage
        self.setInPerson = setInPerson
        self.pause = pause
        self.resume = resume
        self.stop = stop
        self.perform = perform
        self.renameCallAudio = renameCallAudio
        self.delete = delete
        self.redact = redact
        self.summary = summary
        self.nameSpeakers = nameSpeakers
        self.tellSpeakersApart = tellSpeakersApart
        self.downloadSpeakerModel = downloadSpeakerModel
        self.removeMark = removeMark
        self.rowAppeared = rowAppeared
    }
}

/// A dialog the page opens from its toolbar menu; fixtures pass one so the snapshot shows it.
public enum MeetingViewDialog: Sendable, Equatable {
    case renameCallAudio
    case delete
    case redact(segmentID: String)
    /// The Speakers sheet, with the focus in one speaker's row; fixtures pass `typed` to show that row's field after
    /// Save refused it.
    case speakers(focus: String?, typed: String? = nil)
    /// Redo Final Transcript's or Retry's question once a speaker has a name (`MeetingViewState.redoAsks`).
    case redo(MeetingNoteAction)
}

/// What a finished meeting's page shows under its header.
public enum MeetingTab: String, Sendable, CaseIterable {
    case summary, transcript

    var title: String {
        switch self {
        case .summary: "Summary"
        case .transcript: "Transcript"
        }
    }
}

/// The meeting page (add-meeting-capture D16, DESIGN.md Transcript): the header, the notes, the transcript as rows in
/// a `LazyVStack` inside the page's own scroll view, the live edge while recording, and the final pass's status and
/// hallmark. `ground` runs under the toolbar; the content stays inside the safe area with 24 pt or more at the sides.
/// The toolbar's menu holds Rename Call Audio…, Redo Final Transcript and Delete Meeting….
/// What the title strip above a meeting's transcript shows (add-meeting-replay D8).
public struct MeetingChapterStrip: Equatable, Sendable {
    /// The meeting has chapters on its timeline: the strip lies over its room (see `MeetingView`).
    public var hasChapters: Bool
    /// The chapter that plays or is paused part way; nil before Play and after the end, and then the strip is empty.
    public var current: MeetingChapter?

    public init(hasChapters: Bool, current: MeetingChapter?) {
        self.hasChapters = hasChapters
        self.current = current
    }
}

/// One line on opaque `ground` under the toolbar, aligned with the reading column, as the Timeline's pinned day header
/// is. A model's title is New York, the first words said are SF Pro. It crossfades over `quick`, at once under Reduce
/// Motion; VoiceOver reads it as a heading and does not announce each change.
struct MeetingChapterTitleStrip: View {
    static let height: CGFloat = 34
    let chapter: MeetingChapter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            if let chapter {
                Text(chapter.title)
                    .haloTextStyle(
                        chapter.source == .firstWords
                            ? HaloTokens.Typography.readingHuman : HaloTokens.Typography.readingMachine
                    )
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                    .id(chapter.id)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, HaloTokens.Spacing.xl3)
        .frame(maxWidth: HaloTokens.Layout.readingMeasure + 2 * HaloTokens.Spacing.xl3, alignment: .leading)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .background(HaloTokens.Color.ground.color)
        .animation(reduceMotion ? nil : .easeInOut(duration: HaloTokens.Motion.quick), value: chapter?.id)
        .accessibilityElement(children: .contain)
    }
}

public struct MeetingView: View {
    private typealias S = MeetingViewState

    private let state: MeetingViewState
    private let actions: MeetingViewActions
    private let citedSegmentID: String?
    /// Nil until the meeting ended: then the page is the live transcript with no tabs.
    private let summary: MeetingSummaryViewState?
    /// Lets the transcript follow playback; nil for a live meeting.
    private let replay: MeetingReplayReader?
    /// The current chapter's title above the transcript (add-meeting-replay D8); nil without a player.
    private let chapters: MeetingChapterStrip?
    /// Whether the page can show chapters now (a finished meeting whose audio can play).
    private let offersRoom: Bool
    /// Whether the page keeps the chapter strip's room: decided when it opens, or when the final pass finishes on the
    /// open page, and never taken back, since a room that came and went with chapters would move the line under the
    /// reader.
    @State private var chapterRoom: Bool
    @State private var tab: MeetingTab
    /// The citation the person followed from the Summary tab.
    @State private var followed: MeetingSummaryAnchor?
    /// The cited row the page went to, once: the Transcript tab opens where it was left after that.
    @State private var shownCitation: String?
    @State private var dialog: MeetingViewDialog?
    @State private var atEnd = true
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    /// The transcript takes keyboard focus when the page opens, so the inline title is never put into editing with
    /// its text selected; the arrow and page keys scroll the transcript.
    @FocusState private var transcriptFocused: Bool

    public init(
        state: MeetingViewState, actions: MeetingViewActions, dialog: MeetingViewDialog? = nil,
        citedSegmentID: String? = nil, summary: MeetingSummaryViewState? = nil, tab: MeetingTab? = nil,
        replay: MeetingReplayReader? = nil, chapters: MeetingChapterStrip? = nil, chapterRoom: Bool = false
    ) {
        self.summary = summary
        self.replay = replay
        self.chapters = chapters
        offersRoom = chapterRoom
        _chapterRoom = State(initialValue: chapterRoom)
        _tab = State(initialValue: tab ?? (citedSegmentID == nil ? .summary : .transcript))
        self.state = state
        self.actions = actions
        self.citedSegmentID = citedSegmentID
        _dialog = State(initialValue: dialog)
    }

    private var collapsed: Bool { width > 0 && width < HaloTokens.Layout.transcriptCollapseBelow }
    private var showsSummary: Bool { summary != nil && tab == .summary }
    /// The chapter title strip's room at the top of the page (add-meeting-replay D8), on both tabs so the tabs do not
    /// move when the person switches, and only on a page that can show chapters, so no other page has a blank band.
    /// It comes in the update that offers it; `chapterRoom` then keeps it.
    private var stripRoom: CGFloat {
        (chapterRoom || offersRoom) && !state.isLive ? MeetingChapterTitleStrip.height : 0
    }
    private var citedSegments: Set<String> {
        followed.map { Set($0.segmentIDs) } ?? Set([citedSegmentID].compactMap { $0 })
    }
    private var citedRowID: String? {
        guard !showsSummary, let segment = followed?.segmentIDs.first ?? citedSegmentID else { return nil }
        let id = "row:" + segment
        return state.items.contains { $0.id == id } ? id : nil
    }

    private func follow(_ anchor: MeetingSummaryAnchor) {
        followed = anchor
        shownCitation = nil
        tab = .transcript
        transcriptFocused = true
        replay?.holdTarget()
        actions.summary(.play(anchor))
    }

    public var body: some View {
        page
            .task(id: citedRowID) {
                guard let citedRowID, citedRowID != shownCitation else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                shownCitation = citedRowID
                replay?.holdTarget()
                position.scrollTo(id: citedRowID, anchor: .center)
            }
            .background {
                if let replay {
                    FollowPlayback(
                        replay: replay, showsTranscript: !showsSummary, position: $position,
                        takeFocus: { transcriptFocused = true })
                }
            }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl2) {
                MeetingHeader(state: state, actions: actions)
                if !state.notes.isEmpty || state.redoTitle != S.redo(in: nil) && state.redoEnabled {
                    MeetingNotes(state: state, actions: actions, redo: { redo($0) })
                }
                if summary != nil {
                    Picker("Show", selection: $tab) {
                        ForEach(MeetingTab.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if showsSummary, let summary {
                    MeetingSummaryView(state: summary, perform: actions.summary, cite: follow)
                } else {
                    transcript
                    MeetingFooter(state: state)
                }
            }
            .padding(.horizontal, HaloTokens.Spacing.xl3)
            .padding(.vertical, HaloTokens.Spacing.xl2)
            .frame(maxWidth: HaloTokens.Layout.readingMeasure + 2 * HaloTokens.Spacing.xl3, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width - 2 * HaloTokens.Spacing.xl3
            } action: {
                width = $0
            }
            .background(alignment: .top) { RoomKeeper(room: stripRoom, replay: replay).frame(width: 0, height: 0) }
            .background(alignment: .top) {
                // Also under a page shorter than the window, so a click there ends an edit of the title.
                PageKeys(replay: replay).focused($transcriptFocused).frame(minHeight: height, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            height = $0
        }
        // A page that can show chapters keeps the strip's room above its header from the moment it opens, as a
        // margin of the page's content, and on the Transcript tab the strip lies over that room once the meeting has
        // chapters. Chapters come and go (the audio becomes ready, a summary is written, undone or redacted, a load
        // fails, the player is lent to another page); a room that came with them would move the line under the reader.
        // As a margin, the room is outside what the page shows, as the toolbar is: the reader follows a line to below
        // it, Page Down and VoiceOver's scroll to a line stop at it, and no line is ever under the strip. The margin
        // is the scroller's too, so its knob starts below the strip and can always be grabbed.
        .contentMargins(.top, stripRoom)
        .overlay(alignment: .top) {
            if stripRoom > 0, !showsSummary, let chapters, chapters.hasChapters {
                MeetingChapterTitleStrip(chapter: chapters.current)
            }
        }
        .onChange(of: offersRoom) { _, offers in if offers { chapterRoom = true } }
        .scrollPosition($position)
        .defaultFocus($transcriptFocused, true)
        // A live page follows its newest row (it opens there, below); a page shorter than the window sits at the top.
        .defaultScrollAnchor(state.isLive ? .bottom : .top, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // The visible rect includes the band under the toolbar, so a page that fits is at its end and Jump to
            // live never shows over it.
            geometry.visibleRect.maxY >= geometry.contentSize.height - HaloTokens.Spacing.xl2
        } action: { _, end in
            atEnd = end
        }
        .onAppear {
            if state.isLive { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: state.items.count) { _, _ in
            if state.isLive, atEnd { position.scrollTo(edge: .bottom) }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .overlay(alignment: .bottom) {
            if state.showsJumpToLive(atEnd: atEnd) {
                Button(S.jumpToLive) { position.scrollTo(edge: .bottom) }
                    .buttonStyle(.glass)
                    .padding(.bottom, HaloTokens.Spacing.lg)
            }
        }
        .accessibilityAction(named: S.readLatestCaption) {
            guard let latest = state.latestCaption else { return }
            AccessibilityNotification.Announcement(latest).post()
        }
        // The kind, as the library's other item views do; the meeting's own title is the page's header.
        .navigationTitle(ItemKind.meeting.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if state.speakersShown {
                        Button(MeetingSpeakersSheetState.menuTitle) { dialog = .speakers(focus: nil) }
                    }
                    if state.renameShown {
                        Button(S.renameCallAudio) { dialog = .renameCallAudio }
                            .disabled(!state.renameEnabled)
                            .help(S.renameHint)
                    }
                    Button(state.redoTitle) { redo() }
                        .disabled(!state.redoEnabled)
                    if let summary { summaryMenu(summary) }
                    Divider()
                    Button(S.deleteMeeting, role: .destructive) { dialog = .delete }
                        .disabled(!state.deleteEnabled)
                } label: {
                    Label("Meeting", systemImage: "ellipsis.circle")
                }
                .accessibilityLabel("Meeting actions")
            }
        }
        .sheet(isPresented: presented(.renameCallAudio)) {
            RenameCallAudioSheet(current: state.othersLabel) { label in
                dialog = nil
                if let label { actions.renameCallAudio(label) }
            }
        }
        .sheet(isPresented: speakersPresented) {
            MeetingSpeakersSheet(
                state: state.speakers, focus: speakersFocus, typed: speakersTyped,
                replay: replay?.isAvailable == true ? replay : nil,
                download: { actions.downloadSpeakerModel() }, tellApart: { actions.tellSpeakersApart() }
            ) { names in
                dialog = nil
                if let names, !names.isEmpty { actions.nameSpeakers(names) }
            }
        }
        .sheet(isPresented: redoAsking) {
            HaloDestructiveConfirmation(
                title: S.redoQuestion, message: S.redoMessage,
                confirmTitle: redoAction == .retry ? MeetingNoteAction.retry.title : state.redoTitle,
                cancel: { dialog = nil },
                confirm: {
                    guard let action = redoAction else { return }
                    dialog = nil
                    actions.perform(action)
                })
        }
        .sheet(isPresented: presented(.delete)) {
            HaloDestructiveConfirmation(
                title: S.deleteQuestion, message: S.deleteMessage, confirmTitle: S.deleteButton,
                cancel: { dialog = nil },
                confirm: {
                    guard dialog == .delete else { return }
                    dialog = nil
                    actions.delete()
                })
        }
        .sheet(isPresented: redacting) {
            HaloDestructiveConfirmation(
                title: S.redactQuestion, message: S.redactMessage, confirmTitle: S.redactButton,
                cancel: { dialog = nil },
                confirm: {
                    guard case .redact(let segment) = dialog else { return }
                    dialog = nil
                    actions.redact(segment)
                },
                extra: redactedLine.flatMap { actions.memoriesOfLine?($0) })
        }
        // A new final transcript may replace the line while the question is open.
        .onChange(of: redactedLineIsGone) { _, isGone in if isGone { dialog = nil } }
    }

    @ViewBuilder private func summaryMenu(_ summary: MeetingSummaryViewState) -> some View {
        Divider()
        Button(summary.content == nil ? "Summarize" : "Summarize Again") {
            tab = .summary
            actions.summary(.summarize(template: summary.template))
        }
        .keyboardShortcut(.return, modifiers: [.shift, .command])
        .disabled(!summary.canSummarize)
        Menu("Summarize As") {
            ForEach(summary.templates) { template in
                Button(template.title) {
                    tab = .summary
                    actions.summary(.summarize(template: template.id))
                }
            }
        }
        .disabled(!summary.canSummarize)
        Menu("Export") {
            Button("Markdown\u{2026}") { actions.summary(.exportMarkdown) }
            Button("PDF\u{2026}") { actions.summary(.exportPDF) }
        }
    }

    private var redactedLine: String? {
        if case .redact(let segment) = dialog { segment } else { nil }
    }

    private var redactedLineIsGone: Bool {
        guard let segment = redactedLine else { return false }
        return !state.items.contains { if case .row(let row) = $0 { row.id == segment } else { false } }
    }

    private var redacting: Binding<Bool> {
        Binding(
            get: { if case .redact = dialog { true } else { false } },
            set: { if !$0, case .redact = dialog { dialog = nil } })
    }

    private var speakersPresented: Binding<Bool> {
        Binding(
            get: { if case .speakers = dialog { true } else { false } },
            set: { if !$0, case .speakers = dialog { dialog = nil } })
    }

    /// The menu over a line's words: Remember Line… (when Memory is on), then Redact….
    private func rowMenuItems(_ row: MeetingRow) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let remember = actions.remember {
            items.append(MenuAction.item(S.rememberLine) { remember(row.id, row.text) })
        }
        items.append(MenuAction.item(S.redact, isEnabled: state.redactEnabled) { dialog = .redact(segmentID: row.id) })
        return items
    }

    private func openSpeakers(_ row: MeetingRow) -> (@MainActor () -> Void)? {
        guard state.speakersShown, let speaker = row.speakerID else { return nil }
        return { dialog = .speakers(focus: speaker) }
    }

    private var speakersFocus: String? {
        if case .speakers(let focus, _) = dialog { focus } else { nil }
    }

    private var speakersTyped: String? {
        if case .speakers(_, let typed) = dialog { typed } else { nil }
    }

    /// Redo Final Transcript and Retry: straight away, or after the question when a speaker has a name.
    private func redo(_ action: MeetingNoteAction = .redoFinalTranscript) {
        if state.redoAsks { dialog = .redo(action) } else { actions.perform(action) }
    }

    private var redoAction: MeetingNoteAction? {
        if case .redo(let action) = dialog { action } else { nil }
    }

    private var redoAsking: Binding<Bool> {
        Binding(get: { redoAction != nil }, set: { if !$0, redoAction != nil { dialog = nil } })
    }

    private func presented(_ which: MeetingViewDialog) -> Binding<Bool> {
        Binding(get: { dialog == which }, set: { if !$0, dialog == which { dialog = nil } })
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            LazyVStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(state.items) { item in
                    switch item {
                    case .row(let row):
                        // One list for the button beside the line, the menu over its words and the row's own menu.
                        // Remember takes the whole line, so not "Remember…" as over a dictation's selected words.
                        let remember = actions.remember.map { remember in { remember(row.id, row.text) } }
                        let redact = { dialog = .redact(segmentID: row.id) }
                        MeetingRowView(
                            row: row, collapsed: collapsed, cited: citedSegments.contains(row.id),
                            replay: replay?.isAvailable == true ? replay : nil,
                            openSpeakers: openSpeakers(row),
                            menuItems: { rowMenuItems(row) },
                            remember: remember, redact: state.redactEnabled ? redact : nil
                        )
                        .id(item.id)
                        .contextMenu {
                            MeetingRowView.LineActionButtons(
                                actions: MeetingRowView.lineActions(
                                    remember: remember, redact: state.redactEnabled ? redact : nil))
                        }
                        .onAppear { actions.rowAppeared?(row.id) }
                    case .gap(let gap):
                        MeetingGapView(gap: gap, collapsed: collapsed)
                    case .mark(let mark):
                        MeetingMarkView(mark: mark, collapsed: collapsed) { actions.removeMark(mark.id) }
                    }
                }
            }
            if state.isLive {
                NowRule(empty: state.emptyLine, token: state.nowToken)
            }
        }
    }
}

// MARK: - Header

private struct MeetingHeader: View {
    private typealias S = MeetingViewState

    let state: MeetingViewState
    let actions: MeetingViewActions
    @State private var title: String = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            TextField(S.defaultTitle, text: $title, axis: .vertical)
                .textFieldStyle(.plain)
                .haloTextStyle(HaloTokens.Typography.titleMeeting)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .focused($editing)
                .onSubmit(commit)
                .onChange(of: editing) { _, now in if !now { commit() } }
                .onAppear { title = state.title }
                .onChange(of: state.title) { _, new in if !editing { title = new } }
                .accessibilityLabel("Meeting title")
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(state.meta)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .monospacedDigit()
                if let source = state.sourceApp {
                    Text("\u{00B7} \(source)")
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
            .accessibilityElement(children: .combine)
            FlowRow(spacing: HaloTokens.Spacing.md) {
                Picker(S.languageTitle, selection: binding(state.language.id, actions.setLanguage)) {
                    ForEach(state.languages) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                Toggle(S.inPersonTitle, isOn: binding(state.inPerson, actions.setInPerson))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                controls
            }
            .padding(.top, HaloTokens.Spacing.xs)
            if let progress = state.progress {
                // In the header, so a long meeting shows the final pass without scrolling to its end.
                HStack(spacing: HaloTokens.Spacing.sm) {
                    TranscribingMark(size: 16)
                    Text(progress)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                .padding(.top, HaloTokens.Spacing.xs)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(progress)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commit() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != state.title else { return }
        if trimmed.isEmpty {
            title = state.title
            return
        }
        actions.rename(trimmed)
    }

    @ViewBuilder private var controls: some View {
        switch state.controls {
        case .none:
            EmptyView()
        case .recording:
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(S.pause) { actions.pause() }
                    .keyboardShortcut("p", modifiers: [.option, .command])
                    .accessibilityLabel("Pause recording")
                Button(S.stop) { actions.stop() }
                    .accessibilityLabel("Stop recording")
            }
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        case .paused:
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(S.resume) { actions.resume() }
                    .keyboardShortcut("p", modifiers: [.option, .command])
                    .accessibilityLabel("Resume recording")
                Button(S.stop) { actions.stop() }
                    .accessibilityLabel("Stop recording")
            }
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        case .resumable:
            Button(S.resume) { actions.resume() }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .accessibilityLabel("Resume recording")
        }
    }
}

// MARK: - Notes

private struct MeetingNotes: View {
    let state: MeetingViewState
    let actions: MeetingViewActions
    /// Redo and Retry go through the page, which asks first when a speaker has a name.
    let redo: (MeetingNoteAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            ForEach(state.notes) { note in
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(note.status)
                    // The caption sits in the sentence's column, so both start at one edge.
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        Text(note.text)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if let caption = note.caption {
                            Text(caption)
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink3.color)
                        }
                    }
                    Spacer(minLength: HaloTokens.Spacing.sm)
                    if let action = note.action {
                        Button(action.title) {
                            switch action {
                            case .redoFinalTranscript, .retry: redo(action)
                            default: actions.perform(action)
                            }
                        }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if state.redoEnabled, state.redoTitle != MeetingViewState.redo(in: nil) {
                Button(state.redoTitle) { redo(.redoFinalTranscript) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Transcript

/// One row: a 64 pt timestamp gutter, a 96 pt speaker gutter shown only when the speaker changes, then the text. Below
/// 560 pt the gutters collapse to an inline "Speaker 12:04" line above each turn.
struct MeetingRowView: View {
    let row: MeetingRow
    let collapsed: Bool
    /// The words behind a citation: gold-wash, and the time in ink so it stays readable on it.
    let cited: Bool
    /// Set while the meeting's audio is ready.
    let replay: MeetingReplayReader?
    /// A click on a separated speaker's name opens the Speakers sheet at that speaker.
    let openSpeakers: (@MainActor () -> Void)?
    let menuItems: @MainActor () -> [NSMenuItem]
    /// Remember Line…, while Memory is offered.
    let remember: (() -> Void)?
    /// Redact…, once the meeting is done.
    let redact: (() -> Void)?
    @State private var isHovered = false
    @FocusState private var isButtonFocused: Bool

    private static let speakerStyle = TypeStyle(
        face: .sfPro, size: 11, lineHeight: 14, weight: .semibold, wght: nil, wdth: nil, tracking: nil, textStyle: nil)

    var body: some View {
        Group {
            if collapsed {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    if row.showsSpeaker {
                        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                            speaker
                            time
                        }
                    }
                    text
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    time
                        .frame(width: HaloTokens.Layout.transcriptTimestampGutter, alignment: .leading)
                    Group {
                        if row.showsSpeaker { speaker } else { Color.clear.frame(height: 1) }
                    }
                    .frame(width: HaloTokens.Layout.transcriptSpeakerGutter, alignment: .leading)
                    text
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if cited {
                RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                    .fill(HaloTokens.Color.goldWash.color)
                    .padding(.horizontal, -HaloTokens.Spacing.sm)
                    .padding(.vertical, -HaloTokens.Spacing.xs)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cited ? "Cited. \(row.accessibilityLabel)" : row.accessibilityLabel)
        .accessibilityHint(row.speakerHint ?? "")
        .accessibilityActions {
            // SwiftUI gives VoiceOver these last first, so VoiceOver offers Play from Here, Speakers…, then the line's
            // own actions.
            ForEach(lineActions.filter { $0.run != nil }.reversed(), id: \.title) { action in
                Button(action.title) { action.run?() }
            }
            if let openSpeakers { Button(MeetingSpeakersSheetState.menuTitle, action: openSpeakers) }
            if let play { Button(MeetingViewState.playFromHere, action: play) }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    /// One of a line's own actions, for the button beside it, the row's menu and VoiceOver.
    struct LineAction {
        let title: String
        let isDestructive: Bool
        /// Nil while it cannot be chosen: the menus show it dimmed, and VoiceOver does not offer it.
        let run: (() -> Void)?
    }

    /// Remember Line… while Memory is offered, then Redact…, dimmed until the meeting is done.
    static func lineActions(remember: (() -> Void)?, redact: (() -> Void)?) -> [LineAction] {
        (remember.map { [LineAction(title: MeetingViewState.rememberLine, isDestructive: false, run: $0)] } ?? [])
            + [LineAction(title: MeetingViewState.redact, isDestructive: true, run: redact)]
    }

    /// A menu's items for a line's actions.
    struct LineActionButtons: View {
        let actions: [LineAction]

        var body: some View {
            ForEach(actions, id: \.title) { action in
                Button(action.title, role: action.isDestructive ? .destructive : nil) { action.run?() }
                    .disabled(action.run == nil)
            }
        }
    }

    private var lineActions: [LineAction] { Self.lineActions(remember: remember, redact: redact) }
    private var hasActions: Bool { lineActions.contains { $0.run != nil } }

    /// Plays the meeting from this line; nil when its audio is gone.
    private var play: (() -> Void)? {
        guard let replay, replay.line(row.id) != nil else { return nil }
        return { replay.play(row.id, nil, true) }
    }

    @ViewBuilder private var time: some View {
        if let play {
            Button(row.time, action: play)
                .buttonStyle(TimeButtonStyle(cited: cited))
                .focusable(false)
                .help(MeetingViewState.playFrom(row.time))
        } else {
            Text(row.time)
                .modifier(TimeText(token: cited ? HaloTokens.Color.ink : HaloTokens.Color.ink3))
        }
    }

    @ViewBuilder private var speaker: some View {
        if let openSpeakers {
            Button(action: openSpeakers) { speakerText }
                .buttonStyle(.plain)
                .focusable(false)
        } else {
            speakerText
        }
    }

    private var speakerText: some View {
        Text(row.gutterName)
            .haloTextStyle(Self.speakerStyle)
            .foregroundStyle(cited ? HaloTokens.Color.ink.color : row.labelToken.color)
            .lineLimit(1)
            // A long name is cut in its gutter; the tag shows it whole.
            .help(row.gutterHelp)
    }

    private var text: some View {
        words
            .frame(maxWidth: .infinity, alignment: .leading)
            // Selectable text shows the system's own menu, so the context menu alone would hide this over the words.
            .padding(.trailing, hasActions ? HaloTokens.Spacing.xl : 0)
            .overlay(alignment: .topTrailing) {
                // A Tab stop, and the way to the line's menu without a secondary click or VoiceOver.
                if hasActions {
                    Menu {
                        LineActionButtons(actions: lineActions)
                    } label: {
                        // The glyph is a few points high; the whole square takes the click.
                        Image(systemName: "ellipsis").frame(width: 16, height: 16).contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    // VoiceOver reads the line as one element and offers these as its own actions.
                    .accessibilityHidden(true)
                    .help(MeetingViewState.lineActions).focused($isButtonFocused)
                    .opacity(isHovered || isButtonFocused ? 1 : 0)
                }
            }
    }

    @ViewBuilder private var words: some View {
        if let replay {
            MeetingRowText(row: row, cited: cited, reader: replay, menuItems: menuItems)
                // The speaker and the time beside it stand on its first line, as they do beside a `Text`.
                .alignmentGuide(.firstTextBaseline) { _ in MeetingRowText.firstBaseline }
        } else {
            Text(row.text)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(cited ? HaloTokens.Color.ink.color : row.textToken.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// A line's time while it can be played: the same words in the same place, with the soft fill of Halo's other bare
/// controls under the pointer.
private struct TimeButtonStyle: ButtonStyle {
    let cited: Bool

    func makeBody(configuration: Configuration) -> some View {
        TimeButtonBody(configuration: configuration, cited: cited)
    }
}

private struct TimeText: ViewModifier {
    let token: ColorToken

    func body(content: Content) -> some View {
        content
            .haloTextStyle(HaloTokens.Typography.monoMeta)
            .foregroundStyle(token.color)
            .monospacedDigit()
    }
}

private struct TimeButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cited: Bool
    @State private var hovering = false

    /// `ink-3` is too faint on the fill.
    private var token: ColorToken {
        if cited { return HaloTokens.Color.ink }
        return hovering || configuration.isPressed ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3
    }

    var body: some View {
        configuration.label
            .modifier(TimeText(token: token))
            .background {
                RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                    .fill(
                        HaloTokens.Color.sidebarSelection.color.opacity(
                            configuration.isPressed ? AskWash.pressed : hovering ? AskWash.hover : 0)
                    )
                    .padding(.horizontal, -HaloTokens.Spacing.xs)
            }
            .contentShape(Rectangle())
            .pointerStyle(.link)
            .onHover { hovering = $0 }
    }
}

// MARK: - Following playback

/// Scrolls the page to the line being spoken. A view of its own, so a new target does not build the page again.
private struct FollowPlayback: View {
    let replay: MeetingReplayReader
    let showsTranscript: Bool
    @Binding var position: ScrollPosition
    let takeFocus: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: showsTranscript, initial: true) { _, shows in replay.showsTranscript = shows }
            .onChange(of: replay.target) { _, target in
                guard let target, showsTranscript, replay.isFollowing, !replay.scroll(to: target) else { return }
                // Not animated: SwiftUI goes back to where its animation went when anything else moves the page.
                position.scrollTo(
                    id: "row:" + target.lineID, anchor: target.isTall ? .topLeading : UnitPoint(x: 0, y: 0.33))
            }
            .onChange(of: replay.focusRequests) { takeFocus() }
    }
}

/// Holds the page's keyboard focus, behind its content: a focus on the whole page goes to the title once the page is
/// scrolled, and would hear the keys of the buttons on it. Space plays, and the arrow and page keys scroll.
private struct PageKeys: View {
    let replay: MeetingReplayReader?
    @State private var anchor = NSView()
    private static let arrowStep: CGFloat = 40

    var body: some View {
        ScrollAnchor(view: anchor)
            .focusable()
            .focusEffectDisabled()
            .accessibilityHidden(true)
            .onKeyPress(keys: [.space], phases: .down) { press in
                guard let replay, replay.isAvailable, press.modifiers.isEmpty else { return .ignored }
                replay.toggle()
                return .handled
            }
            .onKeyPress(keys: [.pageUp, .pageDown, .upArrow, .downArrow, .home, .end]) { press in
                // With Command or Option an arrow is another command, such as the window's Back.
                guard press.modifiers.isDisjoint(with: [.command, .option, .control]),
                    let scroll = anchor.enclosingScrollView
                else { return .ignored }
                replay?.keyScrolls()
                move(scroll, press.key)
                return .handled
            }
    }

    private func move(_ scroll: NSScrollView, _ key: KeyEquivalent) {
        let clip = scroll.contentView
        var bounds = clip.bounds
        switch key {
        case .pageUp: return scroll.pageUp(nil)
        case .pageDown: return scroll.pageDown(nil)
        case .upArrow: bounds.origin.y -= Self.arrowStep
        case .downArrow: bounds.origin.y += Self.arrowStep
        case .home: bounds.origin.y = -scroll.contentInsets.top
        default: bounds.origin.y = scroll.documentView?.frame.height ?? 0
        }
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

/// Keeps the line under the reader in place when the chapter strip's room comes to an open page (the final pass
/// finished while it was open). The room is a margin of the page, and AppKit keeps the content at the same distance
/// from the margin's edge when it grows, so every line would move down by the room; the page goes back to where it was
/// in the layout that grows the margin. A page at its top stays at its top, so its header moves down once with the rest
/// of the finished page and the strip covers none of it.
private struct RoomKeeper: NSViewRepresentable {
    let room: CGFloat
    let replay: MeetingReplayReader?

    @MainActor final class Coordinator {
        var room: CGFloat?
        private var observer: (any NSObjectProtocol)?
        private var expiry: Task<Void, Never>?
        /// The margin has grown: the keeper holds the page until the layout ends.
        private var grown = false

        /// Puts the page back at `y` when its top margin has grown to `margin`, and again at each move in that
        /// layout: the scroll view moves the page with the margin, then again as it measures the content. Nobody else
        /// moves the page within a layout, so it holds until the next main actor turn. A layout that has not come
        /// within a second never will; nothing moved then, so nothing is moved back.
        func keep(_ scroll: NSScrollView, at y: CGFloat, margin: CGFloat) {
            end()
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil
            ) { [weak self, weak scroll] _ in
                MainActor.assumeIsolated {
                    guard let scroll else { return }
                    self?.hold(scroll, at: y, margin: margin)
                }
            }
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.end() }
            }
        }

        private func hold(_ scroll: NSScrollView, at y: CGFloat, margin: CGFloat) {
            guard scroll.contentInsets.top >= margin - 0.5 else { return }
            if !grown {
                grown = true
                expiry?.cancel()
                expiry = Task { [weak self] in self?.end() }
            }
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y = y
            let origin = clip.constrainBoundsRect(bounds).origin
            guard abs(origin.y - clip.bounds.minY) >= 0.5 else { return }
            clip.setBoundsOrigin(origin)
            scroll.reflectScrolledClipView(clip)
        }

        private func end() {
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            expiry?.cancel()
            expiry = nil
            grown = false
        }

        isolated deinit { end() }
    }

    /// Takes no click: the page's keys and a click beside the words go to the view behind it.
    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        let old = context.coordinator.room
        context.coordinator.room = room
        guard let old, room > old, let scroll = view.enclosingScrollView else { return }
        let y = scroll.contentView.bounds.minY
        guard y > -scroll.contentInsets.top + 0.5 else { return }
        // The reader's own move, not the person's: following goes on.
        if replay?.isFollowing == true { replay?.holdTarget() }
        context.coordinator.keep(scroll, at: y, margin: scroll.contentInsets.top + room - old)
    }
}

private struct ScrollAnchor: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Goes back to the words being played, once the person moved the page. It stands in the player, so it covers no line.
public struct JumpToPlayingButton: View {
    private let replay: MeetingReplayReader

    public init(replay: MeetingReplayReader) { self.replay = replay }

    public var body: some View {
        if replay.canJump {
            ViewThatFits(in: .horizontal) {
                button.labelStyle(.titleAndIcon)
                button.labelStyle(.iconOnly)
            }
        }
    }

    private var button: some View {
        Button("Jump to Playing", systemImage: PlayerSymbols.jumpToPlaying) { replay.jumpToPlaying() }
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            .help("Scroll back to the words being played.")
    }
}

private struct MeetingGapView: View {
    let gap: MeetingGapRow
    let collapsed: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(gap.time)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink3.color)
                .monospacedDigit()
                .frame(
                    width: collapsed
                        ? nil
                        : HaloTokens.Layout.transcriptTimestampGutter
                            + HaloTokens.Layout.transcriptSpeakerGutter,
                    alignment: .leading
                )
                .padding(.trailing, collapsed ? HaloTokens.Spacing.sm : 0)
            Text(gap.text)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink3.color)
                .italic()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A marked moment (add-notch-meetings D14): the flag in the gutter and "Marked 12:04", with Remove Mark under the
/// pointer, from the keyboard, in its menu and for VoiceOver.
private struct MeetingMarkView: View {
    let mark: MeetingMarkRow
    let collapsed: Bool
    let remove: () -> Void
    @State private var isHovered = false
    @FocusState private var isButtonFocused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: "flag")
                .font(.system(size: 11, weight: .medium))
                .frame(
                    width: collapsed
                        ? nil
                        : HaloTokens.Layout.transcriptTimestampGutter + HaloTokens.Layout.transcriptSpeakerGutter,
                    alignment: .leading
                )
                .padding(.trailing, collapsed ? HaloTokens.Spacing.sm : 0)
            Text(mark.text).haloTextStyle(HaloTokens.Typography.caption)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(MeetingViewState.removeMark)
            .focused($isButtonFocused)
            .opacity(isHovered || isButtonFocused ? 1 : 0)
            .padding(.leading, HaloTokens.Spacing.xs)
            .accessibilityHidden(true)
        }
        .foregroundStyle(HaloTokens.Color.ink2.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { Button(MeetingViewState.removeMark, action: remove) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.text)
        .accessibilityAction(named: MeetingViewState.removeMark, remove)
    }
}

/// The live edge: a 1 pt rule labelled "now", and "Nothing said yet." with the live dot before any row. Gold ink
/// while recording, ink-3 while paused.
private struct NowRule: View {
    let empty: String?
    let token: ColorToken

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Text("now")
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(token.color)
                Rectangle()
                    .fill(token.color)
                    .frame(height: 1)
            }
            .accessibilityHidden(true)
            if let empty {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Circle()
                        .fill(token.color)
                        .frame(width: MeetingBarState.dotSize, height: MeetingBarState.dotSize)
                        .accessibilityHidden(true)
                    Text(empty)
                        .haloTextStyle(HaloTokens.Typography.readingHuman)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
        }
    }
}

// MARK: - Footer

private struct MeetingFooter: View {
    let state: MeetingViewState

    /// The hallmark once the final pass is written; while it runs, the header says so.
    var body: some View {
        if let hallmark = state.hallmark {
            HallmarkView(text: hallmark)
        }
    }
}

// MARK: - Rename sheet

/// Rename Call Audio: one field, the one-to-one hint, Cancel and Rename. An empty name goes back to "Others".
public struct RenameCallAudioSheet: View {
    private typealias S = MeetingViewState

    private let finish: @MainActor (String?) -> Void
    @State private var name: String

    /// `finish` receives the new label, or nil on Cancel.
    public init(current: String, finish: @escaping @MainActor (String?) -> Void) {
        self.finish = finish
        _name = State(initialValue: current)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(S.renameTitle)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
            TextField(S.othersLabelDefault, text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { finish(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Text(S.renameHint)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button("Cancel", role: .cancel) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .regular))
                Button(S.renameButton) { finish(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary, size: .regular))
            }
        }
        // One measure for the field and the buttons, so their right edges line up.
        .frame(width: 320)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}
