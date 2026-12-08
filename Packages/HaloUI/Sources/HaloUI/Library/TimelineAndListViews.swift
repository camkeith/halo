import SwiftUI

/// A day header in the ledger: "Today", "Yesterday" or the weekday, and the short date on the trailing edge.
struct DayHeaderRow: View {
    let header: String
    let date: String

    var body: some View {
        DayHeaderLabel(header: header, date: date)
            .padding(.top, HaloTokens.Spacing.lg)
            .padding(.bottom, HaloTokens.Spacing.xs)
            .listRowInsets(LedgerInsets.row)
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The day header's words, shared by the library's ledger and the Dictations list: "Today", "Yesterday" or the
/// weekday on the leading edge, and the short date ("Fri, Dec 4") in Martian Mono ink-3 at the trailing content
/// inset, where it heads the column of lengths below it.
struct DayHeaderLabel: View {
    let header: String
    let date: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(header)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Spacer(minLength: HaloTokens.Spacing.sm)
            Text(date)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .monospacedDigit()
                .foregroundStyle(HaloTokens.Color.ink3.color)
                .lineLimit(1)
                .padding(.trailing, TimelineRowView.trailingInset)
        }
    }
}

/// Home's header above its Timeline: the dictation key as a keycap with how to use it, and this week's dictations
/// and time spoken in the right-hand Martian Mono column, so Home is where dictating starts, not a second copy of
/// the Dictations list. It sits in the Timeline's top inset above the Lens bar, not in the list (improve-timeline
/// D2), so it stays in view whatever the scroll position.
struct HomeHeaderRow: View {
    let header: HomeHeader

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Keycap(name: header.keyName)
            Text(HomeHeader.instruction)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .lineLimit(1)
            Spacer(minLength: HaloTokens.Spacing.md)
            VStack(alignment: .trailing, spacing: HaloTokens.Spacing.xxs) {
                Text(header.week)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .monospacedDigit()
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                Text(HomeHeader.weekTitle)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.trailing, TimelineRowView.trailingInset)
        }
        .padding(.top, HaloTokens.Spacing.lg)
        .padding(.bottom, HaloTokens.Spacing.xs)
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(header.accessibilityLabel)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A key as the keyboard shows it: its name in Martian Mono on `sunken`, inside a `border` stroke.
struct Keycap: View {
    let name: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
        Text(name)
            .haloTextStyle(HaloTokens.Typography.monoMeta)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, HaloTokens.Spacing.sm - HaloTokens.Spacing.xxs)
            .padding(.vertical, HaloTokens.Spacing.xxs)
            .background(HaloTokens.Color.sunken.color, in: shape)
            .overlay { shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1) }
    }
}

/// One ledger row, the one row grammar for every list of items (Home, folders, tags, search results and the
/// Dictations list): the start time in a Martian Mono gutter, the title on one line over the caption (the kind, a
/// note's folder or a dictation's app) or the search excerpt, and on the right a Martian Mono column with the length
/// over the state (a dictation's marker with its glyph, or its fineness), as DESIGN.md's ledger puts the duration and
/// the summary state. A copied row's time cross-fades to a checkmark for `quick` (D3). A row that can be copied shows
/// Copy in a slot at its trailing edge while the pointer is over it or the row has the focused selection; the slot is
/// reserved on every row, so the column never moves. The words turn `onGraphite` on the focused graphite selection
/// (`RowInk`, `ledgerRow`).
struct TimelineRowView: View {
    enum Caption {
        /// The kind, a note's folder or a dictation's app ("Dictation · Mail").
        case text(String)
        case excerpt(AttributedString)
    }

    /// The trailing slot that holds Copy or the Writing motion, reserved on every row.
    static let trailingSlot: CGFloat = 24
    /// How far the right-hand column ends before the trailing content inset: the slot and the space before it. Day
    /// headers end their date here, so it heads the column.
    static let trailingInset = trailingSlot + HaloTokens.Spacing.sm

    let time: String
    /// Plain text, or a dictation's marked excerpt when its title would repeat the excerpt (D9).
    let title: AttributedString
    let caption: Caption?
    /// The length over the marker or the fineness; empty for kinds with neither.
    var ledger = DictationLedger()
    let copied: Bool
    let label: String
    /// True when the title is a marked excerpt: body type, so its semibold matches stand out, on up to two lines.
    var excerptTitle = false
    /// Ink-3 for a dictation with no text yet ("Audio only").
    var titleInk: ColorToken = HaloTokens.Color.ink
    /// A transcription runs: the Writing motion in the trailing slot (add-dictation-history D10).
    var transcribing = false
    /// The time gutter's width; grouped search results widen it for a date.
    var gutter: CGFloat = HaloTokens.Layout.transcriptTimestampGutter
    var copy: (@MainActor () -> Void)?
    /// The row's mark and links on the Timeline rail (improve-timeline D6); nil draws the plain ledger row.
    var rail: RailCell? = nil
    /// The dictation arrived live: the rail extends, then the mark, then the text (D8). Rail rows only.
    var arriving = false
    /// The row draws in on a visit after this delay (D8); nil draws it at once. Rail rows only.
    var drawInDelay: TimeInterval? = nil
    /// Reduce Motion, as the window state carries it (D8): an arrival is one fade and a draw-in shows at once.
    var reduceMotion = false

    @Environment(\.ledgerOnGraphite) private var onGraphite
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var hovering = false
    /// How much of the rail's segments an arrival has drawn, top to bottom.
    @State private var extended: CGFloat = 0
    @State private var markShown = false
    @State private var textShown = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            ZStack(alignment: rail == nil ? .leading : .trailing) {
                Text(time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink3))
                    .opacity(copied ? 0 : 1)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                    .opacity(copied ? 1 : 0)
            }
            .animation(.easeInOut(duration: HaloTokens.Motion.quick), value: copied)
            .frame(
                minWidth: gutter, maxWidth: rail == nil ? nil : gutter,
                alignment: rail == nil ? .leading : .trailing
            )
            .opacity(textOpacity)
            if let rail {
                RailMarkColumn(mark: rail.mark, lineStyle: titleStyle, shown: markShown || !inMotion, scales: scales)
                titleStack
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    .opacity(textOpacity)
            } else {
                titleStack
            }
            Spacer(minLength: HaloTokens.Spacing.md)
            if !ledger.isEmpty {
                LedgerColumn(ledger: ledger)
                    .opacity(textOpacity)
            }
            trailingSlot
                .opacity(textOpacity)
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
        .backgroundPreferenceValue(RailMarkBounds.self) { bounds in
            if let rail, let bounds {
                GeometryReader { proxy in
                    let mark = proxy[bounds]
                    RailSegments(
                        x: mark.midX, markTop: mark.midY - rail.mark.extent / 2,
                        markBottom: mark.midY + rail.mark.extent / 2, above: rail.linksAbove, below: rail.linksBelow
                    )
                    .trim(from: 0, to: segmentsDrawn)
                    .stroke(RowInk(token: HaloTokens.Color.ink3), lineWidth: 1)
                    .opacity(segmentsOpacity)
                }
                .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .listRowInsets(LedgerInsets.row)
        .listRowSeparatorTint(HaloTokens.Color.rule.color)
        .ledgerRuleInset()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityActions {
            if let copy { Button("Copy", action: copy) }
        }
        .onChange(of: motionKey, initial: true) { startMotion() }
    }

    private var titleStyle: TypeStyle {
        excerptTitle ? HaloTokens.Typography.body : HaloTokens.Typography.headline
    }

    private var titleStack: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            Text(onSelection(title))
                .haloTextStyle(titleStyle)
                .foregroundStyle(RowInk(token: titleInk))
                .lineLimit(excerptTitle ? 2 : 1)
                .truncationMode(.tail)
            switch caption {
            case .text(let text):
                Text(text)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                    .lineLimit(1)
            case .excerpt(let excerpt):
                Text(onSelection(excerpt))
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                    .lineLimit(2)
            case nil:
                EmptyView()
            }
        }
        .layoutPriority(1)
    }

    // MARK: Rail motion (D8)

    /// What starts a motion: an arrival, or a draw-in delay handed to the row.
    private struct MotionKey: Equatable {
        let arriving: Bool
        let drawInDelay: TimeInterval?
    }

    private var motionKey: MotionKey { MotionKey(arriving: arriving, drawInDelay: drawInDelay) }

    /// The row is in a motion: a rail row that arrives, or draws in without Reduce Motion. Every other row is drawn
    /// at once, whatever its motion state, so a row scrolled back into view never animates.
    private var inMotion: Bool {
        rail != nil && (arriving || (drawInDelay != nil && !reduceMotion))
    }

    /// An arrival without Reduce Motion: the rail extends and the mark scales in.
    private var extends: Bool { inMotion && arriving && !reduceMotion }
    private var scales: Bool { extends }
    private var textOpacity: Double { !inMotion || textShown ? 1 : 0 }
    private var segmentsDrawn: CGFloat { extends ? extended : 1 }
    /// The segments fade with the mark on a draw-in and a Reduce Motion arrival; an arrival trims them instead.
    private var segmentsOpacity: Double { !inMotion || extends || markShown ? 1 : 0 }

    private func startMotion() {
        guard inMotion else { return }
        if arriving {
            for step in RailMotion.arrival(reduceMotion: reduceMotion) {
                withAnimation(RailMotion.enter(duration: step.duration).delay(step.start)) {
                    switch step.phase {
                    case .extend: extended = 1
                    case .mark: markShown = true
                    case .text: textShown = true
                    case .fade:
                        markShown = true
                        textShown = true
                    }
                }
            }
        } else if let drawInDelay {
            withAnimation(RailMotion.enter(duration: HaloTokens.Motion.quick).delay(drawInDelay)) {
                markShown = true
                textShown = true
            }
        }
    }

    /// Copy, or the Writing motion while a transcription runs, in a slot every row reserves.
    @ViewBuilder private var trailingSlot: some View {
        ZStack {
            if transcribing {
                TranscribingMark(size: 16)
            } else if let copy {
                let shown = hovering || onGraphite
                Button(action: copy) {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                }
                .buttonStyle(.borderless)
                .help("Copy")
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .animation(
                    systemReduceMotion
                        ? .linear(duration: HaloTokens.Motion.reduceMotionFade)
                        : .easeInOut(duration: HaloTokens.Motion.quick),
                    value: shown)
            }
        }
        .frame(width: Self.trailingSlot, alignment: .trailing)
    }

    /// On the graphite selection a matched run's own ink gives way to the row's `onGraphite`.
    private func onSelection(_ text: AttributedString) -> AttributedString {
        guard onGraphite else { return text }
        var text = text
        text.foregroundColor = nil
        return text
    }
}

/// The ledger's right-hand column: the length in Martian Mono ink-2 on the title's line, and under it the marker with
/// its status glyph or the fineness, in caption ink-3. Right-aligned, so lengths and states form one column.
struct LedgerColumn: View {
    let ledger: DictationLedger

    var body: some View {
        VStack(alignment: .trailing, spacing: HaloTokens.Spacing.xxs) {
            Text(ledger.length ?? " ")
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .monospacedDigit()
                .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
            if let marker = ledger.marker {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xxs) {
                    StatusGlyph(marker.status)
                    Text(marker.title)
                }
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(RowInk(token: HaloTokens.Color.ink3))
            } else if let fineness = ledger.fineness {
                Text(fineness)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink3))
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// Copy for a dictation row, which has text to copy; nil for other kinds.
@MainActor func copyAction(_ kind: ItemKind, _ id: String, actions: LibraryActions) -> (@MainActor () -> Void)? {
    guard kind == .dictation else { return nil }
    return { actions.copyDictations([id]) }
}

/// The 20 pt content inset on both sides of a ledger row.
enum LedgerInsets {
    static let row = EdgeInsets(
        top: 0, leading: HaloTokens.Layout.contentInset, bottom: 0, trailing: HaloTokens.Layout.contentInset)
}

extension View {
    /// Ends the row's rule at the trailing content inset, as it starts at the leading one, so no rule runs into
    /// the window's edge.
    func ledgerRuleInset() -> some View {
        alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
    }

    /// One scroll view that fills the column: no list background of its own, `ground` under the floating sidebar
    /// and the toolbar, and no band (fix-main-window-chrome D2 and D3).
    func libraryListChrome() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            .ledgerSelection()
    }
}

/// Opens the first row of a double click or Return that can open (D3).
@MainActor func openFirst(_ ids: Set<String>, state: inout LibraryWindowState, canOpen: (LibraryRoute) -> Bool) {
    let ordered = state.visibleRowIDs.filter(ids.contains)
    guard
        let route = (ordered.isEmpty ? Array(ids) : ordered).compactMap(LibraryWindowState.route(rowID:))
            .first(where: canOpen)
    else { return }
    state.open(route)
}

/// Edit › Copy on the selection: the dictations' text, in row order (D3). The App writes the pasteboard after the
/// store answers, so the empty provider list here never races it.
@MainActor func copySelection(state: LibraryWindowState, actions: LibraryActions) -> [NSItemProvider] {
    let ids = state.selectedDictationIDs
    if !ids.isEmpty { actions.copyDictations(ids) }
    return []
}

/// The row context menu (D3, D6): Open and Copy, then the note actions only when Notes ship. A note action is
/// disabled for a selection with no note, which is a transient state.
struct RowMenu: View {
    let ids: Set<String>
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool

    var body: some View {
        let ordered = state.visibleRowIDs.filter(ids.contains).compactMap(LibraryWindowState.route(rowID:))
        let dictations = ordered.compactMap { route -> String? in
            guard case .item(.dictation, let id) = route else { return nil }
            return id
        }
        let notes = ordered.compactMap { route -> String? in
            guard case .item(.note, let id) = route else { return nil }
            return id
        }
        if let first = ordered.first(where: canOpen) {
            Button("Open") { state.open(first) }
        }
        if !dictations.isEmpty {
            Button("Copy") { actions.copyDictations(dictations) }
        }
        if state.registry.showsNoteActions {
            Divider()
            Button("Move to Folder…") { state.sheet = .moveToFolder(noteIDs: notes) }
                .disabled(notes.isEmpty)
            Button("Tags…") { state.sheet = .tags(noteIDs: notes) }
                .disabled(notes.isEmpty)
            Divider()
            Button("Move to Trash") { actions.moveToTrash(notes) }
                .disabled(notes.isEmpty)
        }
    }
}

/// The toolbar Organize menu, built only when Notes ship (D2, D6).
struct OrganizeMenu: View {
    @Binding var state: LibraryWindowState

    var body: some View {
        let notes = state.selectedNoteIDs
        Menu {
            Button("Move to Folder…") { state.sheet = .moveToFolder(noteIDs: notes) }
                .disabled(notes.isEmpty)
            Button("Tags…") { state.sheet = .tags(noteIDs: notes) }
                .disabled(notes.isEmpty)
            Divider()
            Button("New Folder…") { state.sheet = .newFolder(parentID: nil) }
        } label: {
            Label("Organize", systemImage: "folder.badge.gearshape")
        }
        .help("Organize")
    }
}

/// List (design.md D6): a sortable, multi-select `Table` with Title and Created; Kind only when the section shows
/// more than one kind (a column repeating one word is clutter, D2); Details (a dictation's app, length and marker)
/// when it shows dictations; Folder and Tags when Notes ship. Cell words turn `onGraphite` on the focused selection
/// (`RowInk`); the selection is drawn with tokens (`ledgerSelection`), as Timeline's is. The table owns its scroll view; the Lens bar is pinned above its header with a hard scroll edge.
struct LibraryTableView: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool

    var body: some View {
        let showsNotes = state.registry.showsNoteActions
        let kinds = state.currentKinds.intersection(state.registry.kinds(in: state.section))
        let selection = state.selection
        Table(of: ListRow.self, selection: $state.selection, sortOrder: sortOrder) {
            TableColumn("Title", value: \.title) { row in
                Text(row.title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink))
                    .lineLimit(1)
                    .accessibilityLabel(row.accessibilityLabel)
                    .ledgerRow(selected: selection.contains(row.id))
            }
            .width(min: 120, ideal: 196)
            if kinds.count > 1 {
                TableColumn("Kind") { row in
                    Text(row.kindTitle)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .ledgerRow(selected: selection.contains(row.id))
                }
                .width(min: 56, ideal: 64)
            }
            if kinds.contains(.dictation) {
                TableColumn("Details") { row in
                    Text(row.details)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .lineLimit(1)
                        .ledgerRow(selected: selection.contains(row.id))
                }
                .width(min: 90, ideal: 120)
            }
            TableColumn("Created", value: \.createdAt) { row in
                ZStack(alignment: .leading) {
                    Text(row.created)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .monospacedDigit()
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .opacity(state.copied.contains(row.id) ? 0 : 1)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .opacity(state.copied.contains(row.id) ? 1 : 0)
                }
                .animation(.easeInOut(duration: HaloTokens.Motion.quick), value: state.copied.contains(row.id))
                .ledgerRow(selected: selection.contains(row.id))
            }
            .width(min: 140, ideal: 140)
            if showsNotes {
                TableColumn("Folder") { row in
                    Text(row.folder)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .lineLimit(1)
                        .ledgerRow(selected: selection.contains(row.id))
                }
                .width(min: 64, ideal: 72)
                TableColumn("Tags") { row in
                    Text(row.tags)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .lineLimit(1)
                        .ledgerRow(selected: selection.contains(row.id))
                }
                .width(min: 64, ideal: 88)
            }
        } rows: {
            ForEach(state.listRows) { row in
                TableRow(row)
                    .draggable(row.id)
            }
        }
        // Rows sit on `ground` as Timeline's do: no alternating stripes of the table's own, which started flat at the
        // floating sidebar's edge in another fill (fix-main-window-chrome D2).
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .ledgerSelection()
        .scrollEdgeEffectStyle(.hard, for: .top)
        .safeAreaInset(edge: .top, spacing: 0) { LensBar(state: $state) }
        .contextMenu(forSelectionType: String.self) { ids in
            RowMenu(ids: ids, state: $state, actions: actions, canOpen: canOpen)
        } primaryAction: { ids in
            openFirst(ids, state: &state, canOpen: canOpen)
        }
        .onCopyCommand { copySelection(state: state, actions: actions) }
    }

    /// The table's sort as `ListSort`: Title or Created, either way.
    private var sortOrder: Binding<[KeyPathComparator<ListRow>]> {
        Binding(
            get: {
                let order: SortOrder = state.listSort.ascending ? .forward : .reverse
                switch state.listSort.key {
                case .title: return [KeyPathComparator(\ListRow.title, order: order)]
                case .created: return [KeyPathComparator(\ListRow.createdAt, order: order)]
                }
            },
            set: { comparators in
                guard let first = comparators.first else { return }
                let key: ListSort.Key = first.keyPath == \ListRow.title ? .title : .created
                state.listSort = ListSort(key: key, ascending: first.order == .forward)
            })
    }
}

/// The Lens bar (D5): the range menu, the tag tokens and Home's kinds menu (each only when it can act, D2), Clear
/// when the Lens is not All time with no tags, and, trailing, Now while the Timeline draws the now line off screen
/// (improve-timeline D9), so it never shows where it cannot act. A pinned row on opaque `ground`, never glass.
struct LensBar: View {
    @Binding var state: LibraryWindowState
    /// The rail's now line is in view: Now would do nothing, so it hides.
    var nowOnScreen = false
    @State private var customShown = false

    var body: some View {
        let calendar = state.calendar
        let now = state.now
        HStack(spacing: HaloTokens.Spacing.md) {
            Menu {
                ForEach(LensRangeOption.allCases, id: \.self) { option in
                    Button {
                        choose(option)
                    } label: {
                        if option == LensRangeOption.option(for: state.lens.range, now: now, calendar: calendar) {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                Label(rangeTitle, systemImage: "calendar")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Range")
            .popover(isPresented: $customShown, arrowEdge: .bottom) {
                CustomRangePopover(
                    initial: CustomRange(
                        from: state.lens.range?.start ?? now,
                        to: state.lens.range.map { $0.end.addingTimeInterval(-1) } ?? now),
                    calendar: calendar
                ) { range in
                    customShown = false
                    if let range { state.lens.range = range }
                }
            }
            if state.registry.showsTagLens(hasTags: !state.snapshot.tags.isEmpty) {
                TagLens(state: $state)
            }
            if state.section == .home && state.registry.showsKindsMenu {
                Picker(
                    "Kinds",
                    selection: Binding(
                        get: { state.kinds.option(in: .home, registry: state.registry) },
                        set: { state.kinds.choose($0, in: .home) })
                ) {
                    ForEach(KindSelection.options(registry: state.registry), id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            Spacer(minLength: 0)
            if state.lens.showsClear {
                Button("Clear") {
                    state.lens.range = nil
                    state.lens.tagPaths = []
                }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
            }
            if state.timelineShowsNow && !nowOnScreen {
                // "Now", not "Today": the range menu beside it already offers a Today range (improve-timeline D9).
                // Bordered like the Calendar's Today, the other way back to the present; trailing, so Clear never
                // moves when it shows or hides.
                Button("Now") { state.scrollTimelineToNow() }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .help("Scroll to Now")
                    .accessibilityLabel("Scroll to Now")
            }
        }
        .haloTextStyle(HaloTokens.Typography.body)
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HaloTokens.Color.ground.color)
    }

    /// The menu's label: the preset's name, or the custom range's days ("1 to 7 December").
    private var rangeTitle: String {
        let option = LensRangeOption.option(for: state.lens.range, now: state.now, calendar: state.calendar)
        guard option == .custom, let range = state.lens.range else { return option.title }
        let phrase = LibraryFormat.rangePhrase(range, calendar: state.calendar, now: state.now)
        return String(phrase.drop { $0 != " " }.dropFirst())
    }

    private func choose(_ option: LensRangeOption) {
        if option == .custom {
            customShown = true
        } else {
            state.lens.range = option.interval(now: state.now, calendar: state.calendar)
        }
    }
}

/// The Lens tag tokens (sm radius 4) and the menu that adds one. Shown only with Tags and at least one tag (D2).
private struct TagLens: View {
    @Binding var state: LibraryWindowState

    var body: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            ForEach(state.lens.tagPaths.sorted(), id: \.self) { path in
                HStack(spacing: HaloTokens.Spacing.xxs) {
                    Text("#" + path)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    Button {
                        state.lens.tagPaths.remove(path)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove #\(path) from the Lens")
                }
                .padding(.horizontal, HaloTokens.Spacing.sm)
                .padding(.vertical, HaloTokens.Spacing.xxs)
                .background(
                    HaloTokens.Color.sunken.color,
                    in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous))
            }
            Menu {
                ForEach(state.snapshot.tags.map(\.path).sorted(), id: \.self) { path in
                    Button("#" + path) { state.lens.tagPaths.insert(path) }
                        .disabled(state.lens.tagPaths.contains(path))
                }
            } label: {
                Label("Tag", systemImage: "number")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Filter by tag")
        }
    }
}

/// Custom… (D5): From and To in stepper fields, an inline error when To is before From, Cancel and Apply.
public struct CustomRangePopover: View {
    @State private var range: CustomRange
    private let calendar: Calendar
    private let done: @MainActor (DateInterval?) -> Void

    /// `done` receives the interval on Apply and nil on Cancel.
    public init(initial: CustomRange, calendar: Calendar, done: @escaping @MainActor (DateInterval?) -> Void) {
        _range = State(initialValue: initial)
        self.calendar = calendar
        self.done = done
    }

    public var body: some View {
        let error = range.error(calendar: calendar)
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text("Custom range")
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Grid(alignment: .leading, horizontalSpacing: HaloTokens.Spacing.md, verticalSpacing: HaloTokens.Spacing.sm)
            {
                GridRow {
                    Text("From")
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    DateField(label: "From", date: $range.from)
                }
                GridRow {
                    Text("To")
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    DateField(label: "To", date: $range.to)
                }
            }
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            InlineError(message: error)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                Button("Apply") { done(range.interval(calendar: calendar)) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary))
                    .disabled(error != nil)
            }
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(width: 300)
        .background(HaloTokens.Color.surface.color)
    }
}

/// A date field with a visible boundary (DESIGN.md Inputs: a field's edge meets 3:1): the system's stepper field,
/// whose bezel does, where the plain field style draws a borderless well (1.77:1 light, 2.32:1 dark).
private struct DateField: View {
    let label: String
    @Binding var date: Date

    var body: some View {
        DatePicker(label, selection: $date, displayedComponents: .date)
            .labelsHidden()
            .datePickerStyle(.stepperField)
    }
}

/// The one-line error under a field (DESIGN.md Inputs): the error glyph and the message in caption. Nothing when
/// there is no error, so the layout does not jump the default button around.
struct InlineError: View {
    let message: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(HaloTokens.Color.error.color)
                .accessibilityHidden(true)
            Text(message ?? " ")
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .opacity(message == nil ? 0 : 1)
        .accessibilityHidden(message == nil)
    }
}
