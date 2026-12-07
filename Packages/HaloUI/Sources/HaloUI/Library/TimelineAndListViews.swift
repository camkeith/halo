import SwiftUI

/// Timeline (design.md D5): the day ledger as one `List` with native selection, arrow keys, Return and
/// type-select. Day headers are plain rows (not floating section headers, which would draw a band), rows are
/// separated by rules, and the Lens bar is a pinned row inside the same scroll view. No gold. Named so SwiftUI's
/// `TimelineView` stays visible inside HaloUI.
struct LibraryTimelineView: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool

    var body: some View {
        List(selection: $state.selection) {
            ForEach(state.timelineDays) { day in
                DayHeaderRow(header: day.header, date: day.date)
                ForEach(day.rows) { row in
                    TimelineRowView(
                        time: row.time, title: AttributedString(row.title),
                        detail: row.detail.isEmpty ? nil : .facts(row.facts, row.marker),
                        copied: state.copied.contains(row.id), label: row.accessibilityLabel,
                        copy: copyAction(row.kind, row.itemID, actions: actions)
                    )
                    .tag(row.id)
                    .draggable(row.id)
                }
            }
        }
        .libraryListChrome()
        .safeAreaInset(edge: .top, spacing: 0) { LensBar(state: $state) }
        .contextMenu(forSelectionType: String.self) { ids in
            RowMenu(ids: ids, state: $state, actions: actions, canOpen: canOpen)
        } primaryAction: { ids in
            openFirst(ids, state: &state, canOpen: canOpen)
        }
        .onCopyCommand { copySelection(state: state, actions: actions) }
    }
}

/// A day header in the ledger: "Today", "Yesterday" or the weekday, then the numeric date in Martian Mono.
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
/// weekday, then the numeric date in Martian Mono.
struct DayHeaderLabel: View {
    let header: String
    let date: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Text(header)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Text(date)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .monospacedDigit()
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
    }
}

/// One ledger row, the one row grammar for every list of items (Home, folders, tags, search results and the
/// Dictations list): the start time in a Martian Mono gutter, the title on one line, and the second line (the
/// row's facts with a dictation's marker and its status glyph, or the search excerpt) when there is one. A copied
/// row's time cross-fades to a checkmark for `quick` (D3). A row that can be copied shows Copy at its trailing
/// edge while the pointer is over it or the row has the focused selection, and offers Copy to VoiceOver. The words
/// turn `onGraphite` on the focused graphite selection (`RowInk`).
struct TimelineRowView: View {
    enum Detail {
        /// The facts ("Safari · 0:07"), then the marker with its glyph.
        case facts(String, DictationMarker?)
        case excerpt(AttributedString)
    }

    let time: String
    /// Plain text, or a dictation's marked excerpt when its title would repeat the excerpt (D9).
    let title: AttributedString
    let detail: Detail?
    let copied: Bool
    let label: String
    /// True when the title is a marked excerpt: body type, so its semibold matches stand out, on up to two lines.
    var excerptTitle = false
    /// Ink-3 for a dictation with no text yet ("Audio only").
    var titleInk: ColorToken = HaloTokens.Color.ink
    /// A transcription runs: the Writing motion at the trailing edge (add-dictation-history D10).
    var transcribing = false
    var copy: (@MainActor () -> Void)?

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            ZStack(alignment: .leading) {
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
            .frame(minWidth: HaloTokens.Layout.transcriptTimestampGutter, alignment: .leading)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(onSelection(title))
                    .haloTextStyle(excerptTitle ? HaloTokens.Typography.body : HaloTokens.Typography.headline)
                    .foregroundStyle(RowInk(token: titleInk))
                    .lineLimit(excerptTitle ? 2 : 1)
                    .truncationMode(.tail)
                switch detail {
                case .facts(let facts, let marker):
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xxs) {
                        if !facts.isEmpty {
                            Text(marker == nil ? facts : facts + " \u{00B7}")
                        }
                        if let marker {
                            StatusGlyph(marker.status)
                            Text(marker.title)
                        }
                    }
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
            Spacer(minLength: 0)
            if transcribing { TranscribingMark(size: 16) }
            if let copy {
                let shown = hovering || prominence == .increased
                Button(action: copy) {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                }
                .buttonStyle(.borderless)
                .help("Copy")
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .animation(
                    reduceMotion
                        ? .linear(duration: HaloTokens.Motion.reduceMotionFade)
                        : .easeInOut(duration: HaloTokens.Motion.quick),
                    value: shown)
            }
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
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
    }

    /// On the graphite selection a matched run's own ink gives way to the row's `onGraphite`.
    private func onSelection(_ text: AttributedString) -> AttributedString {
        guard prominence == .increased else { return text }
        var text = text
        text.foregroundColor = nil
        return text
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
/// (`RowInk`). The table owns its scroll view; the Lens bar is pinned above its header with a hard scroll edge.
struct LibraryTableView: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool

    var body: some View {
        let showsNotes = state.registry.showsNoteActions
        let kinds = state.currentKinds.intersection(state.registry.kinds(in: state.section))
        Table(of: ListRow.self, selection: $state.selection, sortOrder: sortOrder) {
            TableColumn("Title", value: \.title) { row in
                Text(row.title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(RowInk(token: HaloTokens.Color.ink))
                    .lineLimit(1)
                    .accessibilityLabel(row.accessibilityLabel)
            }
            .width(min: 120, ideal: 196)
            if kinds.count > 1 {
                TableColumn("Kind") { row in
                    Text(row.kindTitle)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                }
                .width(min: 56, ideal: 64)
            }
            if kinds.contains(.dictation) {
                TableColumn("Details") { row in
                    Text(row.details)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .lineLimit(1)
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
            }
            .width(min: 140, ideal: 140)
            if showsNotes {
                TableColumn("Folder") { row in
                    Text(row.folder)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .lineLimit(1)
                }
                .width(min: 64, ideal: 72)
                TableColumn("Tags") { row in
                    Text(row.tags)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
                        .lineLimit(1)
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

/// The Lens bar (D5): the range menu, the tag tokens and Home's kinds menu (each only when it can act, D2), and
/// Clear when the Lens is not All time with no tags. A pinned row on opaque `ground`, never glass.
struct LensBar: View {
    @Binding var state: LibraryWindowState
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
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HaloTokens.Color.ink2.color)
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

/// Custom… (D5): From and To in Martian Mono, an inline error when To is before From, Cancel and Apply.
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
                    DatePicker("From", selection: $range.from, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.field)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                }
                GridRow {
                    Text("To")
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    DatePicker("To", selection: $range.to, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.field)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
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
