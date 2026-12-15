import Foundation
import HaloNotes
import Testing

/// The fixture corpus in `Fixtures/` (design D3). HaloUI and App tests read the
/// same files by a `#filePath`-relative path.
enum Fixtures {
    static let names = [
        "commonmark-sample", "obsidian-features", "crlf", "bom", "unicode", "empty", "one-line",
    ]

    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "md", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// The fixture decoded without dropping a byte order mark.
    static func text(_ name: String) throws -> String {
        String(decoding: try data(name), as: UTF8.self)
    }
}

/// Every UTF-16 range a parse reports, with a label for failure messages.
func allRanges(_ document: NoteDocument) -> [(String, NSRange)] {
    var ranges: [(String, NSRange)] = []
    if let frontMatter = document.frontMatter {
        ranges += [
            ("frontMatter", frontMatter.range), ("frontMatter.content", frontMatter.contentRange),
            ("frontMatter.closing", frontMatter.closingLineRange),
        ]
    }
    for block in document.blocks {
        ranges.append(("block \(block.kind)", block.range))
        if let id = block.blockIDRange { ranges.append(("blockID", id)) }
    }
    for link in document.links {
        ranges += [("link", link.range), ("link.target", link.targetRange)]
    }
    ranges += document.tags.map { ("tag", $0.range) }
    for task in document.tasks { ranges += [("task", task.range), ("task.marker", task.markerRange)] }
    for footnote in document.footnotes {
        ranges += [("footnote", footnote.range), ("footnote.text", footnote.textRange)]
    }
    ranges += document.footnoteReferences.map { ("footnoteReference", $0.range) }
    ranges += document.callouts.map { ("callout", $0.range) }
    ranges += document.spans.map { ("span \($0.kind)", $0.range) }
    for property in document.properties {
        ranges.append(("property", property.range))
        ranges += property.valueRanges.map { ("property.value", $0) }
    }
    return ranges
}

/// Whether a UTF-16 offset is a grapheme boundary of `text`.
func isGraphemeBoundary(_ offset: Int, in text: String) -> Bool {
    guard offset >= 0, offset <= text.utf16.count else { return false }
    return String.Index(utf16Offset: offset, in: text).samePosition(in: text) != nil
}
