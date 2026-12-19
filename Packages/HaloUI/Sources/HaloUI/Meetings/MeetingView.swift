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
        self.rowAppeared = rowAppeared
    }
}

/// A dialog the page opens from its toolbar menu; fixtures pass one so the snapshot shows it.
public enum MeetingViewDialog: Sendable, Equatable {
    case renameCallAudio
    case delete
}

/// The meeting page (add-meeting-capture D16, DESIGN.md Transcript): the header, the notes, the transcript as rows in
/// a `LazyVStack` inside the page's own scroll view, the live edge while recording, and the final pass's status and
/// hallmark. `ground` runs under the toolbar; the content stays inside the safe area with 24 pt or more at the sides.
/// The toolbar's menu holds Rename Call Audio…, Redo Final Transcript and Delete Meeting….
public struct MeetingView: View {
    private typealias S = MeetingViewState

    private let state: MeetingViewState
    private let actions: MeetingViewActions
    private let citedSegmentID: String?
    @State private var dialog: MeetingViewDialog?
    @State private var atEnd = true
    @State private var width: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    /// The transcript takes keyboard focus when the page opens, so the inline title is never put into editing with
    /// its text selected; the arrow and page keys scroll the transcript.
    @FocusState private var transcriptFocused: Bool

    public init(
        state: MeetingViewState, actions: MeetingViewActions, dialog: MeetingViewDialog? = nil,
        citedSegmentID: String? = nil
    ) {
        self.state = state
        self.actions = actions
        self.citedSegmentID = citedSegmentID
        _dialog = State(initialValue: dialog)
    }

    private var collapsed: Bool { width > 0 && width < HaloTokens.Layout.transcriptCollapseBelow }
    private var citedRowID: String? {
        guard let citedSegmentID else { return nil }
        let id = "row:" + citedSegmentID
        return state.items.contains { $0.id == id } ? id : nil
    }

    public var body: some View {
        ScrollViewReader { proxy in
            page
                .task(id: citedRowID) {
                    guard let citedRowID else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(citedRowID, anchor: .center)
                }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl2) {
                MeetingHeader(state: state, actions: actions)
                if !state.notes.isEmpty || state.redoTitle != S.redo(in: nil) && state.redoEnabled {
                    MeetingNotes(state: state, actions: actions)
                }
                transcript
                MeetingFooter(state: state)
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
        }
        .scrollPosition($position)
        .focusable()
        .focusEffectDisabled()
        .focused($transcriptFocused)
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
                    Button(S.renameCallAudio) { dialog = .renameCallAudio }
                        .disabled(!state.renameEnabled)
                        .help(S.renameHint)
                    Button(state.redoTitle) { actions.perform(.redoFinalTranscript) }
                        .disabled(!state.redoEnabled)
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
                        MeetingRowView(
                            row: row, collapsed: collapsed,
                            remember: actions.remember.map { remember in { remember(row.id, row.text) } }
                        )
                        .id(item.id)
                        .onAppear { actions.rowAppeared?(row.id) }
                    case .gap(let gap):
                        MeetingGapView(gap: gap, collapsed: collapsed)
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
                        Button(action.title) { actions.perform(action) }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if state.redoEnabled, state.redoTitle != MeetingViewState.redo(in: nil) {
                Button(state.redoTitle) { actions.perform(.redoFinalTranscript) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Transcript

/// One row: a 64 pt timestamp gutter, a 96 pt speaker gutter shown only when the speaker changes, then the text. Below
/// 560 pt the gutters collapse to an inline "Speaker 12:04" line above each turn.
private struct MeetingRowView: View {
    let row: MeetingRow
    let collapsed: Bool
    let remember: (() -> Void)?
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.speakerHint ?? "")
        .accessibilityActions { rememberButton }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { rememberButton }
    }

    @ViewBuilder private var rememberButton: some View {
        if let remember { Button("Remember…", action: remember) }
    }

    private var time: some View {
        Text(row.time)
            .haloTextStyle(HaloTokens.Typography.monoMeta)
            .foregroundStyle(HaloTokens.Color.ink3.color)
            .monospacedDigit()
    }

    private var speaker: some View {
        Text(row.speakerName)
            .haloTextStyle(Self.speakerStyle)
            .foregroundStyle(row.labelToken.color)
            .lineLimit(1)
            .help(row.speakerHint ?? "")
    }

    private var text: some View {
        Text(row.text)
            .haloTextStyle(HaloTokens.Typography.readingHuman)
            .foregroundStyle(row.textToken.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Selectable text shows the system's own menu, so the context menu alone would hide this over the words.
            .padding(.trailing, remember == nil ? 0 : HaloTokens.Spacing.xl)
            .overlay(alignment: .topTrailing) {
                if let remember {
                    Button("Remember…", systemImage: "bookmark", action: remember)
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .help("Remember…").focused($isButtonFocused)
                        .opacity(isHovered || isButtonFocused ? 1 : 0)
                }
            }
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
