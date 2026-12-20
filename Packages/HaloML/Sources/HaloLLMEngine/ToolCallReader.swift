import Foundation
import HaloCore
import MLXLMCommon

/// Splits a reply into the text for the owner and the calls (add-agent-tools D2). The service and the gate read
/// replies with it. Nothing it holds may be logged.
///
/// Halo finds the calls itself and gives mlx-swift-lm one whole block at a time, because the library also takes other
/// dialects, loses track after an unreadable call and shows a call after an open backtick. The rules:
///
/// - Inside a closed code span or a closed fence, marks are a quotation: they stay text and nothing runs.
/// - Inside `<think>...</think>`, code or not, a call was only considered: it is removed, not run and not counted. A
///   call after a `<think>` without an end is counted, and so is one before a `</think>` without a beginning.
/// - Everywhere else a mark never reaches the owner. A block is either a call or counted as malformed.
/// - After a block that does not parse as one call, nobody can tell which later mark was meant as a call and which
///   belongs to it. Later calls in the reply are counted and do not run.
///
/// Every decision waits until no later text can change it, so a reply read in pieces gives what it gives as a whole.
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
        /// After the opening line of a fence: its character and how many.
        case fence(UInt8, Int)
        case thinking

        var isCode: Bool { self != .text && self != .thinking }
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
    }

    private static let marks = Mark.allCases.map { ($0, $0.bytes) }
    private static let thinkOpen = Array("<think>".utf8)
    private static let thinkClose = Array("</think>".utf8)
    private static let newline = UInt8(ascii: "\n")
    private static let backtick = UInt8(ascii: "`")

    private let format: ToolCallFormat
    private let tools: [[String: any Sendable]]
    /// The reply from the first byte that is not settled.
    private var text: [UInt8] = []
    /// The byte before `text`.
    private var before = newline
    /// How much of `text` the owner has.
    private var shown = 0
    /// The next byte to look at.
    private var at = 0
    private var place = Place.text
    /// Where to read on as text when the code that began there is never closed.
    private var resume = 0
    /// A block needs at least its next ">".
    private var waitsForBracket = false
    private var isBroken = false
    private(set) var calls: [ToolCall] = []
    /// Calls that were cut off, that do not parse, that repeat a parameter, that stand without their frame or after an
    /// unreadable call, or that name a tool not in `tools`.
    private(set) var malformed = 0

    init(format: ToolCallFormat, tools: [LLMTool]) {
        self.format = format
        self.tools = tools.map(\.parserSchema)
    }

    /// Adds the next piece of the reply; returns the text outside calls that is certain so far.
    mutating func read(_ piece: String) -> String {
        text += piece.utf8
        if waitsForBracket, !piece.utf8.contains(UInt8(ascii: ">")) { return "" }
        return take(ended: false)
    }

    /// Ends the reply; returns the text it held back.
    mutating func finish() -> String {
        take(ended: true)
    }

    private mutating func take(ended: Bool) -> String {
        waitsForBracket = false
        var visible: [UInt8] = []
        while let block = nextBlock(ended: ended) {
            visible += text[shown..<block.lowerBound]
            if block.lowerBound > 0 { before = text[block.lowerBound - 1] }
            text.removeSubrange(..<block.upperBound)
            (shown, at) = (0, 0)
        }
        // Text before `settled` holds no mark but quoted ones. After it, text goes out up to the next mark.
        let settled = place.isCode ? resume : at
        let end = ended ? text.count : firstMark(from: max(shown, settled))
        visible += text[shown..<end]
        shown = end
        let done = min(shown, settled)
        if done > 0 {
            before = text[done - 1]
            text.removeSubrange(..<done)
            shown -= done
            at -= done
            resume -= done
        }
        return String(decoding: visible, as: UTF8.self)
    }

    // MARK: Code

    /// Moves on to the next block outside code and judges it. Nil when the text ends or only more of it can decide.
    private mutating func nextBlock(ended: Bool) -> Range<Int>? {
        while true {
            guard at < text.count else {
                // Code that the reply never closed was no code.
                guard ended, place.isCode else { return nil }
                leaveUnclosedCode()
                continue
            }
            let byte = text[at]
            switch place {
            case .text:
                if startsLine(at) {
                    switch fence(at, ended: ended) {
                    case nil: return nil
                    case .some(.some(let fence)):
                        place = .fence(fence.character, fence.count)
                        (resume, at) = (fence.end, fence.end)
                        continue
                    case .some(.none): break
                    }
                }
                switch byte {
                case UInt8(ascii: "\\"):
                    guard at + 1 < text.count || ended else { return nil }
                    let escapes = at + 1 < text.count && [byte, Self.backtick].contains(text[at + 1])
                    at += escapes ? 2 : 1
                case Self.backtick:
                    let end = run(of: byte, from: at)
                    guard end < text.count || ended else { return nil }
                    place = .span(end - at)
                    (resume, at) = (end, end)
                case UInt8(ascii: "<"):
                    if let mark = self.mark(at, ended: ended) {
                        guard let block = judge(mark, ended: ended) else {
                            waitsForBracket = true
                            return nil
                        }
                        return block
                    }
                    if case .whole(let end) = match(Self.thinkOpen, at: at) {
                        (place, at) = (.thinking, end)
                    } else if case .whole(let end) = match(Self.thinkClose, at: at) {
                        // What came before may have been thinking too.
                        malformed += calls.count
                        calls = []
                        at = end
                    } else {
                        guard !isPartialMark(at) || ended else { return nil }
                        at += 1
                    }
                default:
                    at += 1
                }
            case .thinking:
                if let mark = mark(at, ended: ended) {
                    guard let block = judgeThought(mark, ended: ended) else {
                        waitsForBracket = true
                        return nil
                    }
                    return block
                }
                if case .whole(let end) = match(Self.thinkClose, at: at) {
                    (place, at) = (.text, end)
                } else {
                    guard !isPartialMark(at) || ended else { return nil }
                    at += 1
                }
            case .span(let count):
                if startsLine(at) {
                    // A blank line or a fence ends the paragraph, and a span never leaves its paragraph.
                    guard let isBlank = isBlankLine(at, ended: ended), let opened = fence(at, ended: ended) else {
                        return nil
                    }
                    if isBlank || opened != nil {
                        leaveUnclosedCode()
                        continue
                    }
                }
                guard byte == Self.backtick else {
                    at += 1
                    continue
                }
                let end = run(of: byte, from: at)
                guard end < text.count || ended else { return nil }
                if end - at == count { place = .text }
                at = end
            case .fence(let character, let count):
                if startsLine(at) {
                    switch fenceClose(at, character: character, count: count, ended: ended) {
                    case nil: return nil
                    case .some(.some(let end)):
                        place = .text
                        at = end
                        continue
                    case .some(.none): break
                    }
                }
                at += 1
            }
        }
    }

    private mutating func leaveUnclosedCode() {
        place = .text
        at = resume
    }

    private func startsLine(_ index: Int) -> Bool {
        (index == 0 ? before : text[index - 1]) == Self.newline
    }

    private func run(of byte: UInt8, from index: Int) -> Int {
        text[index...].firstIndex { $0 != byte } ?? text.count
    }

    private func skip(_ bytes: String, from index: Int) -> Int {
        text[index...].firstIndex { !bytes.utf8.contains($0) } ?? text.count
    }

    /// Nil while the line is not whole enough to tell.
    private func isBlankLine(_ index: Int, ended: Bool) -> Bool? {
        let end = skip(" \t\r>", from: index)
        guard end < text.count else { return ended ? true : nil }
        return text[end] == Self.newline
    }

    /// The fence that the line at `index` opens, also in a list or a quote. The outer nil means that the line is not
    /// whole enough to tell.
    private func fence(_ index: Int, ended: Bool) -> (character: UInt8, count: Int, end: Int)?? {
        let start = skip(" \t>-*+.)0123456789", from: index)
        guard start < text.count else { return ended ? .some(nil) : nil }
        let character = text[start]
        guard character == Self.backtick || character == UInt8(ascii: "~") else { return .some(nil) }
        let end = run(of: character, from: start)
        guard end < text.count else { return ended ? .some(nil) : nil }
        guard end - start >= 3 else { return .some(nil) }
        if character == Self.backtick {
            // With a backtick later in the line it is a code span.
            guard let next = text[end...].firstIndex(where: { $0 == Self.newline || $0 == Self.backtick }) else {
                return ended ? .some(nil) : nil
            }
            guard text[next] == Self.newline else { return .some(nil) }
        }
        return (character, end - start, end)
    }

    /// The end of the line at `index` if it closes the fence. The outer nil as in `fence`.
    private func fenceClose(_ index: Int, character: UInt8, count: Int, ended: Bool) -> Int?? {
        let start = skip(" \t>", from: index)
        let end = run(of: character, from: start)
        guard end < text.count else { return ended ? .some(end - start >= count ? end : nil) : nil }
        guard end - start >= count else { return .some(nil) }
        let rest = skip(" \t\r", from: end)
        guard rest < text.count else { return ended ? .some(rest) : nil }
        return .some(text[rest] == Self.newline ? rest : nil)
    }

    // MARK: Marks

    private func match(_ bytes: [UInt8], at index: Int) -> Match {
        let length = min(bytes.count, text.count - index)
        guard length >= 0, text[index..<index + length].elementsEqual(bytes[..<length]) else { return .no }
        return length == bytes.count ? .whole(index + length) : .partial
    }

    /// Whether the text ends inside a mark of a call or of thinking.
    private func isPartialMark(_ index: Int) -> Bool {
        (Self.marks.map(\.1) + [Self.thinkOpen, Self.thinkClose]).contains {
            if case .partial = match($0, at: index) { true } else { false }
        }
    }

    /// The mark at `index`. A reply can end inside one; six characters are enough to know it by.
    private func mark(_ index: Int, ended: Bool) -> Mark? {
        for (mark, bytes) in Self.marks {
            switch match(bytes, at: index) {
            case .whole: return mark
            case .partial where ended && text.count - index >= 6: return mark
            case .partial, .no: continue
            }
        }
        return nil
    }

    /// Where the first mark, or what may become one, begins.
    private func firstMark(from index: Int) -> Int {
        var index = index
        while let next = text[index...].firstIndex(of: UInt8(ascii: "<")) {
            if mark(next, ended: false) != nil || isPartialMark(next) { return next }
            index = next + 1
        }
        return text.count
    }

    private func first(_ mark: Mark, from index: Int) -> Int? {
        text[index...].firstRange(of: mark.bytes)?.upperBound
    }

    // MARK: Calls

    /// The block that begins with the mark at `at`, counted or added to the calls. Nil while only more text can tell.
    private mutating func judge(_ mark: Mark, ended: Bool) -> Range<Int>? {
        switch mark {
        case .callOpen, .functionOpen:
            return judgeCall(framed: mark == .callOpen, ended: ended)
        case .callClose, .functionClose:
            // The end of a block that was counted already, or a call without its beginning.
            if calls.isEmpty, malformed == 0 { malformed = 1 }
            return at..<min(at + mark.bytes.count, text.count)
        case .parameterOpen:
            // A parameter alone is no call, so there is none to count.
            let name = min(at + mark.bytes.count, text.count)
            guard let end = text[name...].firstIndex(where: { " \t\r\n<>".utf8.contains($0) }) else {
                return ended ? at..<text.count : nil
            }
            return at..<(text[end] == UInt8(ascii: ">") ? end + 1 : end)
        case .parameterClose:
            return at..<min(at + mark.bytes.count, text.count)
        }
    }

    private mutating func judgeCall(framed: Bool, ended: Bool) -> Range<Int>? {
        let start = at
        switch shape(from: start, framed: framed, ended: ended) {
        case .whole(let end, let names):
            let marks = openings(in: start..<end)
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
            return refuse(from: start, framed: framed, atLeast: start, otherwise: text.count)
        case .broken(let index):
            guard ended || first(framed ? .callClose : .functionClose, from: start) != nil else { return nil }
            return refuse(from: start, framed: framed, atLeast: index, otherwise: index)
        }
    }

    /// A block in thinking ends with the thinking at the latest. Nil while that end is not known.
    private mutating func judgeThought(_ mark: Mark, ended: Bool) -> Range<Int>? {
        let close = text[at...].firstRange(of: Self.thinkClose)?.lowerBound
        guard close != nil || ended else { return nil }
        let rest = text[(close ?? text.count)...]
        text.removeSubrange(rest.indices)
        let (known, wasBroken) = (malformed, isBroken)
        isBroken = true
        let block = judge(mark, ended: true)
        if close != nil { (malformed, isBroken) = (known, wasBroken) }
        text += rest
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
        while let next = text[index..<block.upperBound].firstIndex(of: UInt8(ascii: "<")) {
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

    /// Reads the block's structure as mlx-swift-lm does: a value ends at its first closing mark, or where a parameter
    /// opens on a new line.
    private func shape(from start: Int, framed: Bool, ended: Bool) -> Shape {
        let space = " \t\r\n"
        var index = start
        if framed {
            guard case .whole(let end) = match(Mark.callOpen.bytes, at: index) else { return .unfinished }
            index = skip(space, from: end)
            // JSON is another dialect. Its block ends at the closing mark or with the reply.
            if index == text.count || text[index] == UInt8(ascii: "{") {
                return first(.callClose, from: index).map { .broken(at: $0) } ?? .unfinished
            }
        }
        switch match(Mark.functionOpen.bytes, at: index) {
        case .no: return .broken(at: index)
        case .partial: return .unfinished
        case .whole(let end): index = end
        }
        guard let nameEnd = text[index...].firstIndex(where: { "\(space)<>".utf8.contains($0) }) else {
            return .unfinished
        }
        guard nameEnd > index, text[nameEnd] == UInt8(ascii: ">") else { return .broken(at: nameEnd) }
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
                case .partial: return ended ? .whole(end: text.count, names: names) : .unfinished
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
            guard let nameEnd = text[index...].firstIndex(where: { "\(space)<>".utf8.contains($0) }) else {
                return .unfinished
            }
            guard nameEnd > index, text[nameEnd] == UInt8(ascii: ">") else { return .broken(at: nameEnd) }
            names.append(String(decoding: text[index..<nameEnd], as: UTF8.self))
            let value = text[(nameEnd + 1)...]
            let close = value.firstRange(of: Mark.parameterClose.bytes)
            if let next = value[..<(close?.lowerBound ?? text.count)].firstRange(
                of: [Self.newline] + Mark.parameterOpen.bytes)
            {
                index = next.lowerBound + 1
            } else if let close {
                index = close.upperBound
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
        guard found.count == 1, Set(found[0].function.arguments.keys) == Set(names) else { return nil }
        return found[0]
    }
}
