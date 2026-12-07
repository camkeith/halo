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
                        time: row.time, title: row.title, detail: .plain(row.detail),
                        copied: state.copied.contains(row.id), label: row.accessibilityLabel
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
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Text(header)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Text(date)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .monospacedDigit()
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .padding(.top, HaloTokens.Spacing.lg)
        .padding(.bottom, HaloTokens.Spacing.xs)
        .listRowInsets(LedgerInsets.row)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One ledger row: the start time in a 64 pt Martian Mono gutter, the title on one line, and the second line (the
/// kind, or the search excerpt). A copied row's time cross-fades to a checkmark for `quick` (D3).
struct TimelineRowView: View {
    enum Detail {
        case plain(String)
        case excerpt(AttributedString)
    }

    let time: String
    let title: String
    let detail: Detail?
    let copied: Bool
    let label: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ZStack(alignment: .leading) {
                Text(time)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .monospacedDigit()
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .opacity(copied ? 0 : 1)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .opacity(copied ? 1 : 0)
            }
            .animation(.easeInOut(duration: HaloTokens.Motion.quick), value: copied)
            .frame(width: HaloTokens.Layout.transcriptTimestampGutter, alignment: .leading)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                switch detail {
                case .plain(let text):
                    Text(text)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                case .excerpt(let excerpt):
                    Text(excerpt)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(2)
                case nil:
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
        .listRowInsets(LedgerInsets.row)
        .listRowSeparatorTint(HaloTokens.Color.rule.color)
        .ledgerRuleInset()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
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

/// List (design.md D6): a sortable, multi-select `Table` with Title, Kind and Created, plus Folder and Tags when
/// Notes ship. The table owns its scroll view; the Lens bar is pinned above its header with a hard scroll edge.
struct LibraryTableView: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool

    var body: some View {
        let showsNotes = state.registry.showsNoteActions
        Table(of: ListRow.self, selection: $state.selection, sortOrder: sortOrder) {
            TableColumn("Title", value: \.title) { row in
                Text(row.title)
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .accessibilityLabel(row.accessibilityLabel)
            }
            .width(min: 200, ideal: 360)
            TableColumn("Kind") { row in
                Text(row.kindTitle)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .width(min: 72, ideal: 88)
            TableColumn("Created", value: \.createdAt) { row in
                ZStack(alignment: .leading) {
                    Text(row.created)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .monospacedDigit()
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .opacity(state.copied.contains(row.id) ? 0 : 1)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .opacity(state.copied.contains(row.id) ? 1 : 0)
                }
                .animation(.easeInOut(duration: HaloTokens.Motion.quick), value: state.copied.contains(row.id))
            }
            .width(min: 150, ideal: 170)
            if showsNotes {
                TableColumn("Folder") { row in
                    Text(row.folder)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                }
                .width(min: 80, ideal: 120)
                TableColumn("Tags") { row in
                    Text(row.tags)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .lineLimit(1)
                }
                .width(min: 80, ideal: 140)
            }
        } rows: {
            ForEach(state.listRows) { row in
                TableRow(row)
                    .draggable(row.id)
            }
        }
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
