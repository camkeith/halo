import AppKit
import HaloCore
import HaloNotes
import Observation
import SwiftUI

/// Something the note's plus button can insert (add-small-requests D3): a note as `[[Title]]` or as a link to its id,
/// a meeting as a link that opens it in Halo, a dictation as its words, or a component of the catalog from the Blocks
/// section (add-notes-live-editing D2).
public struct InsertItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case note, meeting, dictation
        /// A catalog component; `itemID` is its raw value. Never asked of the library.
        case block

        public var symbol: String {
            switch self {
            case .note: "note.text"
            case .meeting: "video"
            case .dictation: "mic"
            case .block: "square.grid.2x2"
            }
        }

        /// What choosing one does, read by VoiceOver.
        var hint: String {
            switch self {
            case .note, .meeting: "Inserts a link"
            case .dictation: "Inserts its words"
            case .block: "Inserts it at the caret"
            }
        }
    }

    public var kind: Kind
    public var itemID: String
    public var title: String
    /// When it was made: "Today 14:02".
    public var detail: String

    public var id: String { "\(kind.rawValue):\(itemID)" }
    /// What VoiceOver says for the row.
    var spoken: String {
        if let component { return component.plainTitle + ", block" }
        return "\(title), \(kind.rawValue), \(detail)"
    }
    /// The catalog component of a Blocks row.
    public var component: NoteComponent? { kind == .block ? NoteComponent(rawValue: itemID) : nil }
    /// The row's symbol: the component's own for a Blocks row.
    var symbol: String { component?.symbol ?? kind.symbol }

    /// The Blocks row for `component`.
    public static func block(_ component: NoteComponent) -> InsertItem {
        InsertItem(kind: .block, itemID: component.rawValue, title: component.menuTitle, detail: component.help ?? "")
    }

    public init(kind: Kind, itemID: String, title: String, detail: String) {
        self.kind = kind
        self.itemID = itemID
        self.title = title
        self.detail = detail
    }

    /// `[[Title]]` when that reads back as one link to exactly this title. Titles are unrestricted (an import keeps
    /// the file's name), and one with `[`, `]`, `|` or `#`, a `.md` ending or no words would end early or name another
    /// note, so those link to the note itself with `link(title:url:)`.
    public static func noteLink(title: String, url: String) -> String {
        let text = "[[\(oneLine(title))]]"
        let links = HaloMarkdown.parse(text).links
        guard links.count == 1, let link = links.first, link.kind == .link, link.syntax == .wikilink,
            link.range == NSRange(location: 0, length: text.utf16.count), link.anchor == nil, link.display == nil,
            link.targetKey == TitleKey.make(title),
            // A backtick can pair with one elsewhere on the line.
            !title.contains("`")
        else { return self.link(title: title, url: url) }
        return text
    }

    /// `[Title](url)` on one line, with the title escaped so nothing in it can end the link.
    public static func link(title: String, url: String) -> String {
        let line = oneLine(title)
        var text = ""
        for character in line {
            if "\\[]`*_<".contains(character) { text.append("\\") }
            text.append(character)
        }
        return "[\(text.isEmpty ? "Untitled" : text)](\(url))"
    }

    private static func oneLine(_ title: String) -> String {
        title.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// A titled run of rows: Related to This Note, Recent, or Results.
public struct InsertSection: Equatable, Sendable {
    public var title: String
    public var items: [InsertItem]

    public init(title: String, items: [InsertItem]) {
        self.title = title
        self.items = items
    }
}

/// The picker's filter.
public enum InsertFilter: String, CaseIterable, Sendable {
    case all = "All"
    case notes = "Notes"
    case meetings = "Meetings"
    case dictations = "Dictations"

    /// The library kinds this segment asks for; Blocks rows come from the catalog, not the library.
    public var kinds: Set<InsertItem.Kind> {
        switch self {
        case .all: [.note, .meeting, .dictation]
        case .notes: [.note]
        case .meetings: [.meeting]
        case .dictations: [.dictation]
        }
    }
}

/// The picker's state: what was typed, the rows and the row the arrow keys chose. The App reads the library. The rows
/// can still answer an earlier search, so Return goes through `choose`.
@MainActor @Observable public final class InsertPickerModel {
    /// What the rows answer.
    struct Read: Equatable {
        var query: String
        var filter: InsertFilter
    }

    public var query = "" { didSet { if query != oldValue { searchChanged() } } }
    public var filter: InsertFilter = .all { didSet { if filter != oldValue { searchChanged() } } }
    /// Where the caret is, for design D2 "Where a block can go": Blocks lists only what goes there.
    public var blockRegion: BlockEdits.Region = .body
    /// False in Reading: the Blocks rows show, disabled.
    public var blocksEnabled = true
    public static let blocksTitle = "Blocks"
    public private(set) var sections: [InsertSection] = []
    public private(set) var selectedID: String?
    public private(set) var hasLoaded = false
    /// Tells VoiceOver what the arrow keys chose; tests record it.
    @ObservationIgnored public var announce: @MainActor (String) -> Void = {
        AccessibilityNotification.Announcement($0).post()
    }
    @ObservationIgnored private var shown: Read?
    /// The arrow keys moved since this search was typed.
    @ObservationIgnored private var moved = false
    /// A Return that came before its search's rows.
    @ObservationIgnored private var waiting: (@MainActor (InsertItem) -> Void)?
    @ObservationIgnored private let load: @MainActor (_ query: String, Set<InsertItem.Kind>) async -> [InsertSection]

    public init(load: @escaping @MainActor (_ query: String, Set<InsertItem.Kind>) async -> [InsertSection]) {
        self.load = load
    }

    public var rows: [InsertItem] { sections.flatMap(\.items) }
    public var selected: InsertItem? { rows.first { $0.id == selectedID } }
    var read: Read { Read(query: query.trimmingCharacters(in: .whitespacesAndNewlines), filter: filter) }

    /// Reads the rows for the query and filter; a newer read cancels this one. The first row is selected, unless the
    /// arrow keys chose one that is still there since this search was typed.
    public func reload() async {
        let read = self.read
        let found = await load(read.query, read.filter.kinds)
        guard !Task.isCancelled, read == self.read else { return }
        sections = ([blocks(for: read)] + found).filter { !$0.items.isEmpty }
        shown = read
        hasLoaded = true
        let insert = waiting
        waiting = nil
        // A Return that meant a chosen row inserts no other one.
        let isGone = moved && selected == nil
        if !moved || isGone { selectedID = rows.first?.id }
        if !isGone, let selected, isEnabled(selected) { insert?(selected) }
    }

    /// The Blocks section (add-notes-live-editing D2): the catalog in the All segment only, filtered by the search
    /// field as "/" filters it, without what cannot go at the caret.
    func blocks(for read: Read) -> InsertSection {
        guard read.filter == .all else { return InsertSection(title: Self.blocksTitle, items: []) }
        let components = SlashCommand.matching(read.query).compactMap { command -> NoteComponent? in
            guard case .component(let component) = command, component.isAvailable(in: blockRegion) else { return nil }
            return component
        }
        return InsertSection(title: Self.blocksTitle, items: components.map(InsertItem.block))
    }

    /// Whether a row can be inserted now: a Blocks row only while blocks are enabled; a library row writes a link
    /// or words, which front matter and code cannot hold (design D2 "Where a block can go").
    public func isEnabled(_ item: InsertItem) -> Bool {
        item.kind == .block ? blocksEnabled : blockRegion != .frontMatter && blockRegion != .codeBlock
    }

    /// Why a library row is off where the caret is, the first sentence alone, since the "+" does not list it.
    func help(_ item: InsertItem) -> String? {
        isEnabled(item) ? nil : NoteComponent.unavailableHelp(in: blockRegion, plusListsIt: false)?.accessibility
    }

    /// Choose Image or PDF…: a block, so only where Image or PDF… goes (design D2).
    public var canChooseFile: Bool { blocksEnabled && NoteComponent.imageOrPDF.isAvailable(in: blockRegion) }

    /// Why Choose Image or PDF… is off: both sentences in the tooltip, since the "+" lists Image or PDF….
    var chooseFileHelp: (tooltip: String, accessibility: String)? {
        NoteComponent.imageOrPDF.unavailableHelp(in: blockRegion, plusListsIt: true)
    }

    private func searchChanged() {
        moved = false
        waiting = nil
    }

    /// Return: inserts the selected row, once the rows answer what is typed. More typing takes the Return back.
    func choose(_ insert: @escaping @MainActor (InsertItem) -> Void) {
        guard shown == read else {
            waiting = insert
            return
        }
        if let selected, isEnabled(selected) { insert(selected) }
    }

    public func moveSelection(by delta: Int) {
        let rows = self.rows
        guard !rows.isEmpty else { return }
        moved = true
        let index = rows.firstIndex { $0.id == selectedID } ?? (delta > 0 ? -1 : rows.count)
        let row = rows[min(max(index + delta, 0), rows.count - 1)]
        selectedID = row.id
        announce(row.spoken)
    }

    var emptyMessage: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Nothing here yet" : "No matches. Try fewer words."
    }
}

/// The plus button's popover: a search field, a kind filter, the rows, and Choose Image or PDF. Arrow keys move,
/// Return inserts and Escape closes.
public struct InsertPicker: View {
    public static let title = "Insert"
    public static let help = "Insert a note, meeting, dictation or file"
    public static let chooseFile = "Choose Image or PDF\u{2026}"
    static let prompt = "Search notes, meetings and dictations"
    private static let width: CGFloat = 380
    private static let listHeight: CGFloat = 320

    @Bindable private var model: InsertPickerModel
    @FocusState private var fieldFocused: Bool
    private let insert: @MainActor (InsertItem) -> Void
    private let chooseFile: @MainActor () -> Void

    public init(
        model: InsertPickerModel, insert: @escaping @MainActor (InsertItem) -> Void,
        chooseFile: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.insert = insert
        self.chooseFile = chooseFile
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityHidden(true)
                TextField(
                    Self.title, text: $model.query,
                    prompt: Text(Self.prompt).foregroundStyle(HaloTokens.Color.ink3.color)
                )
                .textFieldStyle(.plain)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .focused($fieldFocused)
                .accessibilityLabel(Self.prompt)
                .onKeyPress(.upArrow) { act { model.moveSelection(by: -1) } }
                .onKeyPress(.downArrow) { act { model.moveSelection(by: 1) } }
                .onKeyPress(.return) { act { model.choose(insert) } }
            }
            .padding(HaloTokens.Spacing.md)
            Picker("Kind", selection: $model.filter) {
                ForEach(InsertFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, HaloTokens.Spacing.md)
            .padding(.bottom, HaloTokens.Spacing.sm)
            HaloTokens.Color.rule.color.frame(height: 1)
            list.frame(height: Self.listHeight)
            HaloTokens.Color.rule.color.frame(height: 1)
            Button(action: chooseFile) { Label(Self.chooseFile, systemImage: "paperclip") }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .disabled(!model.canChooseFile)
                .help(model.chooseFileHelp?.tooltip ?? "")
                .accessibilityHint(model.chooseFileHelp?.accessibility ?? "")
                .padding(HaloTokens.Spacing.md)
        }
        .frame(width: Self.width)
        .background(HaloTokens.Color.surface.color)
        .onAppear { fieldFocused = true }
        .task(id: model.read) {
            if model.hasLoaded { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            await model.reload()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.title)
    }

    @ViewBuilder private var list: some View {
        if model.rows.isEmpty {
            Text(model.hasLoaded ? model.emptyMessage : "")
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.sections, id: \.title) { section in
                            Text(section.title)
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .padding(.horizontal, HaloTokens.Spacing.md)
                                .padding(.top, HaloTokens.Spacing.sm)
                                .padding(.bottom, HaloTokens.Spacing.xs)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(section.items) { item in
                                InsertRow(item: item, selected: item.id == model.selectedID, why: model.help(item)) {
                                    insert(item)
                                }
                                .disabled(!model.isEnabled(item))
                                .id(item.id)
                            }
                        }
                    }
                    .padding(.bottom, HaloTokens.Spacing.sm)
                }
                .onChange(of: model.selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    /// Runs a key's action, except while an input method is composing: then the key belongs to it.
    private func act(_ action: () -> Void) -> KeyPress.Result {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() { return .ignored }
        action()
        return .handled
    }
}

private struct InsertRow: View {
    let item: InsertItem
    let selected: Bool
    /// Why the row is off where the caret is (design D2), shown and read instead of its title and hint.
    let why: String?
    let action: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                Image(systemName: item.symbol)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !item.detail.isEmpty {
                        Text(item.detail)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, 6)
            .background {
                if selected || hovering {
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                        .fill(HaloTokens.Color.selection.color.opacity(selected ? 1 : 0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, HaloTokens.Spacing.xs)
        .onHover { hovering = $0 }
        .help(why ?? item.title)
        .accessibilityLabel(item.spoken)
        .accessibilityHint(why ?? item.kind.hint)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
