import Foundation
import Markdown
import Testing

@testable import HaloNotes

/// Thousands of generated notes with links on lines of every shape. swift-markdown decides what is a link; the
/// place of each one must be its own text, and a rewrite must change that place only.
@Suite struct LinkPositionPropertyTests {
    /// One note's text, with a name of its own for each link's target.
    struct Note {
        var text = ""
        var count = 0
    }

    private static let words = [
        "a", "do", "é", "👩🏽‍💻", "日本", "**b**", "*c*", "`x`", "`[[no]]`", "a\\|b", "~~d~~", "&amp;", "<i>", "]", "\\[",
    ]
    private static let prefixes = [
        "", "", "", " ", "  ", "   ", "    ", "      ", "\t", "\t\t", " \t", "> ", ">", ">\t", "> > ", "- ", "-\t",
        "* ",
        "1. ", "10) ", "- [ ] ", "- [x] ", "> - ", "- > ", "> [!tip] ", "  - ", "    - ", "  > ", "- - ", "| ",
    ]

    private static func link(_ note: inout Note, _ random: inout SplitMix64, newline: String, prefix: String) -> String
    {
        note.count += 1
        let name = "N\(note.count)x"
        let breakLine = newline + prefix
        switch random.next() % 14 {
        case 0: return "[[\(name)]]"
        case 1: return "![[\(name)#H|o]]"
        case 2: return "![é](\(name).md)"
        case 3: return "[b](<\(name).md>)"
        case 4: return "[b](\(name).md \"T\")"
        case 5: return "[`]` b](\(name).md)"
        case 6: return "[b](\(breakLine)\(name).md)"
        case 7: return "[b\(breakLine)c](\(name).md)"
        case 8: return "[b](\(name).md\(breakLine)'T')"
        case 9: return "[![i](\(name).md)](\(name).md)"
        default: return "[b](\(name).md)"
        }
    }

    /// The start of a table's first line, and of its later lines.
    private static let tableStarts = [
        ("", ""), ("   ", ""), ("- [ ] ", "  "), ("- [ ]    ", "  "), ("10. [x] ", "    "), ("> - [ ] ", ">   "),
        ("- a\n  ", "  "), ("\u{FEFF}  ", ""),
    ]

    /// A table with rows of every width, many of them left of where its header starts.
    private static func table(_ note: inout Note, _ random: inout SplitMix64, newline: String) {
        let (first, later) = tableStarts[Int(random.next() % UInt64(tableStarts.count))]
        func cells(_ note: inout Note) -> String {
            "| " + link(&note, &random, newline: " ", prefix: "") + " | `[[no]]` |"
        }
        note.text += first.replacing("\n", with: newline) + cells(&note) + newline + later + "|---|---|" + newline
        for _ in 0..<(random.next() % 5) {
            note.text += later
            switch random.next() % 8 {
            case 0: note.text += "|1|"
            case 1: note.text += "||"
            case 2: note.text += "c"
            case 3: note.text += "[r]"
            case 4: note.text += "    " + link(&note, &random, newline: " ", prefix: "")
            default: note.text += cells(&note)
            }
            note.text += newline
        }
        note.text += random.next() % 2 == 0 ? newline : ""
    }

    static func note(_ random: inout SplitMix64) -> Note {
        var note = Note()
        let newline = ["\n", "\n", "\r\n", "\r"][Int(random.next() % 4)]
        if random.next() % 4 == 0 { table(&note, &random, newline: newline) }
        for _ in 0..<(2 + random.next() % 8) {
            let prefix = prefixes[Int(random.next() % UInt64(prefixes.count))]
            note.text += prefix
            switch random.next() % 16 {
            case 0: break
            case 1: note.text += "[r]: r.md"
            case 2: note.text += "|---|"
            case 3: note.text += "==="
            case 4: note.text += "```"
            default:
                for _ in 0..<(1 + random.next() % 5) {
                    if random.next() % 5 < 2 {
                        note.text += link(&note, &random, newline: newline, prefix: prefix) + " "
                    } else {
                        note.text += words[Int(random.next() % UInt64(words.count))] + " "
                    }
                }
                switch random.next() % 8 {
                case 0: note.text += "\\"
                case 1: note.text += " "
                case 2: note.text += "|"
                default: note.text.removeLast()
                }
            }
            note.text += random.next() % 12 == 0 ? newline + newline : newline
        }
        return note
    }

    /// The destinations swift-markdown reads, whatever their place.
    static func destinations(_ markup: any Markup) -> [String] {
        markup.children.flatMap { child -> [String] in
            let own = (child as? Markdown.Link)?.destination ?? (child as? Markdown.Image)?.source
            return (own.map { [$0] } ?? []) + destinations(child)
        }
    }

    /// `HALO_LINK_NOTES` runs more notes than the suite does.
    static let noteCount = ProcessInfo.processInfo.environment["HALO_LINK_NOTES"].flatMap(Int.init) ?? 500

    @Test(arguments: 1...8) func everyLinkIsAtItsOwnText(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        for _ in 0..<Self.noteCount {
            let note = Self.note(&random)
            let text = note.text as NSString
            let document = HaloMarkdown.parse(note.text)
            var renamed = note.text
            for link in document.links where link.target != "r.md" {
                let whole = text.substring(with: link.range)
                let target = text.substring(with: link.targetRange)
                try #require(target == link.target, "\(note.text.debugDescription) \(whole)")
                try #require(link.holdsTarget(in: Array(note.text.utf16)), "\(note.text.debugDescription) \(whole)")
                try #require(whole.components(separatedBy: target).count <= 3)
            }
            for span in document.spans where span.kind == .code {
                let code = text.substring(with: span.range)
                try #require(code.hasPrefix("`") && code.hasSuffix("`"), "\(note.text.debugDescription) \(code)")
            }
            // Nothing swift-markdown reads as a link is lost.
            let read = document.links.filter { $0.syntax == .markdown }.map(\.target).sorted()
            let expected = Self.destinations(Document(parsing: note.text, options: [.disableSmartOpts])).sorted()
            if note.text.contains("|---|") {
                // Text right above a table is read apart from it, so a definition there defines, and `\\|` is an escape.
                let lost = expected.filter { $0.hasPrefix("N") && !read.contains($0) }
                try #require(lost.isEmpty, "\(note.text.debugDescription) \(lost)")
                let added = read.filter { $0.hasPrefix("N") && !expected.contains($0) }
                try #require(added.isEmpty, "\(note.text.debugDescription) \(added)")
            } else {
                try #require(read == expected, "\(note.text.debugDescription)")
            }

            // A new title changes the targets the parse reports, and nothing else.
            var edits: [NSRange] = document.links.filter { $0.target != "r.md" }.map(\.targetRange)
            edits.sort { $0.location > $1.location }
            for range in edits {
                renamed = (renamed as NSString).replacingCharacters(
                    in: range, with: text.substring(with: range).replacing("x", with: "y"))
            }
            let paths = (0...note.count).map { "N\($0)x.md" }
            let imported = VaultLinks.rewritingResolved(in: note.text, from: "From.md", among: paths) { path in
                String(path.dropLast(3)).replacing("x", with: "y")
            }
            try #require(imported.text == renamed, "\(note.text.debugDescription)")
            try Self.importAndExportKeepEveryByte(note, paths)
        }
    }

    /// Import without a new title and export to the same folder give the same bytes back, but for the destinations.
    static func importAndExportKeepEveryByte(_ note: Note, _ paths: [String]) throws {
        let imported = VaultLinks.importing(in: note.text, from: "From.md", notes: paths + ["From.md"])
        try #require(imported.change.text == note.text, "\(note.text.debugDescription)")
        let targets = paths.map { VaultExportNote(id: $0, title: String($0.dropLast(3)), folder: "", body: "") }
        let files = try VaultMarkdownExport.files(
            [VaultExportNote(id: "from", title: "From", folder: "", body: imported.change.text)] + targets
        ) { _, proposed, _ in proposed }
        let file = try #require(files.first { $0.path == "From.md" })
        var expected = note.text
        // `10)` on the line after `[b](` is a target of its own.
        let links = HaloMarkdown.parse(note.text).links.filter { $0.syntax == .markdown && $0.target.hasPrefix("N") }
        for link in links.sorted(by: { $0.targetRange.location > $1.targetRange.location }) {
            expected = (expected as NSString).replacingCharacters(
                in: link.targetRange, with: String(link.target.dropLast(3)))
        }
        try #require(
            String(decoding: file.bytes, as: UTF8.self)
                == FrontMatterEditor.setValue(.scalar("from"), for: "halo-id", in: expected),
            "\(note.text.debugDescription)")
    }
}
