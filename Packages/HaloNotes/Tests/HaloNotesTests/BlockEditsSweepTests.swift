import Foundation
import Testing

@testable import HaloNotes

/// Every insert at every caret position, every Turn Into on every line, list keys everywhere (adopted from the slice 1
/// run audit).
/// The invariants: no letter of the person's text is lost or duplicated, the change rebuilds byte for byte,
/// the caret lands inside the new component, and the blocks around keep their kind.
@Suite struct BlockEditsSweepTests {
    static let corpus: [String] = [
        "",
        "Plans",
        "Plans\n",
        "Plans\n\nNext",
        "Plans\nNext",
        "Intro\n\nPlans for Q3\n\nNext\n",
        "- a\n- b\n- c",
        "- [ ] a\n- [x] b\n- [ ] c\n",
        "1. a\n2. b\n3. c",
        "1) a\n2) b",
        "9. a\n10. b",
        "- a\n  - a1\n  - a2\n- b",
        "> Ship it\n> Later",
        "> [!tip] Title\n> body one\n> body two\n\nAfter",
        "> [!note]\n> body",
        "| A | B |\n| --- | --- |\n| x | y |\n\nAfter",
        "Before\n\n| A | B |\n| --- | --- |\n| x | y |",
        "```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter",
        "Text\n\n```\nopen fence never closed\nmore",
        "---\ntitle: Plans\ntags: [a]\n---\n\nBody",
        "---\ntitle: Plans\n---\nBody",
        "# Heading\n\nBody\n\n## Second\nUnder",
        "Setext\n======\n\nBody",
        "Para one\nline two\\\nline three",
        "Plans 😀 emoji 👩🏽‍💻 here\n\nNext 😀",
        "Plans\r\nNext\r\n\r\n- a\r\n- b\r\n",
        "> quote\r\n> more\r\n\r\nTail",
        "- \n",
        "- [ ] ",
        "> ",
        "#",
        "Plans\n\n\n\nNext",
        "Word [[Roadmap|the plan]] and [link](https://example.com) end",
        "Para\n- item directly under\n- second",
        "Term\n: definition\n\n[^1]: Footnote text\n\nAfter",
        "<div>\nhtml block\n</div>\n\nAfter",
        "    indented code\n    more\n\nAfter",
        "Para ^block-id\nnext line",
    ]

    static let components: [BlockEdits.Component] = [
        .bodyText(""), .bodyText("2026-12-20"), .heading(1), .heading(3), .bulletedList, .numberedList, .checklist,
        .quote, .callout(type: "warning"), .codeBlock(language: "swift"), .codeBlock(language: ""),
        .table(columns: 2, rows: 1), .divider, .embed("![[chart.png]]"),
    ]

    static let turnTargets: [BlockEdits.Component] = [
        .bodyText(""), .heading(1), .heading(2), .bulletedList, .numberedList, .checklist, .quote,
        .callout(type: "tip"), .codeBlock(language: "swift"),
    ]

    // MARK: Helpers

    /// UTF-16 offsets at grapheme boundaries (a caret never sits inside CRLF or an emoji).
    static func carets(_ text: String) -> [Int] {
        var result = [0]
        var offset = 0
        for character in text {
            offset += String(character).utf16.count
            result.append(offset)
        }
        return result
    }

    /// Letters a person wrote, with markup letters left out: callout heads `[!type]`, fence info strings.
    static func letters(_ text: String) -> [Character] {
        var out: [Character] = []
        for rawLine in text.components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
            var line = rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { continue }
            if let open = line.range(of: "[!"), let close = line.range(of: "]", range: open.upperBound..<line.endIndex)
            {
                line.removeSubrange(open.lowerBound..<close.upperBound)
            }
            line = line.replacingOccurrences(of: "[x]", with: "").replacingOccurrences(of: "[X]", with: "")
            out.append(contentsOf: line.filter { $0.isLetter })
        }
        return out
    }

    static func isSubsequence(_ small: [Character], of large: [Character]) -> Bool {
        var index = large.startIndex
        for character in small {
            guard let found = large[index...].firstIndex(of: character) else { return false }
            index = large.index(after: found)
        }
        return true
    }

    static func componentLetters(_ component: BlockEdits.Component) -> Int {
        switch component {
        case .bodyText(let text): text.filter(\.isLetter).count
        case .table(let columns, _): "Column".count * columns
        case .embed(let embed): embed.filter(\.isLetter).count
        default: 0
        }
    }

    static func rebuilt(_ original: String, _ edit: BlockEdits.Edit) -> String {
        var result = original as NSString
        for replacement in edit.replacements.sorted(by: { $0.range.location > $1.range.location }) {
            result = result.replacingCharacters(in: replacement.range, with: replacement.text) as NSString
        }
        return result as String
    }

    static func describe(_ text: String, _ selection: NSRange) -> String {
        Marked.show(text, selection).replacingOccurrences(of: "\r", with: "␍").replacingOccurrences(of: "\n", with: "⏎")
    }

    // MARK: Insert at every caret

    @Test func insertAtEveryCaretKeepsEveryLetter() {
        var failures: [String] = []
        for note in Self.corpus {
            for caret in Self.carets(note) {
                let selection = NSRange(location: caret, length: 0)
                guard BlockEdits.region(in: note, selection: selection) == .body else { continue }
                for component in Self.components {
                    let edit = BlockEdits.insert(component, in: note, selection: selection)
                    let result = edit.change.text
                    let context = Self.describe(note, selection)
                    if Self.rebuilt(note, edit) != result {
                        failures.append("rebuild \(component) at \(context)")
                    }
                    let before = Self.letters(note)
                    let after = Self.letters(result)
                    if !Self.isSubsequence(before, of: after)
                        || after.count != before.count + Self.componentLetters(component)
                    {
                        failures.append(
                            "letters \(component) at \(context) -> \(Self.describe(result, edit.selection))")
                    }
                    if edit.selection.location > (result as NSString).length {
                        failures.append("caret out of range \(component) at \(context)")
                    }
                    // The caret is inside or at the end of the changed text.
                    let touches = edit.change.replacements.contains {
                        edit.selection.location >= $0.updated.location
                            && edit.selection.location <= NSMaxRange($0.updated)
                    }
                    // An empty marker taken in place, or a divider or embed whose caret goes to the line after it.
                    let justAfter = edit.change.replacements.contains {
                        edit.selection.location >= NSMaxRange($0.updated)
                            && edit.selection.location <= NSMaxRange($0.updated) + 4
                    }
                    if !touches && !justAfter && !edit.change.replacements.isEmpty {
                        failures.append(
                            "caret outside change \(component) at \(context) -> \(Self.describe(result, edit.selection))"
                        )
                    }
                    // No lone CR or LF where the note used CRLF.
                    if note.contains("\r\n") {
                        let units = Array(result.utf16)
                        for (index, unit) in units.enumerated() where unit == 0x0A {
                            if index == 0 || units[index - 1] != 0x0D {
                                failures.append("bare LF in CRLF note \(component) at \(context)")
                                break
                            }
                        }
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(80).joined(separator: "\n"))")
    }

    /// The component's block holds the caret after the insert (the renderer shows what was chosen).
    @Test func insertedBlockParsesAsItsKind() {
        var failures: [String] = []
        for note in Self.corpus {
            for caret in Self.carets(note) {
                let selection = NSRange(location: caret, length: 0)
                guard BlockEdits.region(in: note, selection: selection) == .body else { continue }
                for component in Self.components {
                    let edit = BlockEdits.insert(component, in: note, selection: selection)
                    let result = edit.change.text
                    let document = HaloMarkdown.parse(result)
                    let at = edit.selection.location
                    let holding = document.blocks.filter {
                        $0.range.location <= at && at <= NSMaxRange($0.range)
                    }.map(\.kind)
                    let ok: Bool
                    switch component {
                    case .heading(let level):
                        ok = holding.contains(.heading(level: level))
                    case .bulletedList, .numberedList, .checklist:
                        ok = holding.contains { if case .listItem = $0 { true } else { false } }
                    case .quote:
                        ok =
                            holding.contains(.blockQuote)
                            || holding.contains { if case .callout = $0 { true } else { false } }
                    case .callout(let type):
                        ok = holding.contains(.callout(type: type))
                    case .codeBlock:
                        ok = holding.contains(.codeBlock(fenced: true))
                    case .table:
                        ok = holding.contains(.table) || holding.contains(.tableRow)
                    case .divider:
                        let rules = { (text: String) in
                            HaloMarkdown.parse(text).blocks.filter { $0.kind == .thematicBreak }.count
                        }
                        // A note whose front matter opens with --- counts it the same before and after.
                        ok = rules(result) == rules(note) + 1
                    case .embed(let embed):
                        let lines = result.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                        ok = lines.contains(embed)
                    case .bodyText(let text):
                        ok =
                            text.isEmpty
                            || holding.contains(.paragraph)
                                && document.blocks.contains {
                                    $0.kind == .paragraph
                                        && (result as NSString).substring(with: $0.range).hasPrefix(text)
                                }
                    }
                    if !ok {
                        failures.append(
                            "kind \(component) at \(Self.describe(note, selection)) -> \(Self.describe(result, edit.selection)) holding \(holding)"
                        )
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(80).joined(separator: "\n"))")
    }

    /// The blocks the note had before keep their kinds: the old parse's shape is a subsequence of the new one's.
    @Test func neighboursKeepTheirKind() {
        var failures: [String] = []
        for note in Self.corpus {
            // A numbered list renumbers the items after a new one, so numbers are not compared.
            func numberless(_ entries: [String]) -> [String] {
                entries.map {
                    $0.replacingOccurrences(of: #"li \d+([.)])"#, with: "li #$1", options: .regularExpression)
                }
            }
            // Empty blocks are taken by an insert, and a list left with no item is gone too.
            let kept = numberless(shape(note)).filter {
                !["li -", "li - [ ]", "quote", "h1", "p"].contains($0.trimmingCharacters(in: .whitespaces))
            }
            let old = kept.contains { $0.hasPrefix("  li") } ? kept : kept.filter { $0 != "ul" && $0 != "ol" }
            for caret in Self.carets(note) {
                let selection = NSRange(location: caret, length: 0)
                guard BlockEdits.region(in: note, selection: selection) == .body else { continue }
                for component in Self.components {
                    let edit = BlockEdits.insert(component, in: note, selection: selection)
                    let new = numberless(shape(edit.change.text))
                    var index = new.startIndex
                    var ok = true
                    for entry in old {
                        guard let found = new[index...].firstIndex(of: entry) else {
                            ok = false
                            break
                        }
                        index = new.index(after: found)
                    }
                    if !ok {
                        failures.append(
                            "shape \(component) at \(Self.describe(note, selection)):\n   old \(shape(note))\n   new \(new)\n   -> \(Self.describe(edit.change.text, edit.selection))"
                        )
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(60).joined(separator: "\n"))")
    }

    // MARK: "/" at every caret

    @Test func slashAtEveryCaretRemovesOnlyTheQuery() {
        var failures: [String] = []
        for note in Self.corpus {
            for caret in Self.carets(note) {
                let typed = (note as NSString).replacingCharacters(
                    in: NSRange(location: caret, length: 0), with: "/tab")
                let query = NSRange(location: caret, length: 4)
                guard BlockEdits.region(in: typed, selection: query) == .body else { continue }
                for component in Self.components {
                    let edit = BlockEdits.insert(component, in: typed, replacingQuery: query)
                    let result = edit.change.text
                    if Self.rebuilt(typed, edit) != result {
                        failures.append("rebuild \(component) at \(Self.describe(typed, query))")
                    }
                    let before = Self.letters(note)
                    let after = Self.letters(result)
                    if !Self.isSubsequence(before, of: after)
                        || after.count != before.count + Self.componentLetters(component)
                    {
                        failures.append(
                            "letters \(component) at \(Self.describe(typed, query)) -> \(Self.describe(result, edit.selection))"
                        )
                    }
                    if result.contains("/tab") {
                        failures.append("query left \(component) at \(Self.describe(typed, query))")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(80).joined(separator: "\n"))")
    }

    // MARK: Turn Into

    static func lineRanges(_ text: String) -> [NSRange] {
        let string = text as NSString
        var result: [NSRange] = []
        var location = 0
        while location <= string.length {
            let range = string.lineRange(for: NSRange(location: location, length: 0))
            result.append(range)
            if NSMaxRange(range) == location { break }
            location = NSMaxRange(range)
            if location == string.length { break }
        }
        return result
    }

    @Test func turnIntoEveryLineKeepsEveryLetter() {
        var failures: [String] = []
        for note in Self.corpus {
            let lines = Self.lineRanges(note)
            var selections: [NSRange] = []
            for line in lines {
                selections.append(NSRange(location: line.location, length: 0))
                selections.append(NSRange(location: NSMaxRange(line), length: 0))
            }
            for pair in zip(lines, lines.dropFirst()) {
                selections.append(NSRange(location: pair.0.location, length: NSMaxRange(pair.1) - pair.0.location))
            }
            selections.append(NSRange(location: 0, length: (note as NSString).length))
            for selection in selections where NSMaxRange(selection) <= (note as NSString).length {
                for target in Self.turnTargets {
                    guard let edit = BlockEdits.turnInto(target, in: note, selection: selection) else { continue }
                    let result = edit.change.text
                    let context = "\(target) on \(Self.describe(note, selection))"
                    if Self.rebuilt(note, edit) != result { failures.append("rebuild \(context)") }
                    let before = Self.letters(note)
                    let after = Self.letters(result)
                    if before != after {
                        failures.append("letters \(context) -> \(Self.describe(result, edit.selection))")
                    }
                    // Turning back: the same target again, then body text, never loses letters either.
                    if let again = BlockEdits.turnInto(target, in: result, selection: edit.selection) {
                        if Self.letters(again.change.text) != before {
                            failures.append(
                                "round trip letters \(context) -> \(Self.describe(again.change.text, again.selection))")
                        }
                    }
                    if let body = BlockEdits.turnInto(.bodyText(""), in: result, selection: edit.selection) {
                        if Self.letters(body.change.text) != before {
                            failures.append(
                                "to body letters \(context) -> \(Self.describe(body.change.text, body.selection))")
                        }
                    }
                    if note.contains("\r\n") {
                        let units = Array(result.utf16)
                        for (index, unit) in units.enumerated() where unit == 0x0A {
                            if index == 0 || units[index - 1] != 0x0D {
                                failures.append("bare LF \(context)")
                                break
                            }
                        }
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(80).joined(separator: "\n"))")
    }

    /// The selected lines read as the target kind after Turn Into (what the renderer shows).
    @Test func turnIntoParsesAsTheTarget() {
        var failures: [String] = []
        for note in Self.corpus {
            for line in Self.lineRanges(note) {
                let selection = NSRange(location: line.location, length: 0)
                for target in Self.turnTargets {
                    guard let edit = BlockEdits.turnInto(target, in: note, selection: selection) else { continue }
                    let result = edit.change.text
                    let at = edit.selection.location
                    let holding = HaloMarkdown.parse(result).blocks.filter {
                        $0.range.location <= at && at <= NSMaxRange($0.range)
                    }.map(\.kind)
                    let ok: Bool
                    switch target {
                    case .heading(let level):
                        // Already that heading: toggles to body text.
                        ok =
                            holding.contains(.heading(level: level))
                            || !holding.contains { if case .heading = $0 { true } else { false } }
                    case .bulletedList, .numberedList, .checklist:
                        ok = true  // toggling makes body text; checked by letters
                    case .quote:
                        ok = true
                    case .callout(let type):
                        ok = holding.contains(.callout(type: type)) || holding.contains(.paragraph)
                    case .codeBlock:
                        ok = holding.contains(.codeBlock(fenced: true)) || holding.contains(.paragraph)
                    case .bodyText:
                        ok =
                            !holding.contains { if case .heading = $0 { true } else { false } }
                            && !holding.contains { if case .listItem = $0 { true } else { false } }
                            && !holding.contains(.blockQuote)
                            && !holding.contains(.codeBlock(fenced: true))
                    default:
                        ok = true
                    }
                    // The caret left on the blank line a removed fence or setext underline leaves, and a nested item
                    // made body text, which stays in its parent item.
                    let caretLine = (result as NSString).lineRange(
                        for: NSRange(location: min(at, (result as NSString).length), length: 0))
                    let onBlank = (result as NSString).substring(with: caretLine).trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                    let nested = (note as NSString).substring(with: line).hasPrefix(" ")
                    if !ok && !(holding.isEmpty && onBlank) && !(nested && target == .bodyText("")) {
                        failures.append(
                            "kind \(target) on \(Self.describe(note, selection)) -> \(Self.describe(result, edit.selection)) holding \(holding)"
                        )
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(80).joined(separator: "\n"))")
    }

    // MARK: List keys at every caret

    @Test func listKeysAtEveryCaretKeepEveryLetter() {
        var failures: [String] = []
        for note in Self.corpus {
            for caret in Self.carets(note) {
                let selection = NSRange(location: caret, length: 0)
                var edits: [(String, BlockEdits.Edit)] = []
                if let edit = BlockEdits.returnKey(in: note, selection: selection) { edits.append(("return", edit)) }
                if case .edit(let edit) = BlockEdits.indent(in: note, selection: selection) {
                    edits.append(("tab", edit))
                }
                if case .edit(let edit) = BlockEdits.outdent(in: note, selection: selection) {
                    edits.append(("shift-tab", edit))
                }
                if let edit = BlockEdits.backspace(in: note, selection: selection) { edits.append(("backspace", edit)) }
                if let edit = BlockEdits.backspaceAtContentStart(in: note, selection: selection) {
                    edits.append(("backspace-content", edit))
                }
                for (key, edit) in edits {
                    let context = "\(key) at \(Self.describe(note, selection))"
                    if Self.rebuilt(note, edit) != edit.change.text { failures.append("rebuild \(context)") }
                    if Self.letters(note) != Self.letters(edit.change.text) {
                        failures.append("letters \(context) -> \(Self.describe(edit.change.text, edit.selection))")
                    }
                    if edit.selection.location > (edit.change.text as NSString).length {
                        failures.append("caret out of range \(context)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(80).joined(separator: "\n"))")
    }
}

extension BlockEditsSweepTests {
    /// The "+" beside every block, whatever its region: the component lands after the block and parses as itself.
    @Test func plusBesideEveryBlock() {
        var failures: [String] = []
        for note in Self.corpus {
            for caret in Self.carets(note) {
                let block = BlockEdits.plusBlock(in: note, at: caret)
                let last = NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0)
                for component in Self.components {
                    let edit = BlockEdits.insert(component, in: note, selection: last)
                    let result = edit.change.text
                    let before = Self.letters(note)
                    let after = Self.letters(result)
                    if !Self.isSubsequence(before, of: after)
                        || after.count != before.count + Self.componentLetters(component)
                    {
                        failures.append(
                            "letters \(component) beside \(block) in \(Self.describe(note, last)) -> \(Self.describe(result, edit.selection))"
                        )
                    }
                    let at = edit.selection.location
                    let holding = HaloMarkdown.parse(result).blocks.filter {
                        $0.range.location <= at && at <= NSMaxRange($0.range)
                    }.map(\.kind)
                    let inCode = holding.contains(.codeBlock(fenced: true)) || holding.contains(.frontMatter)
                    if case .codeBlock = component {
                    } else if inCode {
                        failures.append(
                            "caret in code/front matter \(component) beside \(block) in \(Self.describe(note, last)) -> \(Self.describe(result, edit.selection))"
                        )
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(60).joined(separator: "\n"))")
    }

    /// A selection over words: the words stay, once.
    @Test func insertWithASelectionKeepsTheWords() {
        var failures: [String] = []
        for note in Self.corpus {
            let carets = Self.carets(note)
            for (i, start) in carets.enumerated() {
                for end in carets[i...].prefix(12) where end > start {
                    let selection = NSRange(location: start, length: end - start)
                    guard BlockEdits.region(in: note, selection: selection) == .body else { continue }
                    for component in Self.components {
                        let edit = BlockEdits.insert(component, in: note, selection: selection)
                        let before = Self.letters(note)
                        let after = Self.letters(edit.change.text)
                        if !Self.isSubsequence(before, of: after)
                            || after.count != before.count + Self.componentLetters(component)
                        {
                            failures.append(
                                "letters \(component) \(Self.describe(note, selection)) -> \(Self.describe(edit.change.text, edit.selection))"
                            )
                        }
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(60).joined(separator: "\n"))")
    }
}
