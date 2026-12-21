import AppKit
import HaloNotes

/// Answers whether a wikilink or embed's note, and its heading or block anchor, exist.
/// An unresolved link gets a dotted underline, never a color.
public typealias SourceLinkResolver = @MainActor (Link) -> Bool

/// Styled source mode (design D5): syntax stays visible in `ink3`, text is styled by its
/// role, and the text never changes. The per-keystroke rule (R26): an edit restyles only
/// the block that holds it, on the main thread. When the scanner state at that block's
/// end changes (a fence or front matter delimiter typed or deleted), the following blocks
/// are restyled by a background scan over a copy of the text, applied viewport first in
/// chunks; a newer edit drops a stale pass (generation counter).
@MainActor public final class SourceStyler {
    public struct Diagnostics: Equatable, Sendable {
        /// Blocks the last edit scanned on the main thread.
        public internal(set) var mainThreadBlocksScanned = 0
        public internal(set) var backgroundPassesStarted = 0
        public internal(set) var backgroundPassesApplied = 0
        public internal(set) var backgroundPassesDropped = 0
    }

    /// Text up to this many UTF-16 units is styled in full on the main thread when loaded.
    static let synchronousLoadLimit = 64_000
    /// Blocks an edit may scan on the main thread before the rest goes to the background.
    static let mainBlockLimit = 8
    /// Spans applied per main-actor turn by a background pass.
    static let chunkSize = 64

    /// A block's start (where its scan begins, after the previous block) and the scanner state there.
    struct Entry: Sendable, Equatable {
        var start: Int
        var state: BlockScanner.State
    }

    /// One scanned block with everything needed to style it; plain `Sendable` data.
    struct Span: Sendable {
        var start: Int
        var end: Int
        var block: BlockScanner.ScannedBlock?
        var tokens: [BlockScanner.InlineToken]
        var links: [Link]
    }

    public private(set) var diagnostics = Diagnostics()
    public var resolver: SourceLinkResolver?
    public let readingStyle: ReadingStyle

    weak var textView: HaloTextView?
    private var palette: SourceStylePalette
    private var entries: [Entry] = []
    private var generation = 0
    private var dirty: Entry?
    private var dirtyEnd = 0
    /// Background passes not finished yet, a stale one included until it sees it is stale.
    private var passes: [Int: Task<Void, Never>] = [:]
    private var passID = 0

    public init(readingStyle: ReadingStyle, resolver: SourceLinkResolver? = nil) {
        self.readingStyle = readingStyle
        self.resolver = resolver
        palette = SourceStylePalette(style: readingStyle)
    }

    /// Styles the whole text, for a newly loaded note, a size change or new link targets.
    public func styleAll() {
        guard let storage = textView?.textStorage else { return }
        generation += 1
        palette = SourceStylePalette(style: readingStyle)
        entries = []
        if storage.length <= Self.synchronousLoadLimit {
            dirty = nil
            let text = storage.mutableString as NSString
            var spans: [Span] = []
            var entry = Entry(start: 0, state: .initial)
            while entry.start < text.length {
                let (span, next) = Self.plan(text, from: entry)
                spans.append(span)
                entries.append(entry)
                guard let next else { break }
                entry = next
            }
            edit(storage) { for span in spans { apply(span, in: storage) } }
        } else {
            dirty = Entry(start: 0, state: .initial)
            dirtyEnd = 0
            scheduleBackground()
        }
    }

    /// Waits until no background pass is running (tests and snapshots).
    public func waitUntilIdle() async {
        while let current = passes.values.first {
            await current.value
        }
    }

    // MARK: Edits

    /// Called by `HaloTextView` after each text change: `editedRange` is the new text's range.
    func textDidChange(editedRange: NSRange, changeInLength delta: Int) {
        guard let storage = textView?.textStorage else { return }
        generation += 1
        let text = storage.mutableString as NSString
        let location = editedRange.location
        let newEnd = editedRange.location + editedRange.length
        let oldEnd = newEnd - delta
        guard !entries.isEmpty else {
            styleAll()
            return
        }

        var first = Self.lastIndex(in: entries, atOrBefore: location)
        if first > 0, entries[first].start == location { first -= 1 }
        shiftEntries(after: location, oldEnd: oldEnd, delta: delta)
        let insideDirty = dirty.map { location >= $0.start } ?? false
        if var region = dirty, !insideDirty {
            region.start = region.start < oldEnd ? max(newEnd, region.start) : region.start + delta
            dirty = region
        }
        if dirtyEnd > location { dirtyEnd = dirtyEnd < oldEnd ? newEnd : dirtyEnd + delta }

        var entry = entries[first]
        var scanned: [Entry] = []
        var spans: [Span] = []
        var handOff: Entry?
        var converged: Int?
        while entry.start < text.length {
            if !insideDirty, let region = dirty, entry.start >= region.start {
                handOff = entry
                break
            }
            if entry.start >= newEnd, !scanned.isEmpty {
                let index = Self.lastIndex(in: entries, atOrBefore: entry.start)
                if !insideDirty, entries[index].start == entry.start, entries[index].state == entry.state, index > first
                {
                    converged = index
                    break
                }
                if insideDirty || spans.count >= Self.mainBlockLimit
                    || (entries[index].start == entry.start && entries[index].state != entry.state)
                {
                    handOff = entry
                    break
                }
            }
            let (span, next) = Self.plan(text, from: entry)
            spans.append(span)
            scanned.append(entry)
            guard let next else {
                entry = Entry(start: text.length, state: entry.state)
                break
            }
            entry = next
        }
        diagnostics.mainThreadBlocksScanned = spans.count
        edit(storage) { for span in spans { apply(span, in: storage) } }

        if insideDirty {
            dirtyEnd = max(dirtyEnd, entry.start)
            scheduleBackground()
            return
        }
        let replaceEnd: Int
        if let converged {
            replaceEnd = converged
        } else {
            let stop = handOff?.start ?? text.length
            replaceEnd = entries.firstIndex { $0.start >= stop && $0.start > entries[first].start } ?? entries.count
        }
        entries.replaceSubrange(first..<max(first, replaceEnd), with: scanned)
        if let handOff {
            // A pending region further on must still be rescanned: no convergence before it.
            if let pending = dirty, pending.start > handOff.start { dirtyEnd = max(dirtyEnd, pending.start + 1) }
            dirty = handOff
            dirtyEnd = max(dirtyEnd, handOff.start)
            scheduleBackground()
        } else if dirty != nil {
            scheduleBackground()
        }
    }

    private func shiftEntries(after location: Int, oldEnd: Int, delta: Int) {
        guard delta != 0 || oldEnd > location else { return }
        var kept: [Entry] = []
        kept.reserveCapacity(entries.count)
        for var entry in entries {
            if entry.start <= location {
                kept.append(entry)
            } else if entry.start >= oldEnd {
                entry.start += delta
                kept.append(entry)
            }
        }
        entries = kept
    }

    // MARK: Background pass

    private func scheduleBackground() {
        guard let region = dirty, let storage = textView?.textStorage else { return }
        passID += 1
        let id = passID
        let ticket = generation
        // A `String` crosses to the detached task; `NSString` is not `Sendable` (Swift 6.3 region isolation).
        let string = storage.string
        let old = entries.filter { $0.start >= region.start }
        let convergeFrom = dirtyEnd
        diagnostics.backgroundPassesStarted += 1
        passes[id] = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.planRun(NSString(string: string), from: region, old: old, convergeFrom: convergeFrom)
            }.value
            await self?.finish(result, ticket: ticket, id: id)
        }
    }

    private func finish(_ result: (spans: [Span], entries: [Entry], convergedAt: Int?), ticket: Int, id: Int) async {
        defer { passes[id] = nil }
        guard ticket == generation, let region = dirty, let storage = textView?.textStorage else {
            diagnostics.backgroundPassesDropped += 1
            return
        }
        let ordered = viewportFirst(result.spans)
        var index = 0
        while index < ordered.count {
            guard ticket == generation else {
                diagnostics.backgroundPassesDropped += 1
                return
            }
            let chunk = ordered[index..<min(index + Self.chunkSize, ordered.count)]
            edit(storage) { for span in chunk { apply(span, in: storage) } }
            // A newer pass must restyle at least what this one already styled.
            dirtyEnd = max(dirtyEnd, chunk.map(\.end).max() ?? 0)
            index += Self.chunkSize
            if index < ordered.count { await Task.yield() }
        }
        guard ticket == generation else {
            diagnostics.backgroundPassesDropped += 1
            return
        }
        let start = entries.firstIndex { $0.start >= region.start } ?? entries.count
        let end = result.convergedAt.flatMap { stop in entries.firstIndex { $0.start >= stop } } ?? entries.count
        entries.replaceSubrange(start..<max(start, end), with: result.entries)
        dirty = nil
        dirtyEnd = 0
        diagnostics.backgroundPassesApplied += 1
    }

    /// Scans from `region` until a block start and state equal an old entry at or after
    /// `convergeFrom`, or the end of the text.
    nonisolated static func planRun(_ text: NSString, from region: Entry, old: [Entry], convergeFrom: Int)
        -> (spans: [Span], entries: [Entry], convergedAt: Int?)
    {
        var spans: [Span] = []
        var entries: [Entry] = []
        var entry = region
        var oldIndex = 0
        while entry.start < text.length {
            if !spans.isEmpty, entry.start >= convergeFrom {
                while oldIndex < old.count, old[oldIndex].start < entry.start { oldIndex += 1 }
                if oldIndex < old.count, old[oldIndex] == entry { return (spans, entries, entry.start) }
            }
            let (span, next) = plan(text, from: entry)
            spans.append(span)
            entries.append(entry)
            guard let next else { break }
            entry = next
        }
        return (spans, entries, nil)
    }

    private func viewportFirst(_ spans: [Span]) -> [Span] {
        guard let visible = textView?.visibleCharacterRange, visible.length > 0 else { return spans }
        let middle = visible.location + visible.length / 2
        return spans.sorted { lhs, rhs in
            let left =
                NSIntersectionRange(NSRange(location: lhs.start, length: lhs.end - lhs.start), visible).length > 0
            let right =
                NSIntersectionRange(NSRange(location: rhs.start, length: rhs.end - rhs.start), visible).length > 0
            if left != right { return left }
            return abs(lhs.start - middle) < abs(rhs.start - middle)
        }
    }

    // MARK: Scanning

    /// The block that starts at `entry` with its tokens, and the entry after it (nil at the end).
    nonisolated static func plan(_ text: NSString, from entry: Entry) -> (Span, Entry?) {
        guard
            let block = BlockScanner.scanBlock(containing: entry.start, in: text, from: entry.start, state: entry.state)
        else {
            return (Span(start: entry.start, end: text.length, block: nil, tokens: [], links: []), nil)
        }
        let tokens = BlockScanner.tokens(of: block, in: text)
        let links = tokens.compactMap { token -> Link? in
            guard token.kind == .wikilink || token.kind == .embed else { return nil }
            return BlockScanner.wikilink(at: token.range.location, in: text, inTableRow: block.kind == .tableRow)
        }
        let span = Span(start: entry.start, end: block.next, block: block, tokens: tokens, links: links)
        return (span, block.next < text.length ? Entry(start: block.next, state: block.endState) : nil)
    }

    /// A block start at or before `offset` with the scanner state there, from the styled blocks;
    /// nil before the first styling. Entries past a pending background region may be stale, so
    /// at or after it the region's own start is used.
    func scanStart(atOrBefore offset: Int) -> (start: Int, state: BlockScanner.State)? {
        if let region = dirty, region.start <= offset { return (region.start, region.state) }
        guard !entries.isEmpty else { return nil }
        let entry = entries[Self.lastIndex(in: entries, atOrBefore: offset)]
        return entry.start <= offset ? (entry.start, entry.state) : nil
    }

    static func lastIndex(in entries: [Entry], atOrBefore offset: Int) -> Int {
        var low = 0
        var high = entries.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if entries[mid].start <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    // MARK: Attributes

    static let styleKeys: [NSAttributedString.Key] = [
        .font, .foregroundColor, .underlineStyle, .strikethroughStyle, .paragraphStyle, .haloBlockDecoration,
        .haloInlineFill,
    ]

    private func edit(_ storage: NSTextStorage, _ body: () -> Void) {
        storage.beginEditing()
        body()
        storage.endEditing()
    }

    private func apply(_ span: Span, in storage: NSTextStorage) {
        let length = storage.length
        let range = NSRange(
            location: min(span.start, length), length: max(0, min(span.end, length) - min(span.start, length)))
        guard range.length > 0 else { return }
        for key in Self.styleKeys { storage.removeAttribute(key, range: range) }
        storage.addAttributes(
            [.font: palette.body, .foregroundColor: palette.ink, .paragraphStyle: palette.bodyParagraph], range: range)
        guard let block = span.block, block.range.location + block.range.length <= length else { return }
        let text = storage.mutableString as NSString
        let blockRange = NSRange(location: block.range.location, length: min(block.next, length) - block.range.location)

        switch block.kind {
        case .heading(let level):
            storage.addAttributes(
                [.font: palette.headingFont(level: level), .paragraphStyle: palette.headingParagraph(level: level)],
                range: blockRange)
        case .codeBlock(let fenced):
            let opens = !fenced || block.entryState.fence == nil
            let closes = !fenced || block.endState.fence == nil || block.next >= length
            let decorated = fenced && !opens ? range : blockRange
            storage.addAttributes([.font: palette.mono, .paragraphStyle: palette.blockParagraph], range: decorated)
            decorate(decorated, in: storage, text: text, opens: opens, closes: closes)
            if fenced {
                if opens {
                    storage.addAttribute(.foregroundColor, value: palette.ink3, range: firstLine(of: block, text))
                }
                if block.endState.fence == nil {
                    storage.addAttribute(.foregroundColor, value: palette.ink3, range: lastLine(of: block, text))
                }
            }
        case .frontMatter:
            storage.addAttributes([.font: palette.mono, .foregroundColor: palette.ink2], range: blockRange)
            if !block.entryState.inFrontMatter {
                storage.addAttribute(.foregroundColor, value: palette.ink3, range: firstLine(of: block, text))
            }
            if !block.endState.inFrontMatter {
                storage.addAttribute(.foregroundColor, value: palette.ink3, range: lastLine(of: block, text))
            }
        case .blockQuote, .callout:
            storage.addAttribute(.paragraphStyle, value: palette.blockParagraph, range: blockRange)
            decorate(blockRange, in: storage, text: text, opens: true, closes: true)
        case .html:
            storage.addAttribute(.foregroundColor, value: palette.ink2, range: blockRange)
        case .thematicBreak:
            storage.addAttribute(.foregroundColor, value: palette.ink3, range: blockRange)
        case .paragraph, .listItem, .tableRow, .footnoteDefinition, .list, .table:
            break
        }

        var links = span.links[...]
        for token in span.tokens {
            var link: Link?
            if token.kind == .wikilink || token.kind == .embed, links.first?.range.location == token.range.location {
                link = links.popFirst()
            }
            applyToken(token, link: link, in: storage, text: text)
        }
    }

    /// Marks each paragraph in `range` with its place in the block for the lg 8 fill.
    private func decorate(_ range: NSRange, in storage: NSTextStorage, text: NSString, opens: Bool, closes: Bool) {
        var paragraphs: [NSRange] = []
        var position = range.location
        while position < range.location + range.length {
            let paragraph = text.paragraphRange(for: NSRange(location: position, length: 0))
            paragraphs.append(paragraph)
            position = paragraph.location + paragraph.length
        }
        for (index, paragraph) in paragraphs.enumerated() {
            let place = NoteBlockDecoration.at(
                line: index, of: paragraphs.count, opensBlock: opens, closesBlock: closes)
            storage.addAttribute(.haloBlockDecoration, value: place.rawValue, range: paragraph)
        }
    }

    private func firstLine(of block: BlockScanner.ScannedBlock, _ text: NSString) -> NSRange {
        let line = text.lineRange(for: NSRange(location: block.range.location, length: 0))
        return NSIntersectionRange(line, block.range)
    }

    private func lastLine(of block: BlockScanner.ScannedBlock, _ text: NSString) -> NSRange {
        let end = block.range.location + block.range.length
        let line = text.lineRange(for: NSRange(location: max(block.range.location, end - 1), length: 0))
        return NSIntersectionRange(line, block.range)
    }

    private func applyToken(_ token: BlockScanner.InlineToken, link: Link?, in storage: NSTextStorage, text: NSString) {
        let range = token.range
        let end = range.location + range.length
        switch token.kind {
        case .marker:
            storage.addAttribute(.foregroundColor, value: palette.ink3, range: range)
        case .codeSpan:
            storage.addAttributes([.font: palette.mono, .haloInlineFill: NoteInlineFill.token.rawValue], range: range)
            var open = range.location
            while open < end, text.character(at: open) == 0x60 { open += 1 }
            var close = end
            while close > open, text.character(at: close - 1) == 0x60 { close -= 1 }
            dim(NSRange(location: range.location, length: open - range.location), storage)
            dim(NSRange(location: close, length: end - close), storage)
        case .emphasis, .strong:
            let bold = token.kind == .strong
            storage.enumerateAttribute(.font, in: range) { value, run, _ in
                guard let font = value as? NSFont else { return }
                storage.addAttribute(.font, value: palette.font(font, bold: bold, italic: !bold), range: run)
            }
            let width = bold ? 2 : 1
            dimEnds(range, width: width, storage)
        case .strikethrough:
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            dimEnds(range, width: 2, storage)
        case .highlight:
            storage.addAttribute(.haloInlineFill, value: NoteInlineFill.highlight.rawValue, range: range)
            dimEnds(range, width: 2, storage)
        case .wikilink, .embed:
            styleWikilink(range, link: link, embed: token.kind == .embed, storage)
        case .link, .image:
            styleMarkdownLink(range, image: token.kind == .image, storage, text: text)
        case .autolink:
            underline(NSRange(location: range.location + 1, length: max(0, range.length - 2)), resolved: true, storage)
            dimEnds(range, width: 1, storage)
        case .url:
            underline(range, resolved: true, storage)
        case .tag:
            storage.addAttributes(
                [.foregroundColor: palette.ink2, .haloInlineFill: NoteInlineFill.token.rawValue], range: range)
        case .blockID, .footnoteReference:
            storage.addAttributes([.foregroundColor: palette.ink3, .font: palette.monoSmall], range: range)
        }
    }

    private func styleWikilink(_ range: NSRange, link: Link?, embed: Bool, _ storage: NSTextStorage) {
        let open = range.location + (embed ? 1 : 0)
        let innerStart = open + 2
        let innerEnd = range.location + range.length - 2
        guard innerEnd > innerStart else {
            dim(range, storage)
            return
        }
        let resolved = link.map { resolver?($0) ?? true } ?? true
        dim(NSRange(location: range.location, length: innerStart - range.location), storage)
        dim(NSRange(location: innerEnd, length: 2), storage)
        if let display = link?.display {
            let displayLength = (display as NSString).length
            let displayStart = innerEnd - displayLength
            dim(NSRange(location: innerStart, length: displayStart - innerStart), storage)
            underline(NSRange(location: displayStart, length: displayLength), resolved: resolved, storage)
        } else {
            underline(NSRange(location: innerStart, length: innerEnd - innerStart), resolved: resolved, storage)
        }
    }

    private func styleMarkdownLink(_ range: NSRange, image: Bool, _ storage: NSTextStorage, text: NSString) {
        let open = range.location + (image ? 1 : 0)
        let end = range.location + range.length
        var depth = 0
        var close = open
        while close < end {
            let unit = text.character(at: close)
            if unit == 0x5C {
                close += 2
                continue
            }
            if unit == 0x5B { depth += 1 }
            if unit == 0x5D {
                depth -= 1
                if depth == 0 { break }
            }
            close += 1
        }
        guard close < end else { return }
        dim(NSRange(location: range.location, length: open + 1 - range.location), storage)
        underline(NSRange(location: open + 1, length: close - open - 1), resolved: true, storage)
        dim(NSRange(location: close, length: end - close), storage)
    }

    private func underline(_ range: NSRange, resolved: Bool, _ storage: NSTextStorage) {
        guard range.length > 0 else { return }
        let style: NSUnderlineStyle = resolved ? .single : [.single, .patternDot]
        storage.addAttributes([.underlineStyle: style.rawValue, .foregroundColor: palette.ink], range: range)
    }

    private func dimEnds(_ range: NSRange, width: Int, _ storage: NSTextStorage) {
        guard range.length >= width * 2 else { return }
        dim(NSRange(location: range.location, length: width), storage)
        dim(NSRange(location: range.location + range.length - width, length: width), storage)
    }

    private func dim(_ range: NSRange, _ storage: NSTextStorage) {
        guard range.length > 0 else { return }
        storage.addAttribute(.foregroundColor, value: palette.ink3, range: range)
    }
}
