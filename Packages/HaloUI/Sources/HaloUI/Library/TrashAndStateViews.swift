import SwiftUI

/// Trash: newest trash first, the title over the kind, "Trashed <date>" and when Halo erases the item. A meeting keeps
/// its audio in Trash and Restore returns it (add-meeting-capture D6).
/// Restore, Delete Now… and Empty Trash… from the context menu; Restore and Empty Trash… from the toolbar; Delete
/// Now… also on the Delete key. Empty: "Trash is
/// empty" with no button, because there is nothing to act on.
struct TrashView: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    @State private var hoveredRowID: String?

    static func restoreTitle(_ rows: [TrashRowState]) -> String {
        guard !rows.isEmpty else { return "Restore" }
        return rows.allSatisfy(\.kind.usesPutBack) ? "Put Back" : "Restore"
    }

    var body: some View {
        let rows = state.trashRows
        if rows.isEmpty {
            let copy = EmptyStateCopy.section(.trash, registry: state.registry, keyName: state.dictationKeyName)
            EmptyStateView(title: copy.title, sentence: copy.sentence)
        } else {
            List(selection: $state.selection) {
                ForEach(rows) { row in
                    TrashRow(row: row)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hoveredRowID = row.id } else if hoveredRowID == row.id { hoveredRowID = nil }
                        }
                        .ledgerRow(selected: state.selection.contains(row.id))
                        .tag(row.id)
                }
            }
            .libraryListChrome(hoveredRow: rows.firstIndex { $0.id == hoveredRowID })
            .contextMenu(forSelectionType: String.self) { ids in
                let rows = state.restorableTrashRows(in: ids)
                if !rows.isEmpty {
                    Button(Self.restoreTitle(rows)) { actions.restore(rows.map(\.id)) }
                }
                if rows.count == 1, let row = rows.first {
                    Button("Delete Now…") { state.alert = .deleteNow(id: row.itemID, kind: row.kind) }
                }
                if state.allowsEmptyTrash {
                    Divider()
                    Button("Empty Trash…") { state.alert = .emptyTrash }
                }
            }
            .onKeyPress(phases: .down) { press in
                // AppKit's table can send backward Delete as DEL.
                let isDelete = press.key == .delete || press.key == .deleteForward || press.characters == "\u{7F}"
                let plain = press.modifiers.intersection([.command, .shift, .option, .control]).isEmpty
                guard isDelete, plain, state.alert == nil, state.selection.count == 1,
                    let rowID = state.selection.first,
                    let row = state.trashRows.first(where: { $0.id == rowID })
                else { return .ignored }
                state.alert = .deleteNow(id: row.itemID, kind: row.kind)
                return .handled
            }
        }
    }
}

/// Trash's toolbar actions: Put Back acts on the selection; Empty Trash… on everything, as a text button as in Finder,
/// so it never sits as a second trash glyph beside another. Delete Now… is in the row menu and on the Delete key.
struct TrashToolbar: ToolbarContent {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions

    var body: some ToolbarContent {
        let rows = state.restorableTrashRows(in: state.selection)
        let restoreTitle = TrashView.restoreTitle(rows)
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                actions.restore(rows.map(\.id))
            } label: {
                Label(restoreTitle, systemImage: "arrow.uturn.backward")
            }
            .help(restoreTitle)
            .disabled(rows.isEmpty)
            Button {
                state.alert = .emptyTrash
            } label: {
                Label("Empty Trash…", systemImage: "trash")
                    .labelStyle(.titleOnly)
            }
            .help("Erase everything in the Trash")
            .disabled(!state.allowsEmptyTrash)
        }
    }
}

private struct TrashRow: View {
    let row: TrashRowState

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            Text(row.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(RowInk(token: HaloTokens.Color.ink))
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                Text(row.kind.title)
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                    Text("Trashed")
                    Text(row.trashedDate)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .monospacedDigit()
                }
                Text(row.erasedText)
            }
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(RowInk(token: HaloTokens.Color.ink2))
            .lineLimit(1)
        }
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(LedgerInsets.row)
        .listRowSeparatorTint(HaloTokens.Color.rule.color)
        .ledgerRuleInset()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }
}

/// "Couldn't open your library" (D20): the Touchstone empty-state form with one action, Try Again.
public struct LibraryUnavailableView: View {
    private let copy: EmptyStateCopy
    private let tryAgain: @MainActor () -> Void

    public init(copy: EmptyStateCopy, tryAgain: @escaping @MainActor () -> Void) {
        self.copy = copy
        self.tryAgain = tryAgain
    }

    public var body: some View {
        EmptyStateView(title: copy.title, sentence: copy.sentence, actionTitle: copy.action?.title, action: tryAgain)
    }
}

/// Skeleton rows after the first 300 ms of a load (D20): rule lines with `sunken` blocks where the time and the
/// title will be. Still: no shimmer and no spinner.
struct SkeletonRows: View {
    private static let widths: [CGFloat] = [0.62, 0.48, 0.71, 0.55, 0.66, 0.42, 0.58, 0.5]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.widths.indices, id: \.self) { index in
                    HStack(alignment: .top, spacing: 0) {
                        block(width: 40, height: 11)
                            .frame(width: HaloTokens.Layout.transcriptTimestampGutter, alignment: .leading)
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                            GeometryReader { proxy in
                                block(width: proxy.size.width * Self.widths[index], height: 13)
                            }
                            .frame(height: 13)
                            block(width: 72, height: 11)
                        }
                    }
                    .padding(.vertical, HaloTokens.Spacing.md)
                    .overlay(alignment: .bottom) {
                        HaloTokens.Color.rule.color.frame(height: 1)
                    }
                }
            }
            .padding(HaloTokens.Layout.contentInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDisabled(true)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading the library")
    }

    private func block(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.xs, style: .continuous)
            .fill(HaloTokens.Color.sunken.color)
            .frame(width: width, height: height)
    }
}

/// A dictation with no owner view (D3): the preview as the Archivo title, a Martian Mono line with the kind, date
/// and time, then the text in the human reading style inside the 680 pt measure, selectable, and a Copy button.
struct LibraryItemView: View {
    let item: LibraryItem
    let text: String?
    let calendar: Calendar
    let copied: Bool
    let copy: @MainActor () -> Void

    var body: some View {
        let time = LibraryFormat.time(item.createdAt, calendar: calendar)
        let date = LibraryFormat.numericDate(item.createdAt, calendar: calendar)
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                Text(item.displayTitle)
                    .haloTextStyle(HaloTokens.Typography.titleMeeting)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("\(item.kind.title)  \(date)  \(time)")
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .monospacedDigit()
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                if let text {
                    Text(text)
                        .haloTextStyle(HaloTokens.Typography.readingHuman)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, HaloTokens.Spacing.sm)
                }
            }
            .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
            .padding(HaloTokens.Layout.contentInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(item.kind.title)
        .navigationSubtitle("\(date) \(time)")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: copy) {
                    ZStack {
                        Image(systemName: "doc.on.doc").opacity(copied ? 0 : 1)
                        Image(systemName: "checkmark").opacity(copied ? 1 : 0)
                    }
                    .animation(.easeInOut(duration: HaloTokens.Motion.quick), value: copied)
                }
                .accessibilityLabel(copied ? DictationsCopy.copied : DictationsCopy.copy)
                .help(DictationsCopy.copy)
                .disabled(text == nil)
            }
        }
    }
}
