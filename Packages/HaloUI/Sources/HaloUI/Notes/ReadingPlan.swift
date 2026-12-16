import Foundation
import HaloCore
import HaloNotes

// MARK: - Inputs

/// A note another note embeds, as the App reads it from the store (design D12).
public struct EmbeddedNote: Sendable, Equatable {
    public var title: String
    public var text: String
    public var document: NoteDocument
    public var allowsLinkActions: Bool

    public init(title: String, text: String, document: NoteDocument, allowsLinkActions: Bool = true) {
        self.title = title
        self.text = text
        self.document = document
        self.allowsLinkActions = allowsLinkActions
    }
}

public enum ReviewedReadingEmbed: Sendable {
    case unavailable
    case note(EmbeddedNote)
    case attachment(name: String, contentType: String, bytes: Data)
}

/// What embeds read, supplied by the App (design D12): an attachment's decrypted bytes by
/// name, and a note by its `TitleKey`. HaloUI never touches the store.
public struct EmbedSource: Sendable {
    public var attachmentData: @Sendable (String) async -> Data?
    public var note: @Sendable (String) async -> EmbeddedNote?
    /// Nil delegates to local note resolution. An unavailable reviewed occurrence never falls back.
    public var reviewed: @Sendable (Link) async -> ReviewedReadingEmbed?

    public init(
        attachmentData: @escaping @Sendable (String) async -> Data?,
        note: @escaping @Sendable (String) async -> EmbeddedNote?,
        reviewed: @escaping @Sendable (Link) async -> ReviewedReadingEmbed? = { _ in nil }
    ) {
        self.attachmentData = attachmentData
        self.note = note
        self.reviewed = reviewed
    }
}

/// One note ready to plan: its text, its parse, its provenance runs and whatever its embeds
/// need, all plain `Sendable` values so `ReadingRenderer.plan(_:)` runs off the main thread.
public struct ReadingSource: Sendable {
    public var text: String
    public var document: NoteDocument
    /// The note's own `TitleKey`, so `![[itself]]` is refused.
    public var titleKey: String?
    /// The runs that are not first-party (UTF-16 offsets into `text`).
    public var taint: [EditorTaintRun]
    /// Embedded notes by `TitleKey`.
    public var notes: [String: EmbeddedNote]
    /// Embedded attachments' decrypted bytes by name as written.
    public var attachments: [String: Data]
    var reviewedEmbeds: [NSRange: ReviewedReadingEmbed] = [:]
    var allowsLinkActions = true
    public var allowsNestedLinkActions = true

    public init(
        text: String, document: NoteDocument? = nil, titleKey: String? = nil, taint: [EditorTaintRun] = [],
        notes: [String: EmbeddedNote] = [:], attachments: [String: Data] = [:]
    ) {
        self.text = text
        self.document = document ?? HaloMarkdown.parse(text)
        self.titleKey = titleKey
        self.taint = taint
        self.notes = notes
        self.attachments = attachments
    }

    /// Reads every embed this note shows through `source`: attachments by name and notes by
    /// `TitleKey`. Embeds inside an embedded note are links (one level deep), so they are not read.
    public func resolvingEmbeds(using source: EmbedSource) async -> ReadingSource {
        var resolved = self
        for link in document.links where link.kind == .embed {
            if let reviewed = await source.reviewed(link) {
                resolved.reviewedEmbeds[link.range] = reviewed
                if case .attachment(let name, _, let bytes) = reviewed {
                    resolved.attachments[name] = bytes
                }
                continue
            }
            if let name = ReadingFile.attachmentName(link) {
                if resolved.attachments[name] == nil, let data = await source.attachmentData(name) {
                    resolved.attachments[name] = data
                }
            } else if link.syntax == .wikilink, let key = link.targetKey, !key.isEmpty, key != titleKey,
                resolved.notes[key] == nil, let note = await source.note(key)
            {
                resolved.notes[key] = note
            }
        }
        return resolved
    }
}

/// A remote image the Reading view shows as a placeholder until the owner loads it (design D12).
public struct RemoteImage: Sendable, Equatable {
    public var url: URL
    public var host: String
    /// True when the image sits in text from outside Halo (a third-party or mixed run).
    public var isTainted: Bool

    public init(url: URL, isTainted: Bool) {
        self.url = url
        host = url.host() ?? url.absoluteString
        self.isTainted = isTainted
    }
}

// MARK: - The plan

/// The Reading view of one note as plain data (design D5): the display text, UTF-16 ranges
/// with style roles and attachment descriptors. `NSAttributedString` is not `Sendable`, so
/// the plan is made off the main thread and `ReadingRenderer` materializes it on the main actor.
public struct ReadingPlan: Sendable, Equatable {
    /// The text the Reading view shows; attachments are U+FFFC characters.
    public internal(set) var text: String
    var runs: [ReadingRun] = []
    var attachments: [ReadingAttachment] = []
    var remoteImages: [RemoteImage] = []
    /// Embedded attachment bytes by name, for the image and PDF attachments.
    var files: [String: Data] = [:]
    /// Where each rendered top-level source block starts, in source and display offsets.
    var marks: [BlockMark] = []

    struct BlockMark: Sendable, Equatable {
        var source: Int
        var display: Int
    }

    /// The display offset where the top-level source block holding `sourceOffset` starts.
    public func displayOffset(forSource sourceOffset: Int) -> Int {
        guard let index = markIndex(where: { $0.source <= sourceOffset }) else { return 0 }
        return marks[index].display
    }

    /// The source offset where the top-level block shown at `displayOffset` starts.
    public func sourceOffset(forDisplay displayOffset: Int) -> Int {
        guard let index = markIndex(where: { $0.display <= displayOffset }) else { return 0 }
        return marks[index].source
    }

    private func markIndex(where isAtOrBefore: (BlockMark) -> Bool) -> Int? {
        var low = 0
        var high = marks.count
        while low < high {
            let middle = (low + high) / 2
            if isAtOrBefore(marks[middle]) { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}

struct ReadingRun: Sendable, Equatable {
    var range: NSRange
    var role: ReadingRole
}

/// Where a link in the Reading view goes.
enum ReadingLink: Sendable, Equatable {
    /// A wikilink, an embed shown as a link, or a Markdown link to a note title.
    case note(Link)
    /// Anything with a URL scheme; `LinkPolicy` decides how it opens.
    case url(URL)
}

enum ReadingRole: Sendable, Equatable {
    case heading(level: Int)
    case strong
    case emphasis
    case strikethrough
    case code
    case highlight
    case html
    case codeBlock
    case quote
    case callout(type: String)
    case calloutTitle
    case listItem(depth: Int)
    case link(ReadingLink)
    /// A link whose note or anchor is missing, or a missing attachment: dotted underline.
    case unresolved
    /// The arrow after a link that leaves the Mac.
    case arrow
    case tag
    case footnoteReference
    case footnoteDefinition
    /// The title line of a note or block embed.
    case embedTitle
    /// Everything an embed shows, its title included: drawn on a `sunken` lg 8 block.
    case embed
    /// A sentence Halo shows in place of content ("Can't embed a note in itself.").
    case message
    case taint(EditorTaint)
}

struct ReadingAttachment: Sendable, Equatable {
    /// The display offset of the attachment's U+FFFC.
    var location: Int
    var kind: Kind

    enum Kind: Sendable, Equatable {
        /// A task list box; `sourceOffset` is the `[` of its `[ ]` marker in the note.
        case taskBox(checked: Bool, sourceOffset: Int, label: String)
        case table(ReadingTable)
        /// A thematic break, and the line above the footnotes.
        case rule
        case calloutIcon(type: String)
        case image(name: String)
        case pdf(name: String)
        /// An index into `ReadingPlan.remoteImages`.
        case remoteImage(index: Int)
    }
}

/// A GFM table, or the front matter's properties, as cells of styled text (design D5, K3).
struct ReadingTable: Sendable, Equatable {
    enum Alignment: Sendable, Equatable {
        case leading, center, trailing
    }

    struct Cell: Sendable, Equatable {
        var text: String
        var runs: [ReadingRun]
    }

    /// Empty for the properties table, which has a name column and a value column.
    var header: [Cell]
    var rows: [[Cell]]
    var alignments: [Alignment]
    var isProperties = false

    var columnCount: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    /// What VoiceOver reads for a cell: the column header and the row's first cell name it.
    func accessibilityLabel(row: Int, column: Int) -> String {
        guard row < rows.count, column < rows[row].count else { return "" }
        let text = rows[row][column].text
        if isProperties {
            return column == 0 ? text : "\(rows[row][0].text): \(text)"
        }
        let columnHeader = column < header.count ? header[column].text : ""
        guard column > 0, let rowHeader = rows[row].first?.text, !rowHeader.isEmpty else {
            return columnHeader.isEmpty ? text : "\(columnHeader): \(text)"
        }
        return columnHeader.isEmpty ? "\(rowHeader): \(text)" : "\(columnHeader), \(rowHeader): \(text)"
    }
}

/// Which embeds are files rather than notes (design D12).
enum ReadingFile {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "tif"]

    static func pathExtension(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    static func isImage(_ name: String) -> Bool { imageExtensions.contains(pathExtension(name)) }
    static func isPDF(_ name: String) -> Bool { pathExtension(name) == "pdf" }

    /// The attachment name an embed reads, or nil for a note embed or a URL.
    static func attachmentName(_ link: Link) -> String? {
        guard link.kind == .embed, link.scheme == nil else { return nil }
        let name = link.syntax == .markdown ? (link.target.removingPercentEncoding ?? link.target) : link.target
        return isImage(name) || isPDF(name) ? name : nil
    }
}

// MARK: - Planning

extension ReadingRenderer {
    /// Plans the Reading view of `source` (design D5). Pure and `nonisolated`: callers run it
    /// off the main thread and hand the plan to `render(_:into:)`.
    public nonisolated static func plan(_ source: ReadingSource) -> ReadingPlan {
        var builder = DisplayBuilder()
        let planner = ReadingPlanner(source: source, depth: 0)
        planner.renderNote(into: &builder)
        var plan = ReadingPlan(text: builder.out as String)
        plan.runs = builder.runs
        plan.attachments = builder.attachments
        plan.remoteImages = builder.remoteImages
        plan.marks = builder.marks
        plan.files = source.attachments
        return plan
    }
}

/// The display text being built, with its runs and attachments in display offsets.
struct DisplayBuilder {
    static let lineSeparator = "\u{2028}"
    static let attachmentCharacter = "\u{FFFC}"

    let out = NSMutableString()
    var runs: [ReadingRun] = []
    var attachments: [ReadingAttachment] = []
    var remoteImages: [RemoteImage] = []
    var marks: [ReadingPlan.BlockMark] = []

    var length: Int { out.length }

    mutating func append(_ text: String, _ roles: [ReadingRole] = []) {
        let start = out.length
        out.append(text)
        let range = NSRange(location: start, length: out.length - start)
        guard range.length > 0 else { return }
        for role in roles { runs.append(ReadingRun(range: range, role: role)) }
    }

    mutating func appendAttachment(_ kind: ReadingAttachment.Kind, _ roles: [ReadingRole] = []) {
        attachments.append(ReadingAttachment(location: out.length, kind: kind))
        append(Self.attachmentCharacter, roles)
    }

    mutating func addRun(_ role: ReadingRole, from start: Int) {
        guard out.length > start else { return }
        runs.append(ReadingRun(range: NSRange(location: start, length: out.length - start), role: role))
    }

    /// Starts a new paragraph unless the text is empty or already ends one.
    mutating func newParagraph() {
        guard out.length > 0, out.character(at: out.length - 1) != 0x0A else { return }
        out.append("\n")
    }
}

/// Turns one note's top-level blocks into display text (design D5). Markdown syntax is
/// hidden, text keeps its exact characters, and every source line break inside a block
/// becomes a line separator so each block is one paragraph.
struct ReadingPlanner {
    let source: ReadingSource
    let text: NSString
    let document: NoteDocument
    /// 0 for the note itself, 1 inside a note embed (whose embeds are links).
    let depth: Int
    private let links: [Link]
    private let spans: [InlineSpan]
    private let tags: [Tag]
    private let references: [FootnoteReference]
    private let footnoteNumbers: [String: Int]

    init(source: ReadingSource, depth: Int) {
        self.source = source
        text = source.text as NSString
        document = source.document
        self.depth = depth
        links = source.document.links.sorted { $0.range.location < $1.range.location }
        spans = source.document.spans.sorted { $0.range.location < $1.range.location }
        tags = source.document.tags.filter { $0.source == .body }.sorted { $0.range.location < $1.range.location }
        references = source.document.footnoteReferences.sorted { $0.range.location < $1.range.location }
        var numbers: [String: Int] = [:]
        let defined = Set(source.document.footnotes.map(\.label))
        for reference in references where defined.contains(reference.label) && numbers[reference.label] == nil {
            numbers[reference.label] = numbers.count + 1
        }
        for footnote in source.document.footnotes where numbers[footnote.label] == nil {
            numbers[footnote.label] = numbers.count + 1
        }
        footnoteNumbers = numbers
    }

    // MARK: Notes and blocks

    func renderNote(into builder: inout DisplayBuilder) {
        if let frontMatter = document.frontMatter, depth == 0 {
            builder.marks.append(.init(source: frontMatter.range.location, display: builder.length))
            renderProperties(into: &builder)
        }
        renderBlocks(document.topLevelBlocks.filter { $0.kind != .frontMatter }, into: &builder)
        if depth == 0 { renderFootnotes(into: &builder) }
    }

    func renderBlocks(_ blocks: [Block], into builder: inout DisplayBuilder) {
        for block in blocks {
            if isBlockIDOnly(block) { continue }
            if case .footnoteDefinition = block.kind { continue }
            builder.newParagraph()
            if depth == 0 { builder.marks.append(.init(source: block.range.location, display: builder.length)) }
            render(block, into: &builder)
        }
    }

    private func render(_ block: Block, into builder: inout DisplayBuilder) {
        let start = builder.length
        switch block.kind {
        case .heading(let level):
            inline(headingContent(block), blockID: block.blockIDRange, prefix: .none, into: &builder)
            builder.addRun(.heading(level: level), from: start)
        case .paragraph:
            if let embed = soleEmbed(block) {
                renderEmbed(embed, into: &builder)
            } else {
                inline(block.range, blockID: block.blockIDRange, prefix: .whitespace, into: &builder)
            }
        case .list:
            renderList(block, into: &builder)
        case .listItem:
            renderListItem(block, into: &builder)
        case .blockQuote:
            inline(block.range, blockID: block.blockIDRange, prefix: .quote, into: &builder)
            builder.addRun(.quote, from: start)
        case .callout(let type):
            renderCallout(block, type: type, into: &builder)
        case .codeBlock(let fenced):
            renderCode(block, fenced: fenced, into: &builder)
        case .table:
            builder.appendAttachment(.table(table(block)))
        case .thematicBreak:
            builder.appendAttachment(.rule)
        case .html:
            verbatim(block.range, into: &builder)
            builder.addRun(.html, from: start)
        case .frontMatter, .footnoteDefinition, .tableRow:
            break
        }
        addTaint(sourceRange: block.range, displayStart: start, builder: &builder)
    }

    /// A paragraph that is only `^id` names the block above it; Obsidian hides it.
    private func isBlockIDOnly(_ block: Block) -> Bool {
        guard case .paragraph = block.kind else { return false }
        let trimmed = text.substring(with: block.range).trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("^"), trimmed.count > 1 else { return false }
        return trimmed.dropFirst().allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private func headingContent(_ block: Block) -> NSRange {
        let line = lineRanges(block.range)
        guard let first = line.first else { return block.range }
        let units = text.substring(with: first)
        let trimmed = units.drop { $0 == " " }
        if trimmed.hasPrefix("#") {
            // ATX: drop the opening hashes and the optional closing sequence.
            let leading = units.utf16.count - trimmed.utf16.count
            let hashes = trimmed.prefix { $0 == "#" }.utf16.count
            var start = first.location + leading + hashes
            while start < first.end, text.character(at: start) == 0x20 || text.character(at: start) == 0x09 {
                start += 1
            }
            var end = first.end
            while end > start, text.character(at: end - 1) == 0x20 { end -= 1 }
            var closing = end
            while closing > start, text.character(at: closing - 1) == 0x23 { closing -= 1 }
            if closing < end, closing == start || text.character(at: closing - 1) == 0x20 {
                end = closing
                while end > start, text.character(at: end - 1) == 0x20 { end -= 1 }
            }
            return NSRange(location: start, length: end - start)
        }
        // Setext: every line but the underline.
        guard line.count > 1, let last = line.dropLast().last else { return block.range }
        return NSRange(location: block.range.location, length: last.end - block.range.location)
    }

    // MARK: Lists

    private func renderList(_ list: Block, into builder: inout DisplayBuilder) {
        let items = document.blocks.filter {
            if case .listItem = $0.kind, $0.depth >= 1, NSLocationInRange($0.range.location, list.range) { return true }
            return false
        }
        for (index, item) in items.enumerated() {
            if index > 0 { builder.newParagraph() }
            let ownEnd = items.dropFirst(index + 1).first { $0.range.location < item.range.end }?.range.location
            var own = item.range
            if let ownEnd { own.length = ownEnd - own.location }
            renderListItem(item, own: own, into: &builder)
        }
    }

    private func renderListItem(_ item: Block, own: NSRange? = nil, into builder: inout DisplayBuilder) {
        let start = builder.length
        var range = own ?? item.range
        while range.length > 0, isSpace(text.character(at: range.end - 1)) { range.length -= 1 }
        let task = document.tasks.first { $0.markerRange.location >= range.location && $0.markerRange.end <= range.end }
        let markerEnd = listMarkerEnd(range)
        let marker = text.substring(with: NSRange(location: range.location, length: markerEnd - range.location))
            .trimmingCharacters(in: .whitespaces)
        var contentStart = markerEnd
        if let task {
            contentStart = task.markerRange.end
            while contentStart < range.end, text.character(at: contentStart) == 0x20 { contentStart += 1 }
            let label = text.substring(with: NSRange(location: contentStart, length: range.end - contentStart))
            builder.appendAttachment(
                .taskBox(checked: task.isChecked, sourceOffset: task.markerRange.location, label: label))
        } else if let first = marker.first, first.isNumber {
            builder.append(marker)
        } else {
            builder.append("\u{2022}")
        }
        builder.append("\t")
        inline(
            NSRange(location: contentStart, length: range.end - contentStart), blockID: item.blockIDRange,
            prefix: .whitespace, into: &builder)
        builder.addRun(.listItem(depth: max(1, item.depth)), from: start)
    }

    /// The offset after a list item's marker (`-`, `*`, `+`, `1.`, `1)`) and its spaces.
    private func listMarkerEnd(_ range: NSRange) -> Int {
        var offset = range.location
        while offset < range.end, text.character(at: offset) == 0x20 || text.character(at: offset) == 0x09 {
            offset += 1
        }
        if offset < range.end, [0x2D, 0x2A, 0x2B].contains(text.character(at: offset)) {
            offset += 1
        } else {
            while offset < range.end, isDigit(text.character(at: offset)) { offset += 1 }
            if offset < range.end, [0x2E, 0x29].contains(text.character(at: offset)) { offset += 1 }
        }
        while offset < range.end, text.character(at: offset) == 0x20 || text.character(at: offset) == 0x09 {
            offset += 1
        }
        return offset
    }

    // MARK: Callouts and code

    private func renderCallout(_ block: Block, type: String, into builder: inout DisplayBuilder) {
        let start = builder.length
        let lines = lineRanges(block.range)
        guard let first = lines.first else { return }
        let callout = document.callouts.first { $0.range.location == block.range.location }
        let known = ["note", "tip", "warning", "danger", "quote"]
        let shown = known.contains(type) ? type : "note"
        builder.appendAttachment(.calloutIcon(type: shown))
        builder.append(" ")
        let titleStart = builder.length
        if let title = callout?.title, !title.isEmpty {
            let titleRange = (text.substring(with: first) as NSString).range(of: title, options: .backwards)
            if titleRange.location != NSNotFound {
                inline(
                    NSRange(location: first.location + titleRange.location, length: titleRange.length), blockID: nil,
                    prefix: .none, into: &builder)
            } else {
                builder.append(title)
            }
        } else {
            builder.append(type.prefix(1).uppercased() + type.dropFirst())
        }
        builder.addRun(.calloutTitle, from: titleStart)
        if lines.count > 1, let second = lines.dropFirst().first {
            builder.append(DisplayBuilder.lineSeparator)
            inline(
                NSRange(location: second.location, length: block.range.end - second.location),
                blockID: block.blockIDRange, prefix: .quote, into: &builder)
        }
        builder.addRun(.callout(type: shown), from: start)
    }

    private func renderCode(_ block: Block, fenced: Bool, into builder: inout DisplayBuilder) {
        let start = builder.length
        var lines = lineRanges(block.range)
        var indent = 4
        if fenced, let opening = lines.first {
            let line = text.substring(with: opening)
            indent = line.prefix { $0 == " " }.count
            let trimmed = line.dropFirst(indent)
            let fence = trimmed.prefix { $0 == "`" || $0 == "~" }
            lines.removeFirst()
            if let closing = lines.last {
                let last = text.substring(with: closing).trimmingCharacters(in: .whitespaces)
                if last.count >= fence.count, last.allSatisfy({ String($0) == String(fence.first ?? "`") }) {
                    lines.removeLast()
                }
            }
        }
        for (index, line) in lines.enumerated() {
            if index > 0 { builder.append(DisplayBuilder.lineSeparator) }
            var location = line.location
            var removed = 0
            while removed < indent, location < line.end, text.character(at: location) == 0x20 {
                location += 1
                removed += 1
            }
            builder.append(text.substring(with: NSRange(location: location, length: line.end - location)))
        }
        if builder.length == start { builder.append(" ") }
        builder.addRun(.codeBlock, from: start)
    }

    private func verbatim(_ range: NSRange, into builder: inout DisplayBuilder) {
        for (index, line) in lineRanges(range).enumerated() {
            if index > 0 { builder.append(DisplayBuilder.lineSeparator) }
            builder.append(text.substring(with: line))
        }
    }

    // MARK: Tables and properties

    private func table(_ block: Block) -> ReadingTable {
        var rows: [[NSRange]] = lineRanges(block.range).map { cells(in: $0) }
        guard rows.count >= 2 else { return ReadingTable(header: [], rows: [], alignments: []) }
        let header = rows.removeFirst()
        let delimiter = rows.removeFirst()
        let alignments: [ReadingTable.Alignment] = delimiter.map { range in
            let cell = text.substring(with: range)
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): return .center
            case (false, true): return .trailing
            default: return .leading
            }
        }
        return ReadingTable(
            header: header.map { cell($0) }, rows: rows.map { $0.map { cell($0) } }, alignments: alignments)
    }

    private func cell(_ range: NSRange) -> ReadingTable.Cell {
        var cellBuilder = DisplayBuilder()
        inline(range, blockID: nil, prefix: .none, into: &cellBuilder)
        addTaint(sourceRange: range, displayStart: 0, builder: &cellBuilder)
        return ReadingTable.Cell(text: cellBuilder.out as String, runs: cellBuilder.runs)
    }

    /// A table row's cells, trimmed, split on `|` outside code spans and not escaped.
    private func cells(in line: NSRange) -> [NSRange] {
        var start = line.location
        var end = line.end
        while start < end, text.character(at: start) == 0x20 { start += 1 }
        while end > start, text.character(at: end - 1) == 0x20 { end -= 1 }
        if start < end, text.character(at: start) == 0x7C { start += 1 }
        if end > start, text.character(at: end - 1) == 0x7C, end - 2 < start || text.character(at: end - 2) != 0x5C {
            end -= 1
        }
        var cells: [NSRange] = []
        var cellStart = start
        var inCode = false
        var offset = start
        while offset < end {
            let unit = text.character(at: offset)
            if unit == 0x5C {
                offset += 2
                continue
            }
            if unit == 0x60 { inCode.toggle() }
            if unit == 0x7C, !inCode {
                cells.append(trimmed(NSRange(location: cellStart, length: offset - cellStart)))
                cellStart = offset + 1
            }
            offset += 1
        }
        cells.append(trimmed(NSRange(location: cellStart, length: max(0, end - cellStart))))
        return cells
    }

    private func renderProperties(into builder: inout DisplayBuilder) {
        var rows: [[ReadingTable.Cell]] = []
        for property in document.properties {
            let name = ReadingTable.Cell(text: property.name, runs: [])
            var valueBuilder = DisplayBuilder()
            switch property.value {
            case .empty:
                break
            case .scalar, .list:
                for (index, range) in property.valueRanges.enumerated() {
                    if index > 0 { valueBuilder.append(", ") }
                    inline(range, blockID: nil, prefix: .none, into: &valueBuilder)
                }
            case .unsupported(let lines):
                var value = lines
                if let colon = value.firstIndex(of: ":") { value = String(value[value.index(after: colon)...]) }
                var shown = value.trimmingCharacters(in: .whitespacesAndNewlines)
                // A block scalar's indicator (`|`, `>-`) is syntax; its lines are the value.
                if let first = shown.split(separator: "\n", maxSplits: 1).first,
                    first.trimmingCharacters(in: .whitespaces).allSatisfy({ "|>+-0123456789".contains($0) }),
                    let newline = shown.firstIndex(of: "\n")
                {
                    shown = String(shown[shown.index(after: newline)...])
                }
                shown =
                    shown
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .joined(separator: "\n")
                valueBuilder.append(shown, [.code])
            }
            rows.append([name, ReadingTable.Cell(text: valueBuilder.out as String, runs: valueBuilder.runs)])
        }
        guard !rows.isEmpty else { return }
        builder.appendAttachment(
            .table(ReadingTable(header: [], rows: rows, alignments: [.leading, .leading], isProperties: true)))
    }

    // MARK: Footnotes

    private func renderFootnotes(into builder: inout DisplayBuilder) {
        let footnotes = document.footnotes.sorted {
            (footnoteNumbers[$0.label] ?? 0) < (footnoteNumbers[$1.label] ?? 0)
        }
        guard !footnotes.isEmpty else { return }
        builder.newParagraph()
        builder.appendAttachment(.rule)
        for footnote in footnotes {
            builder.newParagraph()
            let start = builder.length
            builder.append("\(footnoteNumbers[footnote.label] ?? 0).\t")
            inline(footnote.textRange, blockID: nil, prefix: .whitespace, into: &builder)
            builder.addRun(.footnoteDefinition, from: start)
            addTaint(sourceRange: footnote.range, displayStart: start, builder: &builder)
        }
    }

    // MARK: Embeds

    /// The embed a paragraph holds when the paragraph is only that embed.
    private func soleEmbed(_ block: Block) -> Link? {
        let trimmed = trimmed(block.range)
        return links.first { $0.kind == .embed && $0.range == trimmed }
    }

    private func renderEmbed(_ link: Link, into builder: inout DisplayBuilder) {
        let key = link.targetKey ?? ""
        let note: EmbeddedNote?
        switch source.reviewedEmbeds[link.range] {
        case .note(let exact):
            note = exact
        case .attachment:
            inline(link.range, blockID: nil, prefix: .none, into: &builder)
            return
        case .unavailable:
            note = nil
        case nil:
            if !source.allowsLinkActions || ReadingFile.attachmentName(link) != nil || link.scheme != nil
                || link.syntax != .wikilink
            {
                inline(link.range, blockID: nil, prefix: .none, into: &builder)
                return
            }
            if key.isEmpty || key == source.titleKey {
                builder.append("Can't embed a note in itself.", [.message])
                return
            }
            note = source.notes[key]
        }
        guard depth == 0, let note else {
            let start = builder.length
            inline(link.range, blockID: nil, prefix: .none, into: &builder)
            if depth == 0 { builder.addRun(.unresolved, from: start) }
            return
        }
        var nestedSource = ReadingSource(text: note.text, document: note.document, titleKey: key)
        nestedSource.allowsLinkActions = source.allowsNestedLinkActions && note.allowsLinkActions
        let nested = ReadingPlanner(source: nestedSource, depth: 1)
        guard let blocks = nested.embeddedBlocks(link.anchor) else {
            builder.append(embedTitle(link, title: note.title), [.link(.note(link)), .unresolved])
            return
        }
        let start = builder.length
        builder.append(embedTitle(link, title: note.title), [.link(.note(link)), .embedTitle])
        for block in blocks {
            builder.append("\n")
            nested.render(block, into: &builder)
        }
        builder.addRun(.embed, from: start)
    }

    private func embedTitle(_ link: Link, title: String) -> String {
        switch link.anchor {
        case .heading(let heading): "\(title) \u{203A} \(heading)"
        case .block(let id): "\(title) \u{203A} ^\(id)"
        case nil: title
        }
    }

    /// The blocks an embed shows: the whole note, one heading's section, or one block.
    func embeddedBlocks(_ anchor: Link.Anchor?) -> [Block]? {
        let topLevel = document.topLevelBlocks.filter {
            if case .frontMatter = $0.kind { return false }
            if case .footnoteDefinition = $0.kind { return false }
            return !isBlockIDOnly($0)
        }
        switch anchor {
        case nil:
            return topLevel
        case .block(let id):
            return document.blocks.first { $0.blockID == id }.map { [$0] }
        case .heading(let heading):
            let key = TitleKey.make(heading)
            guard let index = topLevel.firstIndex(where: { $0.headingText.map(TitleKey.make) == key }),
                case .heading(let level) = topLevel[index].kind
            else { return nil }
            var section = [topLevel[index]]
            for block in topLevel[(index + 1)...] {
                if case .heading(let next) = block.kind, next <= level { break }
                section.append(block)
            }
            return section
        }
    }

    // MARK: Inline text

    enum LinePrefix {
        case none
        /// Leading spaces and tabs on every line.
        case whitespace
        /// `>` markers and one space after each, then leading spaces.
        case quote
    }

    private struct Edit {
        var range: NSRange
        var replacement: String
        var roles: [ReadingRole]
        var attachment: ReadingAttachment.Kind?
        var remote: RemoteImage?
    }

    /// Copies `range` into `builder` with its syntax hidden and its inline roles applied.
    func inline(_ range: NSRange, blockID: NSRange?, prefix: LinePrefix, into builder: inout DisplayBuilder) {
        guard range.length > 0 else { return }
        var claimed: [Edit] = []
        var styles: [(NSRange, ReadingRole)] = []

        for link in slice(links, in: range) where link.range.end <= range.end {
            claimed.append(contentsOf: linkEdits(link, styles: &styles))
        }
        for reference in slice(references, in: range) where reference.range.end <= range.end {
            if let number = footnoteNumbers[reference.label] {
                claimed.append(Edit(range: reference.range, replacement: "\(number)", roles: [.footnoteReference]))
            }
        }
        if let blockID, NSLocationInRange(blockID.location, range) {
            var start = blockID.location
            while start > range.location, text.character(at: start - 1) == 0x20 { start -= 1 }
            claimed.append(
                Edit(range: NSRange(location: start, length: blockID.end - start), replacement: "", roles: []))
        }
        var edits = claimed
        func claim(_ edit: Edit) {
            guard edit.range.length > 0,
                !edits.contains(where: { NSIntersectionRange($0.range, edit.range).length > 0 })
            else { return }
            edits.append(edit)
        }
        var codeSpans: [NSRange] = []
        for span in slice(spans, in: range) where span.range.end <= range.end {
            if edits.contains(where: { NSIntersectionRange($0.range, span.range) == span.range }) { continue }
            let (open, close) = markers(span)
            guard open + close <= span.range.length else { continue }
            claim(Edit(range: NSRange(location: span.range.location, length: open), replacement: "", roles: []))
            claim(Edit(range: NSRange(location: span.range.end - close, length: close), replacement: "", roles: []))
            let inner = NSRange(location: span.range.location + open, length: span.range.length - open - close)
            if span.kind == .code { codeSpans.append(span.range) }
            if let role = role(span.kind) { styles.append((inner, role)) }
        }
        for tag in slice(tags, in: range) where tag.range.end <= range.end {
            styles.append((tag.range, .tag))
        }
        let lines = lineRanges(range)
        for (index, line) in lines.enumerated() {
            if index > 0 {
                let previous = lines[index - 1]
                claim(
                    Edit(
                        range: NSRange(location: previous.end, length: line.location - previous.end),
                        replacement: DisplayBuilder.lineSeparator, roles: []))
            }
            let contentStart = prefixEnd(line, prefix, first: index == 0)
            claim(
                Edit(
                    range: NSRange(location: line.location, length: contentStart - line.location), replacement: "",
                    roles: []))
        }
        // Backslash escapes outside code and links.
        var offset = range.location
        while offset < range.end - 1 {
            if text.character(at: offset) == 0x5C, isASCIIPunctuation(text.character(at: offset + 1)),
                !codeSpans.contains(where: { NSLocationInRange(offset, $0) })
            {
                claim(Edit(range: NSRange(location: offset, length: 1), replacement: "", roles: []))
                offset += 2
            } else {
                offset += 1
            }
        }

        // Write the text and its edits in order, keeping a map from source to display.
        // An insertion (an arrow after a URL) goes before an edit that starts where it does.
        edits.sort { ($0.range.location, $0.range.length) < ($1.range.location, $1.range.length) }
        var pieces: [(source: NSRange, display: NSRange, copied: Bool)] = []
        var cursor = range.location
        for edit in edits where edit.range.location >= cursor {
            if edit.range.location > cursor {
                let copy = NSRange(location: cursor, length: edit.range.location - cursor)
                let start = builder.length
                builder.append(text.substring(with: copy))
                pieces.append((copy, NSRange(location: start, length: copy.length), true))
            }
            let start = builder.length
            if let attachment = edit.attachment {
                if let remote = edit.remote {
                    builder.remoteImages.append(remote)
                    builder.appendAttachment(.remoteImage(index: builder.remoteImages.count - 1), edit.roles)
                } else {
                    builder.appendAttachment(attachment, edit.roles)
                }
            } else {
                builder.append(edit.replacement, edit.roles)
            }
            pieces.append((edit.range, NSRange(location: start, length: builder.length - start), false))
            cursor = edit.range.end
        }
        if cursor < range.end {
            let copy = NSRange(location: cursor, length: range.end - cursor)
            let start = builder.length
            builder.append(text.substring(with: copy))
            pieces.append((copy, NSRange(location: start, length: copy.length), true))
        }

        let total = builder.length
        // A style starts after any piece that ends at its start, so it never takes an inserted arrow.
        func displayStart(_ offset: Int) -> Int {
            for piece in pieces {
                if offset < piece.source.location { return piece.display.location }
                if offset < piece.source.end {
                    return piece.copied
                        ? piece.display.location + offset - piece.source.location : piece.display.location
                }
            }
            return total
        }
        func displayEnd(_ offset: Int) -> Int {
            var end = pieces.first?.display.location ?? total
            for piece in pieces {
                if offset <= piece.source.location { return end }
                if offset <= piece.source.end {
                    return piece.copied ? piece.display.location + offset - piece.source.location : piece.display.end
                }
                end = piece.display.end
            }
            return end
        }
        for (sourceRange, role) in styles {
            let start = displayStart(sourceRange.location)
            let end = displayEnd(sourceRange.end)
            if end > start {
                builder.runs.append(ReadingRun(range: NSRange(location: start, length: end - start), role: role))
            }
        }
    }

    /// The edits that show a link: its display text with link roles in place of its syntax.
    private func linkEdits(_ link: Link, styles: inout [(NSRange, ReadingRole)]) -> [Edit] {
        guard source.allowsLinkActions else { return [] }
        let tainted = isTainted(link.range)
        if link.kind == .embed {
            switch source.reviewedEmbeds[link.range] {
            case .attachment(let name, let contentType, _):
                let kind: ReadingAttachment.Kind =
                    contentType == "application/pdf" ? .pdf(name: name) : .image(name: name)
                return [Edit(range: link.range, replacement: "", roles: [], attachment: kind)]
            case .unavailable:
                return [Edit(range: link.range, replacement: link.display ?? link.target, roles: [.unresolved])]
            case .note:
                return [Edit(range: link.range, replacement: wikilinkText(link), roles: [.link(.note(link))])]
            case nil: break
            }
            if let name = ReadingFile.attachmentName(link) {
                if depth == 0, source.attachments[name] != nil {
                    let kind: ReadingAttachment.Kind = ReadingFile.isPDF(name) ? .pdf(name: name) : .image(name: name)
                    return [Edit(range: link.range, replacement: "", roles: [], attachment: kind)]
                }
                return [Edit(range: link.range, replacement: name, roles: [.unresolved])]
            }
            if let scheme = link.scheme, let url = URL(string: link.target) {
                if scheme == "https", depth == 0 {
                    return [
                        Edit(
                            range: link.range, replacement: "", roles: [], attachment: .remoteImage(index: 0),
                            remote: RemoteImage(url: url, isTainted: tainted))
                    ]
                }
                let shown = link.display ?? link.target
                return [
                    Edit(range: link.range, replacement: shown, roles: [.link(.url(url))]),
                    Edit(
                        range: NSRange(location: link.range.end, length: 0), replacement: arrow(scheme), roles: [.arrow]
                    ),
                ]
            }
        }
        switch link.syntax {
        case .wikilink:
            return [Edit(range: link.range, replacement: wikilinkText(link), roles: [.link(.note(link))])]
        case .autolink:
            guard URL(string: link.target) != nil else { return [] }
            return [
                Edit(range: NSRange(location: link.range.location, length: 1), replacement: "", roles: []),
                Edit(
                    range: NSRange(location: link.range.end - 1, length: 1), replacement: arrow(link.scheme),
                    roles: [.arrow]),
            ] + style(NSRange(location: link.range.location + 1, length: link.range.length - 2), link, &styles)
        case .url:
            guard let url = URL(string: link.target) else { return [] }
            styles.append((link.range, .link(.url(url))))
            let suffix = arrow(link.scheme)
            return suffix.isEmpty
                ? [] : [Edit(range: NSRange(location: link.range.end, length: 0), replacement: suffix, roles: [.arrow])]
        case .markdown:
            let open = link.kind == .embed ? 2 : 1
            let close = markdownTextEnd(link)
            guard close > link.range.location + open else {
                return [Edit(range: link.range, replacement: link.display ?? link.target, roles: [.link(target(link))])]
            }
            return [
                Edit(range: NSRange(location: link.range.location, length: open), replacement: "", roles: []),
                Edit(
                    range: NSRange(location: close, length: link.range.end - close), replacement: arrow(link.scheme),
                    roles: link.scheme.map { ["http", "https"].contains($0) } == true ? [.arrow] : []),
            ]
                + style(
                    NSRange(location: link.range.location + open, length: close - link.range.location - open), link,
                    &styles)
        }
    }

    private func style(_ range: NSRange, _ link: Link, _ styles: inout [(NSRange, ReadingRole)]) -> [Edit] {
        styles.append((range, .link(target(link))))
        return []
    }

    private func target(_ link: Link) -> ReadingLink {
        if link.scheme != nil, let url = URL(string: link.target) { return .url(url) }
        return .note(link)
    }

    /// The arrow after a link that opens the browser.
    private func arrow(_ scheme: String?) -> String {
        guard let scheme, scheme == "http" || scheme == "https" else { return "" }
        return "\u{2009}\u{2197}"
    }

    /// Obsidian's display for a wikilink: its display text, or its target and anchor.
    private func wikilinkText(_ link: Link) -> String {
        if let display = link.display, !display.isEmpty { return display }
        switch link.anchor {
        case .heading(let heading): return link.target.isEmpty ? heading : "\(link.target) \u{203A} \(heading)"
        case .block(let id): return link.target.isEmpty ? "^\(id)" : "\(link.target) \u{203A} ^\(id)"
        case nil: return link.target
        }
    }

    /// The `]` that closes a Markdown link's text (before `(destination)` or `[reference]`).
    private func markdownTextEnd(_ link: Link) -> Int {
        var offset = link.targetRange.location > link.range.location ? link.targetRange.location : link.range.end
        while offset > link.range.location {
            offset -= 1
            if text.character(at: offset) == 0x5D, offset + 1 < link.range.end,
                [0x28, 0x5B].contains(text.character(at: offset + 1))
            {
                return offset
            }
        }
        return link.range.location
    }

    private func markers(_ span: InlineSpan) -> (Int, Int) {
        switch span.kind {
        case .emphasis: return (1, 1)
        case .strong, .highlight: return (2, 2)
        case .strikethrough:
            let count = min(2, run(of: 0x7E, at: span.range.location, limit: span.range.end))
            return (count, count)
        case .code:
            let count = run(of: 0x60, at: span.range.location, limit: span.range.end)
            var open = count
            var close = count
            let innerStart = span.range.location + count
            let innerEnd = span.range.end - count
            if innerEnd - innerStart >= 2, text.character(at: innerStart) == 0x20,
                text.character(at: innerEnd - 1) == 0x20
            {
                open += 1
                close += 1
            }
            return (open, close)
        case .html: return (0, 0)
        }
    }

    private func role(_ kind: InlineSpan.Kind) -> ReadingRole? {
        switch kind {
        case .emphasis: .emphasis
        case .strong: .strong
        case .strikethrough: .strikethrough
        case .code: .code
        case .highlight: .highlight
        case .html: nil
        }
    }

    // MARK: Provenance

    private func isTainted(_ range: NSRange) -> Bool {
        source.taint.contains { $0.label != .firstParty && $0.start < range.end && $0.end > range.location }
    }

    /// Marks the display text of `sourceRange` with the taint of the runs it overlaps. A block
    /// shown whole takes the strongest label it holds, so the margin rule sits beside it.
    private func addTaint(sourceRange: NSRange, displayStart: Int, builder: inout DisplayBuilder) {
        let overlapping = source.taint.filter {
            $0.label != .firstParty && $0.start < sourceRange.end && $0.end > sourceRange.location
        }
        guard !overlapping.isEmpty, builder.length > displayStart else { return }
        let covers = overlapping.contains { $0.start <= sourceRange.location && $0.end >= sourceRange.end }
        let label: EditorTaint = covers && overlapping.allSatisfy({ $0.label == .thirdParty }) ? .thirdParty : .mixed
        builder.runs.append(
            ReadingRun(
                range: NSRange(location: displayStart, length: builder.length - displayStart), role: .taint(label)))
    }

    // MARK: Text helpers

    /// The content ranges of the lines in `range`, line endings excluded.
    func lineRanges(_ range: NSRange) -> [NSRange] {
        var lines: [NSRange] = []
        var start = range.location
        var offset = range.location
        while offset < range.end {
            let unit = text.character(at: offset)
            if unit == 0x0A || unit == 0x0D {
                lines.append(NSRange(location: start, length: offset - start))
                if unit == 0x0D, offset + 1 < range.end, text.character(at: offset + 1) == 0x0A { offset += 1 }
                start = offset + 1
            }
            offset += 1
        }
        lines.append(NSRange(location: start, length: range.end - start))
        return lines
    }

    private func prefixEnd(_ line: NSRange, _ prefix: LinePrefix, first: Bool) -> Int {
        var offset = line.location
        switch prefix {
        case .none:
            return offset
        case .whitespace:
            if first { return offset }
        case .quote:
            while true {
                var probe = offset
                while probe < line.end, probe - offset < 3, text.character(at: probe) == 0x20 { probe += 1 }
                guard probe < line.end, text.character(at: probe) == 0x3E else { break }
                offset = probe + 1
                if offset < line.end, text.character(at: offset) == 0x20 { offset += 1 }
            }
        }
        while offset < line.end, text.character(at: offset) == 0x20 || text.character(at: offset) == 0x09 {
            offset += 1
        }
        return offset
    }

    private func trimmed(_ range: NSRange) -> NSRange {
        var start = range.location
        var end = range.end
        while start < end, isSpace(text.character(at: start)) { start += 1 }
        while end > start, isSpace(text.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    private func run(of unit: UInt16, at offset: Int, limit: Int) -> Int {
        var count = 0
        while offset + count < limit, text.character(at: offset + count) == unit { count += 1 }
        return count
    }

    private func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 || isLineEnd(unit) }
    private func isLineEnd(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0D }
    private func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }
    private func isASCIIPunctuation(_ unit: UInt16) -> Bool {
        (0x21...0x2F).contains(unit) || (0x3A...0x40).contains(unit) || (0x5B...0x60).contains(unit)
            || (0x7B...0x7E).contains(unit)
    }

    /// The elements of a list sorted by range location whose range starts inside `range`.
    private func slice<T>(_ items: [T], in range: NSRange) -> ArraySlice<T> where T: HasRange {
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            if items[middle].range.location < range.location { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < items.count, items[end].range.location < range.end { end += 1 }
        return items[low..<end]
    }
}

protocol HasRange {
    var range: NSRange { get }
}

extension Link: HasRange {}
extension InlineSpan: HasRange {}
extension Tag: HasRange {}
extension FootnoteReference: HasRange {}

extension NSRange {
    var end: Int { location + length }
}
