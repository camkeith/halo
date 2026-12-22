import Foundation
import HaloCore
import MLXLMCommon

/// Splits a reply into the text for the owner and the calls (add-agent-tools D2). The service and the gate read
/// replies with it. Nothing it holds may be logged.
///
/// Halo finds the calls itself and gives mlx-swift-lm one whole block at a time, because the library also takes other
/// dialects, loses track after an unreadable call and shows a call after an open backtick. The rules:
///
/// - Inside a closed code span or a closed fence, as CommonMark reads them, marks are a quotation: they stay text and
///   nothing runs.
/// - Inside `<think>...</think>`, code or not, a call was only considered: it is removed, not run and not counted. A
///   call after a `<think>` without an end is counted, and so is one before a `</think>` without a beginning.
/// - Everywhere else a mark never reaches the owner. A block is either a call or counted as malformed.
/// - **If it is unclear whether a call is quoted, it does not run.** It is counted, so the model writes it again. A call
///   runs only where every Markdown parser sees plain text, the place where the chat templates write it: at the
///   beginning of a line or right after the block before it, with no backtick and no tag before it in its paragraph,
///   and after no line that began with a tag (`judgeCall`). It also does not run in a quote or in what can be indented
///   code, or after a fence of which nobody can tell where it ends (`giveUp`).
/// - The spans that Halo finds itself therefore only decide what is shown, never alone what runs.
/// - After a block that does not parse as one call, nobody can tell which later mark was meant as a call and which
///   belongs to it. Later calls are counted and do not run, also after a call in doubt: the model writes them all again.
///
/// Every decision waits until no later text can change it, so a reply read in pieces gives what it gives as a whole.
/// The time grows with the length of the reply: `at` only moves forward except once at the end of unclosed code, a
/// search for a mark goes on where the last one stopped (`next`), and a block is read again only after it has grown by
/// a quarter (`read`).
struct ToolCallReader {
    private enum Mark: String, CaseIterable {
        case callOpen = "<tool_call>"
        case callClose = "</tool_call>"
        case functionOpen = "<function="
        case functionClose = "</function>"
        case parameterOpen = "<parameter="
        case parameterClose = "</parameter>"

        var bytes: [UInt8] { Array(rawValue.utf8) }
    }

    private enum Place: Equatable {
        case text
        /// After a run of this many backticks whose end has not been found.
        case span(Int)
        case fence(Fence)
        /// After a backtick that found no partner, up to the end of its block: nothing is code, no call runs.
        case doubt
        /// The same up to the end of the reply: a fence never closes, or may not be one, or may have ended before.
        case lost
        case thinking

        var isCode: Bool {
            switch self {
            case .span, .fence: true
            case .text, .doubt, .lost, .thinking: false
            }
        }
    }

    /// What a Markdown line stands in.
    private enum Container: Equatable {
        case quote
        /// A list item whose text begins this many columns in.
        case item(Int)
    }

    /// The beginning of a line up to its first character that is neither space nor the mark of a container.
    private struct Prefix {
        var containers: [Container] = []
        /// The columns between the last container and the text.
        var gap = 0
        var end: Int
        /// Four columns or more somewhere: code, or the paragraph goes on. Only the lines before could tell.
        var isDeep = false
        /// An ordered item that does not begin with 1. It cannot interrupt a paragraph.
        var isLaterItem = false

        var isQuoted: Bool { containers.contains(.quote) }
    }

    private struct Fence: Equatable {
        var character: UInt8
        var count: Int
        /// The index after the opening run.
        var end: Int
        var containers: [Container]
        var gap: Int
    }

    private enum FenceLine {
        case inside
        /// The index after the closing run.
        case closes(Int)
        /// Its containers may have ended, and the fence with them.
        case unclear
    }

    private enum Match {
        case no
        /// The text ends inside the mark.
        case partial
        /// The index after the mark.
        case whole(Int)
    }

    private enum Shape {
        /// The block is complete. The names are its parameters in order.
        case whole(end: Int, names: [String])
        case unfinished
        case broken(at: Int)
        /// JSON in the frame, another dialect.
        case foreign(end: Int)
        /// No call begins after the mark, so only the mark goes.
        case alone
    }

    /// What `next` remembers of a search: nothing lies between `from` and `found`, or `end` when nothing was found.
    private struct Search {
        var from = 0
        var found: Int?
        var end = 0
    }

    private static let marks = Mark.allCases.map { ($0, $0.bytes) }
    private static let thinkOpen = Array("<think>".utf8)
    private static let thinkClose = Array("</think>".utf8)
    private static let allMarks = marks.map(\.1) + [thinkOpen, thinkClose]
    private static let parameterLine = [newline] + Mark.parameterOpen.bytes
    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")
    private static let backtick = UInt8(ascii: "`")
    private static let bracket = UInt8(ascii: "<")

    private let format: ToolCallFormat
    private let tools: [[String: any Sendable]]
    private var text: [UInt8] = []
    /// Where the part ends that is being read. A block in thinking ends with the thinking at the latest.
    private var limit = 0
    private var ended = false
    /// How much of `text` the owner has, or will never get.
    private var shown = 0
    /// The next byte to look at.
    private var at = 0
    /// The length of the undecided text at the last try.
    private var undecided = 0
    private var place = Place.text
    /// Where the open code began.
    private var codeStart = 0
    private var placeAfterThinking = Place.text
    private var searches: [[UInt8]: Search] = [:]
    /// The last characters that were shown, as long as the longest mark without its end.
    private var tail: [UInt8] = []
    /// A block was just taken out, so `tail` and what follows could join to a mark.
    private var isSeam = false

    // The line and its block.
    private var checkedLine: Int?
    private var lineStart = 0
    private var followsBlank = true
    /// Each line up to the next blank one can be a row, and no span goes on from one row into the next.
    private var isTable = false
    /// The line before was a heading, which is a block of its own.
    private var followsHeading = false
    /// Halo may be wrong about the spans in this block: a backtick in it found no partner or follows a tag or a link,
    /// or the block can be indented code or a link definition. No backtick opens a span any more and no call runs.
    private var isUnclear = false
    // What stands in the block so far.
    private var hasBacktick = false
    private var hasTag = false
    private var hasLink = false
    /// The block stands in a quote. A call in it does not run.
    private var isQuote = false
    /// A line began with a tag, so what follows can be raw HTML, in which there is neither span nor fence.
    private var hasHTML = false
    /// Where the last whole call or the thinking ended. A call may follow in the same line.
    private var blockEnd = 0
    /// Where the rest of a line begins after a removed block or the thinking. `beginRest` has still to look at it.
    private var restStart: Int?
    /// No later call runs.
    private var isBroken = false
    private(set) var calls: [ToolCall] = []
    /// Calls that were cut off, that do not parse, that repeat a parameter, that stand without their frame, in doubt
    /// or after an unreadable call, or that name a tool not in `tools`.
    private(set) var malformed = 0
    /// Of these, whole calls that were refused because text stands before them in their line, because a line above them
    /// in their paragraph holds code in backticks, or because of another doubt, a stray backtick included. `make catalog` shows what each rule costs.
    private(set) var behindText = 0
    private(set) var underBacktick = 0
    private(set) var inDoubt = 0

    init(format: ToolCallFormat, tools: [LLMTool]) {
        self.format = format
        self.tools = tools.map(\.parserSchema)
    }

    /// Adds the next piece of the reply; returns the text outside calls that is certain so far.
    mutating func read(_ piece: String) -> String {
        text += piece.utf8
        // A long block is not read again for every piece.
        if undecided > 256, text.count - at < undecided + undecided / 4 { return "" }
        return take()
    }

    /// Ends the reply; returns the text it held back.
    mutating func finish() -> String {
        ended = true
        return take()
    }

    private mutating func take() -> String {
        limit = text.count
        var visible: [UInt8] = []
        while let block = nextBlock() {
            show(upTo: block.lowerBound, in: &visible)
            (shown, at, isSeam, restStart) = (block.upperBound, block.upperBound, true, block.upperBound)
        }
        undecided = limit - at
        // Text before `settled` holds no mark but quoted ones. After it, text goes out up to the next mark.
        let settled = place.isCode ? codeStart : at
        if ended {
            show(upTo: limit, in: &visible)
        } else if !isSeam {
            show(upTo: firstMark(from: max(shown, settled)), in: &visible)
        }
        return String(decoding: visible, as: UTF8.self)
    }

    private mutating func show(upTo end: Int, in visible: inout [UInt8]) {
        visible += text[shown..<end]
        tail = Array((tail + text[max(shown, end - 11)..<end]).suffix(11))
        shown = end
    }

    // MARK: The walk

    /// Moves on to the next block outside code and judges it. Nil when the text ends or only more of it can decide.
    private mutating func nextBlock() -> Range<Int>? {
        while true {
            if isSeam {
                guard let joined = joinedMark() else { return nil }
                isSeam = false
                if !joined.isEmpty { return joined }
            }
            guard at < limit else {
                guard ended, place.isCode else { return nil }
                if case .span = place { leaveSpan() } else { giveUp() }
                continue
            }
            if place != .lost, place != .thinking {
                // On its own a carriage return ends a line in Markdown. Halo does not follow lines made that way.
                if at > 0, text[at - 1] == Self.carriageReturn, text[at] != Self.newline {
                    giveUp()
                    continue
                }
                if startsLine(at), checkedLine != at {
                    let line = at
                    guard beginLine() else { return nil }
                    if at != line || checkedLine != line { continue }
                }
                if restStart == at {
                    guard beginRest() else { return nil }
                    continue
                }
            }
            let byte = text[at]
            switch place {
            case .text, .doubt, .lost, .thinking:
                if byte == Self.bracket {
                    if let mark = mark(at, ended: ended) {
                        return place == .thinking ? judgeThought(mark) : judge(mark)
                    }
                    guard passBracket() else { return nil }
                } else if place == .text {
                    guard passText(byte) else { return nil }
                } else {
                    at += 1
                }
            case .span(let count):
                guard byte == Self.backtick else {
                    at += 1
                    continue
                }
                let end = run(of: byte, from: at)
                guard end < limit || ended else { return nil }
                if end - at == count { place = .text }
                at = end
            case .fence:
                at += 1
            }
        }
    }

    /// A character outside code that is not `<`. False while only more text can tell.
    private mutating func passText(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "\\"):
            guard at + 1 < limit || ended else { return false }
            let escapes = at + 1 < limit && [byte, Self.backtick].contains(text[at + 1])
            if escapes, text[at + 1] == Self.backtick { hasBacktick = true }
            at += escapes ? 2 : 1
        case Self.backtick:
            let end = run(of: byte, from: at)
            guard end < limit || ended else { return false }
            hasBacktick = true
            // It can be a part of the tag or of the link.
            if hasTag || hasLink || hasHTML { isUnclear = true }
            place = isUnclear ? .doubt : .span(end - at)
            (codeStart, at) = (end, end)
        case UInt8(ascii: "("):
            if at > 0, text[at - 1] == UInt8(ascii: "]") { hasLink = true }
            at += 1
        case UInt8(ascii: ":"):
            if at > lineStart, text[at - 1] == UInt8(ascii: "]"), text[lineStart] == UInt8(ascii: "[") {
                isUnclear = true
            }
            at += 1
        default:
            at += 1
        }
        return true
    }

    /// A `<` that begins no mark of a call. False while only more text can tell.
    private mutating func passBracket() -> Bool {
        if place == .thinking {
            if case .whole(let end) = match(Self.thinkClose, at: at) {
                (place, at, blockEnd, restStart) = (placeAfterThinking, end, end, end)
                return true
            }
        } else if case .whole(let end) = match(Self.thinkOpen, at: at) {
            (placeAfterThinking, place, at) = (place, .thinking, end)
            return true
        } else if case .whole(let end) = match(Self.thinkClose, at: at) {
            // What came before may have been thinking too.
            malformed += calls.count
            calls = []
            (at, blockEnd, restStart) = (end, end, end)
            return true
        }
        guard !isPartialMark(at) && at + 1 < limit || ended else { return false }
        if isTag(at) {
            hasTag = true
            if at == lineStart { hasHTML = true }
        }
        at += 1
        return true
    }

    /// The span found no end. What it holds is read again as text in which no call runs.
    private mutating func leaveSpan() {
        place = reread() ? .doubt : .text
    }

    /// Nobody can tell any more what is code. No later call runs, and no later mark is shown.
    private mutating func giveUp() {
        if place.isCode { _ = reread() }
        place = .lost
        isBroken = true
    }

    /// Goes back to the first mark in the open code, if it holds one.
    private mutating func reread() -> Bool {
        var index = codeStart
        while let next = text[index..<at].firstIndex(of: Self.bracket) {
            if mark(next, ended: ended) != nil || isThinkMark(next) {
                at = next
                return true
            }
            index = next + 1
        }
        return false
    }

    /// What would join to a mark where a block was taken out, or an empty range. Nil while only more text can tell.
    private func joinedMark() -> Range<Int>? {
        guard let start = tail.lastIndex(of: Self.bracket) else { return at..<at }
        let head = tail[start...]
        for bytes in Self.allMarks where bytes.count > head.count && bytes.starts(with: head) {
            switch match(Array(bytes[head.count...]), at: at) {
            case .whole(let end): return at..<end
            case .partial where !ended: return nil
            case .partial where head.count + limit - at >= 6: return at..<limit
            case .partial, .no: continue
            }
        }
        return at..<at
    }

    // MARK: Lines

    /// Whether nothing but spaces stands between `index` and the beginning of its line or the block before it.
    private func isFirst(_ index: Int) -> Bool {
        var index = index
        while index > blockEnd, " \t".utf8.contains(text[index - 1]) { index -= 1 }
        return index == blockEnd || text[index - 1] == Self.newline
    }

    private func startsLine(_ index: Int) -> Bool {
        index == 0 || text[index - 1] == Self.newline
    }

    private func run(of byte: UInt8, from index: Int) -> Int {
        text[index..<limit].firstIndex { $0 != byte } ?? limit
    }

    private func skip(_ bytes: String, from index: Int) -> Int {
        text[index..<limit].firstIndex { !bytes.utf8.contains($0) } ?? limit
    }

    /// Whether the line ends at `index`.
    private func isLineEnd(_ index: Int) -> Bool {
        index == limit || text[index] == Self.newline
            || text[index] == Self.carriageReturn && (index + 1 == limit || text[index + 1] == Self.newline)
    }

    /// Looks at the line that begins at `at`: it can open or close a fence and end a block. False while only more text
    /// can tell.
    private mutating func beginLine() -> Bool {
        if case .fence(let fence) = place {
            guard let line = fenceLine(fence) else { return false }
            checkedLine = at
            switch line {
            case .inside: break
            case .unclear: giveUp()
            case .closes(let end):
                (place, at) = (.text, end)
                beginBlock()
            }
            return true
        }
        guard let prefix = prefix(), let opened = opening(after: prefix), let isHeading = isHeading(prefix.end),
            let isRow = isRow(prefix.end)
        else { return false }
        // The first line of an empty list item ends no paragraph.
        let isBlank = isLineEnd(prefix.end) && prefix.containers.allSatisfy { $0 == .quote }
        if place != .text {
            guard let ends = isBlank || followsHeading || isTable || opened != nil ? true : endsParagraph(prefix) else {
                return false
            }
            isUnclear = true
            if !ends {
                checkedLine = at
            } else if place == .doubt {
                place = .text
            } else {
                leaveSpan()
            }
            return true
        }
        if followsHeading { followsBlank = true }
        followsHeading = isHeading
        isTable = isTable || isRow
        lineStart = prefix.end
        checkedLine = at
        at = prefix.end
        if isBlank {
            beginBlock()
        } else if let opened {
            // Otherwise the line may belong to a paragraph or to raw HTML, and the next one like it may open the fence.
            if prefix.isDeep || hasHTML || prefix.isLaterItem && !followsBlank {
                giveUp()
            } else {
                (place, codeStart, at) = (.fence(opened), opened.end, opened.end)
            }
        } else {
            // Text four columns in can be code.
            isUnclear = isUnclear || prefix.isDeep
            isQuote = isQuote || prefix.isQuoted
            followsBlank = false
        }
        return true
    }

    /// The owner sees what follows a removed block or the thinking at the beginning of a line, and the model may have
    /// meant it so. A tag or a quote there counts as in any line. After a fence there nobody can tell what is code. False
    /// while only more text can tell.
    private mutating func beginRest() -> Bool {
        guard let prefix = prefix(), let opened = opening(after: prefix) else { return false }
        restStart = nil
        lineStart = prefix.end
        isQuote = isQuote || prefix.isQuoted
        if opened != nil { giveUp() }
        return true
    }

    /// No span goes on from one block into the next.
    private mutating func beginBlock() {
        (isUnclear, isQuote, isTable, followsBlank) = (false, false, false, true)
        (hasBacktick, hasTag, hasLink) = (false, false, false)
    }

    /// Nil while the line is not long enough to tell.
    private func prefix() -> Prefix? {
        var prefix = Prefix(end: at)
        var index = at
        var column = 0
        /// The columns of the list mark that was just read.
        var width: Int?
        while true {
            var gap = 0
            while index < limit, text[index] == UInt8(ascii: " ") || text[index] == UInt8(ascii: "\t") {
                gap += text[index] == UInt8(ascii: " ") ? 1 : 4 - (column + gap) % 4
                index += 1
            }
            column += gap
            if let marked = width {
                prefix.isDeep = prefix.isDeep || gap > 4
                prefix.containers.append(.item(marked + (1...4 ~= gap ? gap : 1)))
                gap = 0
            }
            width = nil
            prefix.isDeep = prefix.isDeep || gap > 3
            (prefix.gap, prefix.end) = (gap, index)
            guard index < limit else { return ended ? prefix : nil }
            let byte = text[index]
            if byte == UInt8(ascii: ">") {
                prefix.containers.append(.quote)
                index += 1
                if index < limit, text[index] == UInt8(ascii: " ") { index += 1 }
                column = 0
                continue
            }
            var mark = index + 1
            if UInt8(ascii: "0")...UInt8(ascii: "9") ~= byte {
                while mark < limit, mark < index + 9, UInt8(ascii: "0")...UInt8(ascii: "9") ~= text[mark] { mark += 1 }
                guard mark < limit else { return ended ? prefix : nil }
                guard ".)".utf8.contains(text[mark]) else { return prefix }
                mark += 1
            } else if !"-*+".utf8.contains(byte) {
                // The end of a line can come in two pieces.
                return byte == Self.carriageReturn && mark == limit && !ended ? nil : prefix
            }
            guard mark < limit else { return ended ? prefix : nil }
            guard " \t\r\n".utf8.contains(text[mark]) else { return prefix }
            if mark - index > 1, mark - index > 2 || byte != UInt8(ascii: "1") { prefix.isLaterItem = true }
            width = gap + mark - index
            column += mark - index
            index = mark
        }
    }

    /// The fence that the line opens. The outer nil means that the line is not whole enough to tell.
    private func opening(after prefix: Prefix) -> Fence?? {
        let start = prefix.end
        guard start < limit else { return .some(nil) }
        let character = text[start]
        guard character == Self.backtick || character == UInt8(ascii: "~") else { return .some(nil) }
        let end = run(of: character, from: start)
        guard end < limit || ended else { return nil }
        guard end - start >= 3 else { return .some(nil) }
        if character == Self.backtick {
            // With a backtick later in the line it is a code span.
            let next = text[end..<limit].firstIndex { $0 == Self.newline || $0 == Self.backtick }
            guard next != nil || ended else { return nil }
            if let next, text[next] == Self.backtick { return .some(nil) }
        }
        return Fence(
            character: character, count: end - start, end: end, containers: prefix.containers, gap: prefix.gap)
    }

    /// What the line at `at` is to the open fence. A closing line stands in the same containers with at most three more
    /// spaces. Nil while only more text can tell.
    private func fenceLine(_ fence: Fence) -> FenceLine? {
        let start = skip(" \t>", from: at)
        guard start < limit || ended else { return nil }
        var index = at
        var gap = 0
        var hasTab = false
        func skipSpace() {
            while index < limit, text[index] == UInt8(ascii: " ") || text[index] == UInt8(ascii: "\t") {
                hasTab = hasTab || text[index] == UInt8(ascii: "\t")
                gap += text[index] == UInt8(ascii: " ") ? 1 : 4 - gap % 4
                index += 1
            }
        }
        var isInside = true
        for container in fence.containers where isInside {
            skipSpace()
            switch container {
            case .quote:
                isInside = gap <= 3 && index < limit && text[index] == UInt8(ascii: ">")
                if isInside {
                    (index, gap) = (index + 1, 0)
                    if index < limit, text[index] == UInt8(ascii: " ") { index += 1 }
                }
            case .item(let width):
                isInside = gap >= width || isLineEnd(index)
                gap = max(gap - width, 0)
            }
        }
        if isInside { skipSpace() }
        let other = isInside ? FenceLine.inside : .unclear
        if isLineEnd(index) { return other }
        // How far the containers reach into the opening line's own spaces is unknown.
        guard isInside, gap >= fence.gap else { return .unclear }
        let end = run(of: fence.character, from: start)
        guard end < limit || ended else { return nil }
        guard end - start >= fence.count else { return .inside }
        let rest = skip(" \t", from: end)
        guard rest < limit || ended else { return nil }
        guard isLineEnd(rest) else { return .inside }
        if rest + 1 == limit, text[rest] == Self.carriageReturn, !ended { return nil }
        if index != start || gap > fence.gap + 3 { return hasTab ? .unclear : .inside }
        return gap > 3 || hasTab ? .unclear : .closes(rest)
    }

    /// Nil while only more text can tell.
    private func isHeading(_ start: Int) -> Bool? {
        guard start < limit, text[start] == UInt8(ascii: "#") else { return false }
        let end = run(of: text[start], from: start)
        guard end < limit || ended else { return nil }
        return end - start <= 6 && (end == limit || " \t\r\n".utf8.contains(text[end]))
    }

    /// Whether the line is written as a row of a table. Nil while only more text can tell.
    private func isRow(_ start: Int) -> Bool? {
        guard start < limit, text[start] != UInt8(ascii: "|") else { return start < limit }
        let end = skip("|-: \t", from: start)
        guard end < limit || ended || end == start else { return nil }
        return isLineEnd(end) && text[start..<end].contains(UInt8(ascii: "|"))
    }

    /// Whether the line ends the paragraph before it: a list item, a heading, a table row, a rule, a quote or a tag.
    private func endsParagraph(_ prefix: Prefix) -> Bool? {
        if prefix.isQuoted, !isQuote { return true }
        if prefix.containers.contains(where: { $0 != .quote }) { return true }
        let start = prefix.end
        guard let isRow = isRow(start) else { return nil }
        if isRow { return true }
        switch text[start] {
        case UInt8(ascii: "="): return true
        case UInt8(ascii: "#"): return isHeading(start)
        case UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "_"):
            let end = run(of: text[start], from: start)
            guard end < limit || ended else { return nil }
            return end - start >= 3
        case Self.bracket:
            guard !isPartialMark(start) && start + 1 < limit || ended else { return nil }
            return mark(start, ended: ended) == nil && !isThinkMark(start) && isTag(start)
        default: return false
        }
    }

    // MARK: Marks

    private func match(_ bytes: [UInt8], at index: Int) -> Match {
        let length = min(bytes.count, limit - index)
        guard length >= 0, text[index..<index + length].elementsEqual(bytes[..<length]) else { return .no }
        return length == bytes.count ? .whole(index + length) : .partial
    }

    /// Whether the text ends inside a mark of a call or of thinking.
    private func isPartialMark(_ index: Int) -> Bool {
        Self.allMarks.contains {
            if case .partial = match($0, at: index) { true } else { false }
        }
    }

    private func isThinkMark(_ index: Int) -> Bool {
        [Self.thinkOpen, Self.thinkClose].contains {
            if case .whole = match($0, at: index) { true } else { false }
        }
    }

    /// Whether the `<` at `index` can begin raw HTML or a link.
    private func isTag(_ index: Int) -> Bool {
        guard index + 1 < limit else { return false }
        let next = text[index + 1]
        return "/!?".utf8.contains(next) || UInt8(ascii: "a")...UInt8(ascii: "z") ~= next | 0x20
    }

    /// The mark at `index`. A reply can end inside one; six characters are enough to know it by.
    private func mark(_ index: Int, ended: Bool) -> Mark? {
        for (mark, bytes) in Self.marks {
            switch match(bytes, at: index) {
            case .whole: return mark
            case .partial where ended && limit - index >= 6: return mark
            case .partial, .no: continue
            }
        }
        return nil
    }

    /// Where the first mark, or what may become one, begins.
    private func firstMark(from index: Int) -> Int {
        var index = index
        while let next = text[index..<limit].firstIndex(of: Self.bracket) {
            if mark(next, ended: false) != nil || isPartialMark(next) { return next }
            index = next + 1
        }
        return limit
    }

    /// The first place of `bytes` from `index` on, also when it lies after `limit`.
    private mutating func next(_ bytes: [UInt8], from index: Int) -> Int? {
        var search = searches[bytes] ?? Search(from: index, found: nil, end: index)
        if index > (search.found ?? search.end) { search = Search(from: index, found: nil, end: index) }
        if index < search.from {
            let gap = text[index..<min(search.from + bytes.count - 1, text.count)]
            if let found = gap.firstRange(of: bytes)?.lowerBound { search.found = found }
            search.from = index
        }
        if search.found == nil {
            search.found = text[search.end...].firstRange(of: bytes)?.lowerBound
            search.end = max(search.end, text.count - bytes.count + 1)
        }
        searches[bytes] = search
        return search.found
    }

    /// The end of the first whole `mark` from `index` on.
    private mutating func first(_ mark: Mark, from index: Int) -> Int? {
        next(mark.bytes, from: index).map { $0 + mark.bytes.count }.flatMap { $0 <= limit ? $0 : nil }
    }

    // MARK: Calls

    /// The block that begins with the mark at `at`, counted or added to the calls. Nil while only more text can tell.
    private mutating func judge(_ mark: Mark) -> Range<Int>? {
        switch mark {
        case .callOpen, .functionOpen:
            return judgeCall(mark)
        case .callClose, .functionClose:
            // The end of a block that was counted already, or a call without its beginning.
            if calls.isEmpty, malformed == 0 { malformed = 1 }
            return at..<min(at + mark.bytes.count, limit)
        case .parameterOpen:
            // A parameter alone is no call, so there is none to count.
            let name = min(at + mark.bytes.count, limit)
            guard let end = text[name..<limit].firstIndex(where: { " \t\r\n<>".utf8.contains($0) }) else {
                return ended ? at..<limit : nil
            }
            return at..<(text[end] == UInt8(ascii: ">") ? end + 1 : end)
        case .parameterClose:
            return at..<min(at + mark.bytes.count, limit)
        }
    }

    private mutating func judgeCall(_ mark: Mark) -> Range<Int>? {
        let start = at
        let framed = mark == .callOpen
        switch shape(from: start, framed: framed) {
        case .whole(let end, let names):
            let marks = openings(in: start..<end)
            // Everywhere else a Markdown parser could take it for a part of code, a link or raw HTML.
            let isDoubtful = hasTag || hasHTML || isUnclear || isQuote
            if !isFirst(start) || hasBacktick || isDoubtful {
                if isBroken {
                    // It follows a refused call, so it has no reason of its own.
                } else if !isFirst(start) {
                    behindText += 1
                } else if isDoubtful {
                    inDoubt += 1
                } else {
                    underBacktick += 1
                }
                isBroken = true
            }
            blockEnd = end
            if marks > 1 {
                // One of two calls lost its end, or a value holds the marks of a call.
                isBroken = true
                malformed += marks
            } else if !isBroken, let call = parse(start..<end, names: names) {
                calls.append(call)
            } else {
                malformed += 1
            }
            return start..<end
        case .unfinished:
            guard ended else { return nil }
            return refuse(from: start, framed: framed, atLeast: start, otherwise: limit)
        case .broken(let index):
            guard ended || first(framed ? .callClose : .functionClose, from: start) != nil else { return nil }
            return refuse(from: start, framed: framed, atLeast: index, otherwise: index)
        case .foreign(let end):
            isBroken = true
            malformed += openings(in: start..<end)
            return start..<end
        case .alone:
            isBroken = true
            malformed += 1
            return start..<start + mark.bytes.count
        }
    }

    /// A block in thinking ends with the thinking at the latest. Nil while that end is not known.
    private mutating func judgeThought(_ mark: Mark) -> Range<Int>? {
        let close = next(Self.thinkClose, from: at)
        guard close != nil || ended else { return nil }
        let outer = (limit, ended, malformed, isBroken)
        (limit, ended, isBroken) = (close ?? limit, true, true)
        let block = judge(mark)
        (limit, ended) = (outer.0, outer.1)
        if close != nil { (malformed, isBroken) = (outer.2, outer.3) }
        return block
    }

    /// Counts every call that began before the unreadable block ends. The text after it stays.
    private mutating func refuse(from start: Int, framed: Bool, atLeast: Int, otherwise: Int) -> Range<Int> {
        let close = (framed ? first(.callClose, from: start) : nil) ?? first(.functionClose, from: start)
        let block = start..<(close.map { max($0, atLeast) } ?? otherwise)
        isBroken = true
        malformed += max(openings(in: block), 1)
        return block
    }

    /// How many calls begin in the block: frames, and functions without one.
    private func openings(in block: Range<Int>) -> Int {
        var count = 0
        var index = block.lowerBound
        while let next = text[index..<block.upperBound].firstIndex(of: Self.bracket) {
            index = next + 1
            if case .whole(let end) = match(Mark.callOpen.bytes, at: next), end <= block.upperBound {
                count += 1
                index = skip(" \t\r\n", from: end)
                if case .whole(let end) = match(Mark.functionOpen.bytes, at: index) { index = end }
                index = min(index, block.upperBound)
            } else if case .whole(let end) = match(Mark.functionOpen.bytes, at: next), end <= block.upperBound {
                count += 1
            }
        }
        return count
    }

    /// The index after the JSON object at `index`, nil when it does not end before `limit`.
    private func objectEnd(from index: Int, limit: Int) -> Int? {
        var (depth, inString, index) = (0, false, index)
        while index < limit {
            switch text[index] {
            case UInt8(ascii: "\\") where inString: index += 1
            case UInt8(ascii: "\""): inString.toggle()
            case UInt8(ascii: "{") where !inString: depth += 1
            case UInt8(ascii: "}") where !inString: depth -= 1
            default: break
            }
            index += 1
            if depth == 0 { return index }
        }
        return nil
    }

    /// Reads the block's structure as mlx-swift-lm does: a value ends at its first closing mark, or where a parameter
    /// opens on a new line.
    private mutating func shape(from start: Int, framed: Bool) -> Shape {
        let space = " \t\r\n"
        var index = start
        if framed {
            guard case .whole(let end) = match(Mark.callOpen.bytes, at: index) else { return .unfinished }
            index = skip(space, from: end)
            guard index < limit else { return .unfinished }
            if text[index] == UInt8(ascii: "{") {
                let close = first(.callClose, from: index)
                guard let object = objectEnd(from: index, limit: close ?? limit) else {
                    return close.map { .broken(at: $0) } ?? .unfinished
                }
                // Without its closing mark the block is the object, so the text after it stays.
                switch match(Mark.callClose.bytes, at: skip(space, from: object)) {
                case .partial: return ended ? .foreign(end: limit) : .unfinished
                case .whole(let end): return .foreign(end: end)
                case .no: return .foreign(end: object)
                }
            }
        }
        switch match(Mark.functionOpen.bytes, at: index) {
        case .no: return .alone
        case .partial: return .unfinished
        case .whole(let end): index = end
        }
        guard let nameEnd = text[index..<limit].firstIndex(where: { "\(space)<>".utf8.contains($0) }) else {
            return .unfinished
        }
        guard nameEnd > index, text[nameEnd] == UInt8(ascii: ">") else {
            return framed ? .broken(at: nameEnd) : .alone
        }
        index = nameEnd + 1
        var names: [String] = []
        while true {
            index = skip(space, from: index)
            switch match(Mark.functionClose.bytes, at: index) {
            case .partial: return .unfinished
            case .whole(let end):
                guard framed else { return .whole(end: end, names: names) }
                index = skip(space, from: end)
                switch match(Mark.callClose.bytes, at: index) {
                // Nothing is missing from a call that only lost its last mark.
                case .partial: return ended ? .whole(end: limit, names: names) : .unfinished
                case .whole(let end): return .whole(end: end, names: names)
                case .no: return .broken(at: index)
                }
            case .no: break
            }
            switch match(Mark.parameterOpen.bytes, at: index) {
            case .partial: return .unfinished
            case .no: return .broken(at: index)
            case .whole(let end): index = end
            }
            guard let nameEnd = text[index..<limit].firstIndex(where: { "\(space)<>".utf8.contains($0) }) else {
                return .unfinished
            }
            guard nameEnd > index, text[nameEnd] == UInt8(ascii: ">") else { return .broken(at: nameEnd) }
            names.append(String(decoding: text[index..<nameEnd], as: UTF8.self))
            let close = first(.parameterClose, from: nameEnd + 1)
            if let line = next(Self.parameterLine, from: nameEnd + 1),
                line + Self.parameterLine.count <= (close.map { $0 - Mark.parameterClose.bytes.count } ?? limit)
            {
                index = line + 1
            } else if let close {
                index = close
            } else {
                return .unfinished
            }
        }
    }

    /// The library reads the values and checks the name. Without recovery it takes no other dialect and no call without
    /// its frame. It keeps the last of two values for one parameter, and Halo cannot know which one was meant.
    private func parse(_ block: Range<Int>, names: [String]) -> ToolCall? {
        guard Set(names).count == names.count else { return nil }
        let processor = ToolCallProcessor(format: format, tools: tools, toolCallPolicy: .init(recovery: .disabled))
        let outputs =
            processor.processChunkOutputs(String(decoding: text[block], as: UTF8.self))
            + processor.processEOSOutputs()
        var found: [ToolCall] = []
        for output in outputs {
            switch output {
            case .toolCall(let call): found.append(call)
            case .rejectedToolCall: return nil
            case .response(let rest): guard rest.allSatisfy(\.isWhitespace) else { return nil }
            }
        }
        guard found.count == 1, Set(found[0].function.arguments.keys) == Set(names),
            // Else it could not go back to the model with the next request.
            (try? OrderedJSON.requireObject(LLMToolCall(found[0]).arguments)) != nil
        else { return nil }
        return found[0]
    }
}
