import Foundation
import HaloCore
import HaloNotes

/// The `/` command list (design D11). Each command replaces the typed `/query` with its
/// Markdown, so the note stays plain text.
public enum SlashCommand: String, Sendable, CaseIterable {
    case heading1, heading2, heading3
    case bulletedList, numberedList, checklist
    case quote, callout, codeBlock, table, divider
    case linkToNote, insertTemplate
    case todaysDate, currentTime

    public var title: String {
        switch self {
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bulletedList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .checklist: "Checklist"
        case .quote: "Quote"
        case .callout: "Callout"
        case .codeBlock: "Code Block"
        case .table: "Table"
        case .divider: "Divider"
        case .linkToNote: "Link to Note"
        case .insertTemplate: "Insert Template\u{2026}"
        case .todaysDate: "Today's Date"
        case .currentTime: "Current Time"
        }
    }

    /// The commands whose title starts with the query, then those with a word that does, then
    /// those that contain it.
    public static func matching(_ query: String) -> [SlashCommand] {
        let key = TitleKey.make(query)
        guard !key.isEmpty else { return allCases }
        func tier(_ command: SlashCommand) -> Int? {
            let title = TitleKey.make(command.title)
            if title.hasPrefix(key) { return 0 }
            if title.split(separator: " ").contains(where: { $0.hasPrefix(key) }) { return 1 }
            return title.contains(key) ? 2 : nil
        }
        return allCases.enumerated().compactMap { index, command in tier(command).map { ($0, index, command) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    /// The Markdown that replaces `/query` in `range`, with the caret inside it. A block
    /// command typed after text on the line starts a new line.
    func edit(replacing range: NSRange, atLineStart: Bool, now: Date) -> CompletionEdit {
        let lead = atLineStart ? "" : "\n"
        func block(_ text: String, caret: Int? = nil) -> CompletionEdit {
            let full = lead + text
            let length = (full as NSString).length
            return CompletionEdit(
                range: range, text: full, caret: caret.map { $0 + (lead as NSString).length } ?? length,
                keepsOpen: false)
        }
        func inline(_ text: String) -> CompletionEdit {
            CompletionEdit(range: range, text: text, caret: (text as NSString).length, keepsOpen: false)
        }
        switch self {
        case .heading1: return block("# ")
        case .heading2: return block("## ")
        case .heading3: return block("### ")
        case .bulletedList: return block("- ")
        case .numberedList: return block("1. ")
        case .checklist: return block("- [ ] ")
        case .quote: return block("> ")
        case .callout: return block("> [!note]\n> ")
        case .codeBlock: return block("```\n\n```", caret: 4)
        case .table:
            let head = "| Column 1 | Column 2 |\n| --- | --- |\n| "
            return block(head + " |  |", caret: (head as NSString).length)
        case .divider: return atLineStart ? block("---\n") : inline("\n\n---\n")
        case .linkToNote: return inline("[[")
        case .insertTemplate:
            return CompletionEdit(range: range, text: "", caret: 0, keepsOpen: false, command: .insertTemplate)
        case .todaysDate: return inline(Self.format("YYYY-MM-DD", now))
        case .currentTime:
            return inline(MomentFormat.clockTime(date: now, calendar: .current, locale: .autoupdatingCurrent))
        }
    }

    static func format(_ pattern: String, _ date: Date) -> String {
        MomentFormat.format(pattern, date: date, calendar: .current, locale: Locale(identifier: "en_US_POSIX"))
    }
}
