import SwiftUI

/// What the App does for a row of the Overview that the window state cannot do itself (add-home-dashboard D4). Every
/// closure runs on the main actor; the default does nothing, for snapshots and tests.
public struct HomeOverviewActions: Sendable {
    /// The live meeting's row: opens its page.
    public var openMeeting: @MainActor (String) -> Void
    /// A due item: shows its line in the meeting, without playing the recording (D4).
    public var openDue: @MainActor (_ meetingID: String, _ anchor: MeetingSummaryAnchor?) -> Void
    /// Ticks a due item done, or puts it back; Undo goes through the window's undo manager as everywhere.
    public var setDueStatus: @MainActor (_ id: String, _ status: MeetingActionStatus) -> Void
    /// "Show All" under Due: the Action items section.
    public var showAllDue: @MainActor () -> Void
    /// A Needs attention row's one button, by row id.
    public var fixAttention: @MainActor (String) -> Void
    /// Since yesterday's Hide Until Tomorrow.
    public var hideYesterday: @MainActor () -> Void

    public init(
        openMeeting: @escaping @MainActor (String) -> Void = { _ in },
        openDue: @escaping @MainActor (String, MeetingSummaryAnchor?) -> Void = { _, _ in },
        setDueStatus: @escaping @MainActor (String, MeetingActionStatus) -> Void = { _, _ in },
        showAllDue: @escaping @MainActor () -> Void = {},
        fixAttention: @escaping @MainActor (String) -> Void = { _ in },
        hideYesterday: @escaping @MainActor () -> Void = {}
    ) {
        self.openMeeting = openMeeting
        self.openDue = openDue
        self.setDueStatus = setDueStatus
        self.showAllDue = showAllDue
        self.fixAttention = fixAttention
        self.hideYesterday = hideYesterday
    }
}

/// Home's Overview (add-home-dashboard D3): one column of parts in a fixed order, each drawn only when it has
/// something true to say. Now, Needs attention, Due, Since yesterday and Today so far, under the dictation key.
/// No cards, no tiles, no progress rings, and no gold: the one gold rule belongs to listening and provenance.
/// Every row that opens something is a real `Button`, so a click, Tab with Space or Return, and VoiceOver all reach
/// it. Text wraps and is never cut.
public struct HomeOverviewView: View {
    @Binding var state: LibraryWindowState
    private let overview: HomeOverviewState
    private let actions: LibraryActions
    private let perform: HomeOverviewActions
    /// The calendar's now and next line, built by the App because the events' keys are its own; nil without full
    /// calendar access or with nothing to say.
    private let calendarLine: AnyView?

    public init(
        state: Binding<LibraryWindowState>, overview: HomeOverviewState, actions: LibraryActions = .none,
        perform: HomeOverviewActions = HomeOverviewActions(), calendarLine: AnyView? = nil
    ) {
        _state = state
        self.overview = overview
        self.actions = actions
        self.perform = perform
        self.calendarLine = calendarLine
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl3) {
                HomeHeaderRow(header: overview.header)
                if overview.offersTeachWords { TeachWordsOfferRow(actions: actions) }
                if overview.isFirstRun { firstRun }
                if let quiet = overview.quiet { quietLine(quiet) }
                if overview.showsNow { now }
                if !overview.attention.isEmpty { attention }
                if !overview.due.isEmpty { due }
                if let yesterday = overview.yesterday, !yesterday.isEmpty { since(yesterday) }
                if let today = overview.today { self.today(today) }
            }
            .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, HaloTokens.Spacing.xl2)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(LibrarySection.home.title)
    }

    // MARK: Parts

    /// The first run, with nothing in the library: the keycap line above, then the library's own empty copy and its
    /// one action, so Home and the empty Timeline never word it differently.
    @ViewBuilder private var firstRun: some View {
        let copy = EmptyStateCopy.section(.home, registry: state.registry, keyName: overview.header.keyName)
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(copy.title)
                .haloTextStyle(HaloTokens.Typography.titleEmpty)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(copy.sentence)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            if copy.action == .dictationSettings {
                Button(EmptyStateCopy.Action.dictationSettings.title) { actions.openDictationSettings() }
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .padding(.top, HaloTokens.Spacing.sm)
            }
        }
        .padding(.horizontal, HaloTokens.Layout.contentInset)
    }

    @ViewBuilder private func quietLine(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, HaloTokens.Layout.contentInset)
    }

    @ViewBuilder private var attention: some View {
        part("Needs attention") {
            ForEach(overview.attention) { row in
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(row.status)
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        Text(row.title)
                            .haloTextStyle(HaloTokens.Typography.headline)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = row.detail {
                            Text(detail)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: HaloTokens.Spacing.md)
                    if let title = row.actionTitle {
                        Button(title) { perform.fixAttention(row.id) }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                            .fixedSize()
                            .accessibilityLabel("\(title). \(row.accessibilityLabel)")
                    }
                }
                .padding(.vertical, HaloTokens.Spacing.sm)
                .padding(.horizontal, HaloTokens.Layout.contentInset)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(row.accessibilityLabel)
            }
        }
    }

    @ViewBuilder private var now: some View {
        part("Now", value: LibraryFormat.time(state.now, calendar: state.calendar)) {
            if let live = overview.liveMeeting {
                row(
                    title: live.title, caption: live.line(calendar: state.calendar),
                    label: "\(live.title), \(live.line(calendar: state.calendar))"
                ) {
                    perform.openMeeting(live.id)
                }
            }
            ForEach(overview.listening, id: \.self) { figures($0) }
            if let calendarLine {
                calendarLine
                    .padding(.vertical, HaloTokens.Spacing.xs)
                    .padding(.horizontal, HaloTokens.Layout.contentInset)
            }
        }
    }

    @ViewBuilder private var due: some View {
        part("Due", value: nil) {
            ForEach(overview.due) { item in
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    // The title is the whole name VoiceOver reads; a label modifier on top of it says the words twice.
                    Toggle(
                        "Done, \(item.row.action.line.text)",
                        isOn: Binding(
                            get: { item.row.action.status == .done },
                            set: { perform.setDueStatus(item.id, $0 ? .done : .open) })
                    )
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .frame(width: 16)
                    Button {
                        perform.openDue(item.row.meetingID, item.row.action.line.anchors.first)
                    } label: {
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                            Text(item.row.action.line.text)
                                .haloTextStyle(HaloTokens.Typography.body)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(item.row.meeting) \u{00B7} \(item.due)")
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.accessibilityLabel)
                }
                .padding(.vertical, HaloTokens.Spacing.sm)
                .padding(.horizontal, HaloTokens.Layout.contentInset)
                .accessibilityElement(children: .contain)
            }
            if overview.dueRemaining > 0 {
                showAll("\(overview.dueRemaining) more due", action: perform.showAllDue)
            }
        }
    }

    @ViewBuilder private func since(_ yesterday: HomeOverviewState.Yesterday) -> some View {
        part("Since yesterday", value: nil, hide: perform.hideYesterday) {
            if !yesterday.figures.isEmpty { figures(yesterday.figures) }
            ForEach(yesterday.changes, id: \.self) { figures($0) }
            ForEach(yesterday.recovered) { item in
                itemRow(item, caption: Self.recoveredCaption)
            }
        }
    }

    static let recoveredCaption = "Recovered after Halo quit"

    @ViewBuilder private func today(_ today: HomeOverviewState.Today) -> some View {
        part("Today so far", value: nil) {
            figures(today.figures)
            ForEach(today.latest) { item in
                itemRow(item, caption: nil)
            }
            showAll(
                today.remaining > 0 ? "\(today.remaining) more in Timeline" : "See everything in Timeline",
                action: { state.setMode(.timeline) })
        }
    }

    // MARK: Row grammar

    /// A part: its heading over a hairline, with an optional Martian Mono value on the trailing edge and an optional
    /// Hide button, then its rows. The heading carries the header trait, so the rotor lists the parts.
    @ViewBuilder private func part(
        _ title: String, value: String? = nil, hide: (@MainActor () -> Void)? = nil,
        @ViewBuilder rows: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                // Only the title and its value are the heading: combining the whole line would swallow Hide, and
                // VoiceOver could then not press it.
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    Text(title)
                        .haloTextStyle(HaloTokens.Typography.titlePane)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    Spacer(minLength: HaloTokens.Spacing.sm)
                    if let value {
                        Text(value)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .monospacedDigit()
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if let hide {
                    Button(Self.hideTitle, action: hide)
                        .buttonStyle(HaloButtonStyle(.plain, size: .small))
                        .fixedSize()
                }
            }
            .padding(.horizontal, HaloTokens.Layout.contentInset)
            .padding(.bottom, HaloTokens.Spacing.xs)
            HaloTokens.Color.rule.color
                .frame(height: 1)
                .padding(.horizontal, HaloTokens.Layout.contentInset)
                .accessibilityHidden(true)
            rows()
        }
    }

    static let hideTitle = "Hide Until Tomorrow"

    /// A figure line, in Martian Mono so counts and lengths line up, never gold and never a chart.
    @ViewBuilder private func figures(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.monoMeta)
            .monospacedDigit()
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, HaloTokens.Spacing.sm)
            .padding(.horizontal, HaloTokens.Layout.contentInset)
    }

    /// One library item as the Timeline draws it, wrapping in full, opening on Home's own stack.
    @ViewBuilder private func itemRow(_ item: LibraryItem, caption: String?) -> some View {
        let view = LibraryViewState(section: .home, snapshot: state.snapshot, registry: state.registry)
        let row = view.timelineRow(item, showsKind: true, calendar: state.calendar)
        Button {
            state.openRow(.item(item.kind, item.id))
        } label: {
            TimelineRowView(
                time: row.time, title: AttributedString(row.title),
                caption: .text(caption ?? row.caption), ledger: row.ledger,
                copied: state.copied.contains(row.id), label: row.accessibilityLabel, wraps: true,
                transcribing: row.isWriting,
                copy: copyAction(row.hasCopyText, id: row.itemID, actions: actions),
                open: { state.openRow(.item(item.kind, item.id)) }
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(caption.map { "\(row.accessibilityLabel), \($0)" } ?? row.accessibilityLabel)
    }

    /// A plain row with a title over a caption, for the live meeting.
    @ViewBuilder private func row(
        title: String, caption: String, label: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(caption)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, HaloTokens.Spacing.sm)
            .padding(.horizontal, HaloTokens.Layout.contentInset)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private func showAll(_ title: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(HaloButtonStyle(.plain, size: .small))
            .padding(.vertical, HaloTokens.Spacing.xs)
            .padding(.horizontal, HaloTokens.Layout.contentInset - HaloTokens.Spacing.sm)
    }
}
