import Foundation
import HaloCore

/// The type of a front matter property (design D4). The store keeps one type per
/// property name across the library; a value that does not fit is kept and flagged.
public enum PropertyType: String, Sendable, Hashable, CaseIterable {
    case text
    case list
    case number
    case checkbox
    case date
    case link

    /// The fixed type of a reserved name (`tags`, `aliases`, `cssclasses`), if any.
    public static func reserved(_ name: String) -> PropertyType? {
        switch TitleKey.make(name) {
        case "tags", "aliases", "cssclasses": .list
        default: nil
        }
    }

    /// The type a first value implies; nil for an unsupported value.
    public static func infer(name: String, value: PropertyValue) -> PropertyType? {
        if case .unsupported = value { return nil }
        if let reserved = reserved(name) { return reserved }
        switch value {
        case .empty:
            return .text
        case .scalar(let scalar):
            if isCheckbox(scalar) { return .checkbox }
            if isNumber(scalar) { return .number }
            if isDate(scalar) { return .date }
            if isLink(scalar) { return .link }
            return .text
        case .list(let items):
            return !items.isEmpty && items.allSatisfy(isLink) ? .link : .list
        case .unsupported:
            return nil
        }
    }

    /// Whether a value fits this type. An empty value fits every type; an
    /// unsupported value fits none (it is shown read-only).
    public func fits(_ value: PropertyValue) -> Bool {
        switch value {
        case .empty:
            return true
        case .unsupported:
            return false
        case .list(let items):
            switch self {
            case .list: return true
            case .link: return items.allSatisfy(PropertyType.isLink)
            default: return false
            }
        case .scalar(let scalar):
            switch self {
            case .text, .list: return true
            case .number: return PropertyType.isNumber(scalar)
            case .checkbox: return PropertyType.isCheckbox(scalar)
            case .date: return PropertyType.isDate(scalar)
            case .link: return PropertyType.isLink(scalar)
            }
        }
    }

    static func isCheckbox(_ value: String) -> Bool { value == "true" || value == "false" }

    static func isNumber(_ value: String) -> Bool {
        var characters = Substring(value)
        if characters.first == "-" { characters = characters.dropFirst() }
        let parts = characters.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    /// `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm[:ss]`.
    static func isDate(_ value: String) -> Bool {
        let units = Array(value.utf8)
        func digits(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= units.count else { return nil }
            var number = 0
            for byte in units[start..<start + count] {
                guard byte >= 0x30, byte <= 0x39 else { return nil }
                number = number * 10 + Int(byte - 0x30)
            }
            return number
        }
        guard units.count >= 10, digits(0, 4) != nil, units[4] == 0x2D, let month = digits(5, 2), units[7] == 0x2D,
            let day = digits(8, 2), (1...12).contains(month), (1...31).contains(day)
        else { return false }
        if units.count == 10 { return true }
        guard units.count == 16 || units.count == 19, units[10] == 0x54, let hour = digits(11, 2), units[13] == 0x3A,
            let minute = digits(14, 2), hour < 24, minute < 60
        else { return false }
        if units.count == 19 {
            guard units[16] == 0x3A, let second = digits(17, 2), second < 60 else { return false }
        }
        return true
    }

    /// Exactly one `[[link]]`.
    static func isLink(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard let link = HaloInline.wikilink(units, at: 0, limit: units.count, inTableRow: false), link.kind == .link
        else {
            return false
        }
        return link.range.length == units.count
    }
}

public enum PropertyValue: Sendable, Hashable {
    /// `key:` with nothing after it.
    case empty
    case scalar(String)
    case list([String])
    /// YAML outside Halo's subset (anchors, multi-line scalars, nested maps),
    /// kept as the property's exact lines.
    case unsupported(String)
}

public struct Property: Sendable, Equatable {
    /// The key as written.
    public var name: String
    public var nameKey: String
    public var value: PropertyValue
    /// The type the value implies; nil when unsupported.
    public var inferredType: PropertyType?
    /// The key's whole lines, line endings included.
    public var range: NSRange
    /// Each scalar's content (inside quotes) in source order.
    public var valueRanges: [NSRange]
    /// True when the list is written one `- item` per line.
    public var isBlockList: Bool

    public var isSupported: Bool {
        if case .unsupported = value { false } else { true }
    }
}

/// Reads the front matter subset into properties (design D4): keys at column 0;
/// plain, single and double quoted scalars; block and flow lists; `[[links]]`.
public enum FrontMatterReader {
    public static func read(_ text: String) -> [Property] {
        let units = Array(text.utf16)
        guard let cut = FrontMatter.cut(units) else { return [] }
        return read(units, cut: cut)
    }

    static func read<T: UTF16Text>(_ text: T, cut: FrontMatter.Cut) -> [Property] {
        var lines: [BlockScanner.Line] = []
        var position = cut.contentRange.location
        while position < cut.contentRange.end {
            let line = BlockScanner.line(text, at: position)
            lines.append(line)
            position = line.next
        }
        var properties: [Property] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard line.start < line.end, !text.isBlank(line.start, line.end) else { continue }
            let first = text[line.start]
            guard !Unit.isSpaceOrTab(first), first != Unit.hash, first != Unit.hyphen,
                let colon = keyColon(text, line)
            else { continue }
            var continuation: [BlockScanner.Line] = []
            while index < lines.count {
                let next = lines[index]
                let blank = text.isBlank(next.start, next.end)
                if blank {
                    // A blank line continues only when an indented line follows.
                    var probe = index + 1
                    while probe < lines.count, text.isBlank(lines[probe].start, lines[probe].end) { probe += 1 }
                    guard probe < lines.count, Unit.isSpaceOrTab(text[lines[probe].start]) else { break }
                } else {
                    let unit = text[next.start]
                    guard Unit.isSpaceOrTab(unit) || unit == Unit.hyphen else { break }
                }
                continuation.append(next)
                index += 1
            }
            let last = continuation.last ?? line
            let range = NSRange(line.start, last.next)
            let name = text.string(NSRange(line.start, text.trimmedEnd(line.start, colon)))
            var (valueStart, valueEnd) = HaloInline.trim(text, colon + 1, line.end)
            valueEnd = max(valueStart, valueEnd)
            let parsed = value(text, valueStart, valueEnd, continuation: continuation)
            let value = parsed?.value ?? .unsupported(text.string(NSRange(range.location, last.end)))
            properties.append(
                Property(
                    name: name, nameKey: TitleKey.make(name), value: value,
                    inferredType: PropertyType.infer(name: name, value: value), range: range,
                    valueRanges: parsed?.ranges ?? [], isBlockList: parsed?.isBlockList ?? false))
        }
        return properties
    }

    /// The `:` that ends a key: followed by a space, a tab or the line end.
    static func keyColon<T: UTF16Text>(_ text: T, _ line: BlockScanner.Line) -> Int? {
        var index = line.start
        while index < line.end {
            if text[index] == Unit.colon, index + 1 == line.end || Unit.isSpaceOrTab(text[index + 1]) {
                return index > line.start ? index : nil
            }
            index += 1
        }
        return nil
    }

    struct Parsed {
        var value: PropertyValue
        var ranges: [NSRange]
        var isBlockList = false
    }

    static func value<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int, continuation: [BlockScanner.Line]) -> Parsed? {
        if !continuation.isEmpty {
            guard start == end || isComment(text, start, end) else { return nil }
            var items: [String] = []
            var ranges: [NSRange] = []
            for line in continuation where !text.isBlank(line.start, line.end) {
                let (_, first) = text.indentation(line.start, line.end)
                guard first < line.end, text[first] == Unit.hyphen,
                    first + 1 == line.end || Unit.isSpaceOrTab(text[first + 1])
                else { return nil }
                let (itemStart, itemEnd) = HaloInline.trim(text, min(first + 1, line.end), line.end)
                guard let (item, range) = scalar(text, itemStart, itemEnd, inFlow: false) else { return nil }
                items.append(item)
                ranges.append(range)
            }
            return Parsed(value: .list(items), ranges: ranges, isBlockList: true)
        }
        if start == end || isComment(text, start, end) { return Parsed(value: .empty, ranges: []) }
        let unit = text[start]
        if unit == Unit.pipe || unit == Unit.greaterThan || unit == 0x26 || unit == Unit.star || unit == Unit.bang
            || unit == 0x7B
        {
            return nil
        }
        if unit == Unit.openBracket {
            if let link = HaloInline.wikilink(text, at: start, limit: end, inTableRow: false),
                link.range.end == text.trimmedEnd(start, end)
            {
                return Parsed(value: .scalar(text.string(link.range)), ranges: [link.range])
            }
            return flowList(text, start, end)
        }
        guard let (item, range) = scalar(text, start, end, inFlow: false) else { return nil }
        return Parsed(value: .scalar(item), ranges: [range])
    }

    static func isComment<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int) -> Bool {
        start < end && text[start] == Unit.hash
    }

    static func flowList<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int) -> Parsed? {
        var items: [String] = []
        var ranges: [NSRange] = []
        var index = start + 1
        while true {
            while index < end, Unit.isSpaceOrTab(text[index]) { index += 1 }
            guard index < end else { return nil }
            if text[index] == Unit.closeBracket {
                let rest = index + 1
                guard text.isBlank(rest, end) || isComment(text, HaloInline.trim(text, rest, end).0, end) else {
                    return nil
                }
                return Parsed(value: .list(items), ranges: ranges)
            }
            var itemEnd = index
            if text[index] == Unit.quote || text[index] == Unit.apostrophe {
                guard let close = closingQuote(text, index, end) else { return nil }
                itemEnd = close + 1
            } else {
                while itemEnd < end, text[itemEnd] != Unit.comma, text[itemEnd] != Unit.closeBracket {
                    if text[itemEnd] == Unit.openBracket || text[itemEnd] == 0x7B { return nil }
                    itemEnd += 1
                }
            }
            let (itemStart, trimmedEnd) = HaloInline.trim(text, index, itemEnd)
            if itemStart < trimmedEnd {
                guard let (item, range) = scalar(text, itemStart, trimmedEnd, inFlow: true) else { return nil }
                items.append(item)
                ranges.append(range)
            }
            index = itemEnd
            while index < end, Unit.isSpaceOrTab(text[index]) { index += 1 }
            if index < end, text[index] == Unit.comma { index += 1 }
        }
    }

    /// A plain or quoted scalar in `[start, end)`, with its content range.
    static func scalar<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int, inFlow: Bool) -> (String, NSRange)? {
        guard start < end else { return ("", NSRange(start, start)) }
        let unit = text[start]
        if unit == Unit.quote || unit == Unit.apostrophe {
            guard let close = closingQuote(text, start, end) else { return nil }
            let rest = HaloInline.trim(text, close + 1, end).0
            guard rest == end || isComment(text, rest, end) else { return nil }
            let raw = text.string(NSRange(start + 1, close))
            let value = unit == Unit.quote ? unescapeDouble(raw) : raw.replacingOccurrences(of: "''", with: "'")
            return (value, NSRange(start + 1, close))
        }
        if unit == Unit.hyphen, start + 1 < end, Unit.isSpaceOrTab(text[start + 1]) { return nil }
        var valueEnd = end
        var index = start
        while index < end {
            if text[index] == Unit.hash, index > start, Unit.isSpaceOrTab(text[index - 1]) {
                valueEnd = text.trimmedEnd(start, index)
                break
            }
            if text[index] == Unit.colon, index + 1 < end, Unit.isSpaceOrTab(text[index + 1]) { return nil }
            index += 1
        }
        let range = NSRange(start, valueEnd)
        return (text.string(range), range)
    }

    static func closingQuote<T: UTF16Text>(_ text: T, _ open: Int, _ end: Int) -> Int? {
        let quote = text[open]
        var index = open + 1
        while index < end {
            let unit = text[index]
            if quote == Unit.quote, unit == Unit.backslash {
                index += 2
                continue
            }
            if unit == quote {
                if quote == Unit.apostrophe, index + 1 < end, text[index + 1] == Unit.apostrophe {
                    index += 2
                    continue
                }
                return index
            }
            index += 1
        }
        return nil
    }

    static func unescapeDouble(_ raw: String) -> String {
        guard raw.contains("\\") else { return raw }
        var result = ""
        var escaping = false
        for character in raw {
            if escaping {
                switch character {
                case "n": result.append("\n")
                case "t": result.append("\t")
                default: result.append(character)
                }
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}

/// Edits one property's lines and nothing else, so YAML outside Halo's subset
/// round-trips byte for byte (design D4). Each edit creates the front matter when
/// the note has none.
public enum FrontMatterEditor {
    public static func setValue(_ value: PropertyValue, for name: String, in text: String) -> String {
        let context = Context(text)
        let existing = context.property(name)
        let lines = serialize(
            name: existing?.name ?? name, value: value, blockList: existing.map { !isFlow($0) } ?? true,
            indent: existing.flatMap { context.itemIndent($0) } ?? "  ", lineEnding: context.lineEnding)
        return context.replacing(existing, with: lines)
    }

    public static func removeKey(_ name: String, in text: String) -> String {
        let context = Context(text)
        guard let existing = context.property(name) else { return text }
        return context.replace(existing.range, with: "")
    }

    /// Appends `item` to a list (or makes the property a list), unless an equal
    /// item (by `TitleKey`) is already there. Unsupported values are left alone.
    public static func addListValue(_ item: String, to name: String, in text: String) -> String {
        let context = Context(text)
        guard let existing = context.property(name) else {
            return setValue(.list([item]), for: name, in: text)
        }
        switch existing.value {
        case .unsupported:
            return text
        case .empty:
            return setValue(.list([item]), for: name, in: text)
        case .scalar(let scalar):
            if TitleKey.make(scalar) == TitleKey.make(item) { return text }
            return setValue(.list([scalar, item]), for: name, in: text)
        case .list(let items):
            if items.contains(where: { TitleKey.make($0) == TitleKey.make(item) }) { return text }
            guard existing.isBlockList else { return setValue(.list(items + [item]), for: name, in: text) }
            let line = (context.itemIndent(existing) ?? "  ") + "- " + yamlScalar(item) + context.lineEnding
            return context.replace(NSRange(location: existing.range.end, length: 0), with: line)
        }
    }

    /// Removes the first item equal to `item` (by `TitleKey`) from a list, or empties
    /// a scalar property that equals it.
    public static func removeListValue(_ item: String, from name: String, in text: String) -> String {
        let context = Context(text)
        guard let existing = context.property(name) else { return text }
        let key = TitleKey.make(item)
        switch existing.value {
        case .scalar(let scalar) where TitleKey.make(scalar) == key:
            return setValue(.empty, for: name, in: text)
        case .list(let items):
            guard let position = items.firstIndex(where: { TitleKey.make($0) == key }) else { return text }
            guard existing.isBlockList else {
                var remaining = items
                remaining.remove(at: position)
                return setValue(.list(remaining), for: name, in: text)
            }
            let valueRange = existing.valueRanges[position]
            let start = context.units.lineStart(containing: valueRange.location)
            let next = context.units.nextLineStart(afterContentEnd: context.units.lineEnd(from: valueRange.location))
            return context.replace(NSRange(start, next), with: "")
        default:
            return text
        }
    }

    struct Context {
        let text: String
        let units: [UInt16]
        let cut: FrontMatter.Cut?
        let properties: [Property]
        let lineEnding: String

        init(_ text: String) {
            self.text = text
            let units = Array(text.utf16)
            let cut = FrontMatter.cut(units)
            self.units = units
            self.cut = cut
            self.properties = cut.map { FrontMatterReader.read(units, cut: $0) } ?? []
            let probe = units.lineEnd(from: 0)
            if probe < units.count {
                self.lineEnding = units.string(NSRange(probe, units.nextLineStart(afterContentEnd: probe)))
            } else {
                self.lineEnding = "\n"
            }
        }

        func property(_ name: String) -> Property? {
            let key = TitleKey.make(name)
            return properties.first { $0.nameKey == key }
        }

        /// The text before `- ` on a block list's first item line.
        func itemIndent(_ property: Property) -> String? {
            guard property.isBlockList, let first = property.valueRanges.first else { return nil }
            let start = units.lineStart(containing: first.location)
            let (_, firstNonSpace) = units.indentation(start, first.location)
            return units.string(NSRange(start, firstNonSpace))
        }

        func replace(_ range: NSRange, with replacement: String) -> String {
            (text as NSString).replacingCharacters(in: range, with: replacement)
        }

        func replacing(_ existing: Property?, with lines: String) -> String {
            if let existing { return replace(existing.range, with: lines) }
            if let cut { return replace(NSRange(location: cut.closingLineRange.location, length: 0), with: lines) }
            let start = BlockScanner.firstContentOffset(units)
            return replace(NSRange(location: start, length: 0), with: "---" + lineEnding + lines + "---" + lineEnding)
        }
    }

    static func isFlow(_ property: Property) -> Bool {
        if case .list = property.value { return !property.isBlockList }
        return false
    }

    static func serialize(name: String, value: PropertyValue, blockList: Bool, indent: String, lineEnding: String)
        -> String
    {
        switch value {
        case .empty:
            return name + ":" + lineEnding
        case .scalar(let scalar):
            return name + ": " + yamlScalar(scalar) + lineEnding
        case .list(let items):
            if !blockList || items.isEmpty {
                return name + ": [" + items.map(yamlScalar).joined(separator: ", ") + "]" + lineEnding
            }
            return name + ":" + lineEnding + items.map { indent + "- " + yamlScalar($0) + lineEnding }.joined()
        case .unsupported(let raw):
            return raw.hasSuffix("\n") || raw.hasSuffix("\r") ? raw : raw + lineEnding
        }
    }

    /// A plain scalar when YAML reads it back unchanged, otherwise double quoted.
    static func yamlScalar(_ value: String) -> String {
        let reservedStarts: Set<Character> = [
            "-", "?", ":", ",", "[", "]", "{", "}", "#", "&", "*", "!", "|", ">", "'", "\"", "%", "@", "`",
        ]
        let plain =
            !value.isEmpty && !reservedStarts.contains(value.first!) && !value.first!.isWhitespace
            && !value.last!.isWhitespace && !value.contains(": ") && !value.contains(" #") && !value.hasSuffix(":")
            && !value.contains(where: { $0.isNewline || $0 == "\t" })
        if plain { return value }
        var escaped = ""
        for character in value {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\t": escaped += "\\t"
            default: escaped.append(character)
            }
        }
        return "\"" + escaped + "\""
    }
}
