import Foundation
import HaloCore
import HaloNotes

/// The `/` command list (add-notes-live-editing D2): a view over the component catalog, then Insert Template….
/// Today's Date and Current Time replace the typed `/query` with their text; every other component is written by
/// the text view through `BlockEdits` (and its chooser first, when it has one), so the note stays plain Markdown.
public enum SlashCommand: Hashable, Sendable {
    case component(NoteComponent)
    case insertTemplate

    public static var allCases: [SlashCommand] {
        NoteComponent.allCases.map(SlashCommand.component)
            + NoteComponent.surfaceExtras(.slash).map { _ in SlashCommand.insertTemplate }
    }

    public var title: String {
        switch self {
        case .component(let component): component.title
        case .insertTemplate: "Insert Template\u{2026}"
        }
    }

    public var symbol: String {
        switch self {
        case .component(let component): component.symbol
        case .insertTemplate: "doc.on.doc"
        }
    }

    public var chord: KeyChord? {
        if case .component(let component) = self { component.chord } else { nil }
    }

    public var help: String? {
        if case .component(let component) = self { component.help } else { nil }
    }

    /// The commands whose title starts with the query, then those with a word that does, then those that contain
    /// it. In a table row only the inline items are listed (design D2 "Where a block can go").
    public static func matching(_ query: String, inTableRow: Bool = false) -> [SlashCommand] {
        let commands = allCases.filter { command in
            guard inTableRow else { return true }
            if case .component(let component) = command { return component.isAvailable(in: .table) }
            return false
        }
        let key = TitleKey.make(query)
        guard !key.isEmpty else { return commands }
        func tier(_ command: SlashCommand) -> Int? {
            let title = TitleKey.make(command.title)
            if title.hasPrefix(key) { return 0 }
            if title.split(separator: " ").contains(where: { $0.hasPrefix(key) }) { return 1 }
            return title.contains(key) ? 2 : nil
        }
        return commands.enumerated().compactMap { index, command in tier(command).map { ($0, index, command) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    /// The edit that answers Return on this row in `range` (the `/query`): text for Today's Date and Current Time,
    /// else a request the text view carries out (the component, or Insert Template… after removing the query).
    func edit(replacing range: NSRange, now: Date) -> CompletionEdit {
        switch self {
        case .insertTemplate:
            return CompletionEdit(range: range, text: "", caret: 0, keepsOpen: false, command: .insertTemplate)
        case .component(let component):
            if component.chooser == nil, let text = component.inlineText(nil, now: now) {
                return CompletionEdit(range: range, text: text, caret: (text as NSString).length, keepsOpen: false)
            }
            return CompletionEdit(range: range, text: "", caret: 0, keepsOpen: false, component: component)
        }
    }
}
