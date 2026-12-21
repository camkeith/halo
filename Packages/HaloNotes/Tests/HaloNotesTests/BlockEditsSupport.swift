import Foundation
import HaloNotes
import Testing

/// Notation for `BlockEdits` cases: `‸` is the caret, `«` and `»` bound a selection, and in expected text
/// `T` alone on a line is the 2 by 1 table the size grid writes by default in these cases.
enum Marked {
    static let table2x1 = "| Column 1 | Column 2 |\n| --- | --- |\n|  |  |"

    /// The text without its marks, and the selection they show.
    static func parse(_ marked: String) -> (text: String, selection: NSRange) {
        var text = ""
        var start: Int?
        var end: Int?
        var length = 0
        for character in marked {
            switch character {
            case "‸":
                start = length
                end = length
            case "«":
                start = length
            case "»":
                end = length
            default:
                text.append(character)
                length += String(character).utf16.count
            }
        }
        let location = start ?? 0
        return (text, NSRange(location: location, length: (end ?? location) - location))
    }

    /// Expected text with `T` lines expanded and the caret mark placed.
    static func expand(_ expected: String, crlf: Bool = false) -> (text: String, caret: Int) {
        let lines = expected.components(separatedBy: "\n").map { line -> String in
            if line == "T" { return table2x1 }
            if line == "T‸" { return "| Column 1 | Column 2 |\n| --- | --- |\n| ‸ |  |" }
            return line
        }
        var joined = lines.joined(separator: "\n")
        if crlf { joined = joined.replacingOccurrences(of: "\n", with: "\r\n") }
        let parsed = parse(joined)
        return (parsed.text, parsed.selection.location)
    }

    /// Writes the caret into `text` at `selection`.
    static func show(_ text: String, _ selection: NSRange) -> String {
        let string = text as NSString
        guard selection.location <= string.length else { return text }
        if selection.length == 0 {
            return string.replacingCharacters(in: NSRange(location: selection.location, length: 0), with: "‸")
        }
        let end = selection.location + selection.length
        return
            (string.replacingCharacters(in: NSRange(location: end, length: 0), with: "»") as NSString)
            .replacingCharacters(in: NSRange(location: selection.location, length: 0), with: "«")
    }
}

/// The parse of a note as short lines: each block's kind and depth, and its first words, so a case can say
/// which blocks came out (`HaloMarkdown`, the CommonMark reader).
func shape(_ text: String) -> [String] {
    let document = HaloMarkdown.parse(text)
    let source = text as NSString
    return document.blocks.map { block in
        let indent = String(repeating: "  ", count: block.depth)
        let firstLine = source.substring(with: block.range).components(separatedBy: .newlines).first ?? ""
        let words = firstLine.trimmingCharacters(in: .whitespaces)
        switch block.kind {
        case .paragraph: return indent + "p " + words
        case .heading(let level): return indent + "h\(level) " + (block.headingText ?? words)
        case .list(let ordered): return indent + (ordered ? "ol" : "ul")
        case .listItem: return indent + "li " + words
        case .blockQuote: return indent + "quote"
        case .callout(let type): return indent + "callout " + type
        case .codeBlock(let fenced): return indent + (fenced ? "fence" : "indented code")
        case .table: return indent + "table"
        case .tableRow: return indent + "row"
        case .thematicBreak: return indent + "rule"
        case .frontMatter: return indent + "front matter"
        case .footnoteDefinition: return indent + "footnote"
        case .html: return indent + "html"
        }
    }
}

/// Applies a `BlockEdits` result and checks it against the expected text and caret, that only the edit's own
/// ranges changed, and that the result parses to `blocks` when given.
func expectEdit(
    _ edit: BlockEdits.Edit, from before: String, _ expected: String, blocks: [String]? = nil, crlf: Bool = false,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let (text, caret) = Marked.expand(expected, crlf: crlf)
    #expect(
        Marked.show(edit.change.text, edit.selection) == Marked.show(text, NSRange(location: caret, length: 0)),
        sourceLocation: sourceLocation)
    expectOnlyChanged(before, edit.change, sourceLocation: sourceLocation)
    if let blocks {
        #expect(shape(edit.change.text) == blocks, sourceLocation: sourceLocation)
    }
}

/// Inserts `component` from a caret surface at the marked selection and checks the result.
func expectInsert(
    _ component: BlockEdits.Component, _ marked: String, _ expected: String, blocks: [String]? = nil,
    crlf: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
) {
    let (text, selection) = Marked.parse(crlf ? marked.replacingOccurrences(of: "\n", with: "\r\n") : marked)
    let edit = BlockEdits.insert(component, in: text, selection: selection)
    expectEdit(edit, from: text, expected, blocks: blocks, crlf: crlf, sourceLocation: sourceLocation)
}

/// Inserts `component` from "/" with the query `/...` that ends at the caret, and checks the result.
func expectSlash(
    _ component: BlockEdits.Component, _ marked: String, _ expected: String, blocks: [String]? = nil,
    crlf: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
) {
    let (text, selection) = Marked.parse(crlf ? marked.replacingOccurrences(of: "\n", with: "\r\n") : marked)
    let before = (text as NSString).substring(to: selection.location)
    let slash = (before as NSString).range(of: "/", options: .backwards)
    let query = NSRange(location: slash.location, length: selection.location - slash.location)
    let edit = BlockEdits.insert(component, in: text, replacingQuery: query)
    expectEdit(edit, from: text, expected, blocks: blocks, crlf: crlf, sourceLocation: sourceLocation)
}
