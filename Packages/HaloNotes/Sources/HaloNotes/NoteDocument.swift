import Foundation

/// The kind of a block, shared by the full parse and the per-keystroke scanner.
public enum BlockKind: Sendable, Hashable {
    case frontMatter
    case heading(level: Int)
    case paragraph
    /// A whole list (full parse only, top level).
    case list(ordered: Bool)
    case listItem(ordered: Bool)
    case blockQuote
    /// A `> [!type] Title` block quote; `type` is lowercased as written.
    case callout(type: String)
    case codeBlock(fenced: Bool)
    /// A whole table (full parse).
    case table
    /// One table row, the delimiter row included (scanner only).
    case tableRow
    case thematicBreak
    case footnoteDefinition
    /// Raw HTML, which Halo keeps as text and never renders.
    case html
}

/// The result of `HaloMarkdown.parse`: plain `Sendable` values with UTF-16 ranges
/// into the original string (design D3).
public struct NoteDocument: Sendable, Equatable {
    /// The front matter block, delimiters included, when the note has one.
    public var frontMatter: FrontMatter.Cut?
    /// Blocks in source order. Depth 0 blocks tile the note with the gaps between
    /// them; list items (depth 1 and deeper) and nested headings follow their parent.
    public var blocks: [Block]
    public var links: [Link]
    public var tags: [Tag]
    public var aliases: [String]
    public var properties: [Property]
    public var tasks: [TaskItem]
    public var footnotes: [Footnote]
    public var footnoteReferences: [FootnoteReference]
    public var callouts: [Callout]
    /// Emphasis, strong, strikethrough, code, inline HTML and highlight spans.
    public var spans: [InlineSpan]

    /// The headings, in order, at any depth.
    public var headings: [Block] {
        blocks.filter { if case .heading = $0.kind { true } else { false } }
    }

    /// The top-level blocks, which tile the note with the gaps between them.
    public var topLevelBlocks: [Block] { blocks.filter { $0.depth == 0 } }
}

public struct Block: Sendable, Equatable {
    public var kind: BlockKind
    public var range: NSRange
    /// 0 for a top-level block; list items count their list nesting.
    public var depth: Int
    /// The heading's plain text without a trailing block id.
    public var headingText: String?
    /// The block id (`^id`) that names this block, without the caret.
    public var blockID: String?
    /// The range of `^id` in the source.
    public var blockIDRange: NSRange?
}

public struct Link: Sendable, Equatable {
    public enum Kind: Sendable, Hashable {
        case link
        case embed
        /// A link-valued front matter property.
        case property(name: String)
    }

    public enum Syntax: Sendable, Hashable {
        /// `[[target#anchor|display]]` or `![[...]]`.
        case wikilink
        /// `[text](destination)` or `![alt](source)`, inline or by reference.
        case markdown
        /// `<scheme:...>`.
        case autolink
        /// A bare `scheme://...` URL in text.
        case url
    }

    public enum Anchor: Sendable, Hashable {
        case heading(String)
        case block(String)
    }

    public var kind: Kind
    public var syntax: Syntax
    /// The target as written (trimmed for wikilinks). Empty for a same-note
    /// wikilink such as `[[#Heading]]`.
    public var target: String
    /// `TitleKey` of the note name the link points at, or nil for a URL with a scheme.
    public var targetKey: String?
    public var anchor: Anchor?
    public var display: String?
    /// The whole link, brackets included.
    public var range: NSRange
    /// The target text inside the link.
    public var targetRange: NSRange

    /// The URL scheme of the target (`https`, `mailto`, `halo`), lowercased, if any.
    public var scheme: String? { Link.scheme(of: target) }

    /// The URL scheme `target` starts with, lowercased, or nil when it names a note (the link editor reads a typed
    /// target this way, add-notes-live-editing D5).
    public static func scheme(of target: String) -> String? {
        guard let colon = target.firstIndex(of: ":") else { return nil }
        let candidate = target[..<colon]
        guard let first = candidate.first, first.isASCII, first.isLetter, candidate.count >= 2,
            candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) })
        else { return nil }
        return candidate.lowercased()
    }
}

public struct Tag: Sendable, Equatable {
    public enum Source: Sendable, Hashable {
        case body
        case frontMatter
    }

    /// The path as written, without `#` and without a trailing `/`.
    public var path: String
    /// In the body, `#` plus the path; in front matter, the value.
    public var range: NSRange
    public var source: Source
}

public struct TaskItem: Sendable, Equatable {
    /// The list item.
    public var range: NSRange
    /// The `[ ]` or `[x]` box.
    public var markerRange: NSRange
    public var isChecked: Bool
}

public struct Footnote: Sendable, Equatable {
    public var label: String
    /// The whole definition, continuation lines included.
    public var range: NSRange
    /// The text after `[^label]:`.
    public var textRange: NSRange
    public var text: String
}

public struct FootnoteReference: Sendable, Equatable {
    public var label: String
    public var range: NSRange
}

public struct Callout: Sendable, Equatable {
    /// Lowercased as written; the Reading view shows unknown types as `note`.
    public var type: String
    public var title: String?
    public var range: NSRange
}

public struct InlineSpan: Sendable, Equatable {
    public enum Kind: Sendable, Hashable {
        case emphasis
        case strong
        case strikethrough
        case code
        case html
        case highlight
    }

    public var kind: Kind
    public var range: NSRange
}
