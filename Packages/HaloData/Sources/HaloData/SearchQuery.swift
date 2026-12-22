import Foundation
import HaloCore

/// A parsed library search (D8). `parse` never throws. `problems` are the short sentences the search field shows
/// under itself. Every term reaches FTS5 as a quoted string, so no user text is FTS5 syntax.
public struct SearchQuery: Equatable, Sendable {
    public static let filterPlacementProblem = "Filters work outside parentheses and OR."
    public static let minusPlacementProblem = "Minus works outside parentheses and OR."
    /// Names only the note operators that were typed ("tag", "path").
    static func notesProblem(_ names: [String]) -> String {
        "Ignored \(names.map { $0 + ":" }.joined(separator: " and ")), which only \(names.count == 1 ? "applies" : "apply") to notes."
    }
    public static let titleProblem = "Dictations have no title. Try content:."
    public static let personProblem = "person: isn’t a filter. Search for the name, or open People."
    public static let audioProblem = "has: takes audio."

    public let text: String
    public let problems: [String]
    let positive: Node?
    let negations: [Node]
    let filters: [Filter]
    /// A positive filter with an unknown value: nothing matches.
    let matchesNothing: Bool

    /// True when the query asks for nothing, so search runs no statement.
    public var isEmpty: Bool { positive == nil && negations.isEmpty && filters.isEmpty && !matchesNothing }

    /// The query as typed when it is only words. Filters, quotes, minus and OR ask for exact matches.
    public var plainWords: String? {
        func isPlain(_ node: Node) -> Bool {
            switch node {
            case .text(_, let column, _): column == nil
            case .and(let children): children.allSatisfy(isPlain)
            case .or: false
            }
        }
        guard let positive, isPlain(positive), negations.isEmpty, filters.isEmpty, !matchesNothing,
            !text.contains("\"")
        else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parse(_ text: String, visibleKinds: Set<SearchScope>) -> SearchQuery {
        var resolver = Resolver(visibleKinds: visibleKinds)
        var parser = Parser(tokens: Lexer.tokens(text))
        resolver.resolveTop(parser.parseTop())
        return SearchQuery(
            text: text, problems: resolver.problems, positive: resolver.positive, negations: resolver.negations,
            filters: resolver.filters, matchesNothing: resolver.matchesNothing)
    }

    /// Ask's alternatives use the same FTS quoting as library search, including prefixes on more than one word.
    public static func askEvidence(_ query: AskQuery) -> SearchQuery {
        let nodes: [Node] = query.terms.filter { hasToken($0.text) }.flatMap { term in
            let exact = Node.text(term.text, column: nil, prefix: false)
            guard !term.isPhrase, let prefix = term.prefix, hasToken(prefix) else { return [exact] }
            return [exact, .text(prefix, column: nil, prefix: true)]
        }
        let filters = [
            query.afterDay.flatMap(Day.init).map { Filter(kind: .after($0), negated: false) },
            query.beforeDay.flatMap(Day.init).map { Filter(kind: .before($0), negated: false) },
        ].compactMap { $0 }
        return SearchQuery(
            text: "", problems: [], positive: nodes.isEmpty ? nil : .or(nodes), negations: [], filters: filters,
            matchesNothing: !query.terms.isEmpty && nodes.isEmpty)
    }

    /// Each word or phrase of `askEvidence(query)` on its own, as FTS5 text. Joined with OR they are its match.
    static func askWords(_ query: AskQuery) -> [String] {
        guard case .or(let nodes) = askEvidence(query).positive else { return [] }
        return nodes.compactMap { emit($0, for: .note) }
    }

    /// The same query restricted to a tag or a folder path, as a folder or tag section scopes search.
    public func scoped(tag: String? = nil, path: String? = nil) -> SearchQuery {
        var added = filters
        if let tag { added.append(Filter(kind: .tag(Self.tagKey(tag)), negated: false)) }
        if let path { added.append(Filter(kind: .path(Self.pathKey(path)), negated: false)) }
        return SearchQuery(
            text: text, problems: problems, positive: positive, negations: negations, filters: added,
            matchesNothing: matchesNothing)
    }

    /// The operator examples for the hint row, only those that can match a visible kind.
    public static func hints(visibleKinds: Set<SearchScope>) -> [String] {
        let notes = visibleKinds.contains(.note)
        let titled = notes || visibleKinds.contains(.meeting)
        let audio = visibleKinds.contains(.dictation) || visibleKinds.contains(.meeting)
        var hints = ["\"exact phrase\"", "-word"]
        if titled { hints.append("file:title") }
        if notes { hints += ["content:words", "tag:work", "path:Work/Clients"] }
        if visibleKinds.count >= 2 { hints.append("type:\(orderedKinds(visibleKinds)[0].rawValue)") }
        hints.append("after:2026-12-01")
        if audio { hints.append("has:audio") }
        return hints
    }

    /// The `type:` problem, naming the accepted values among the visible kinds.
    static func typeProblem(visibleKinds: Set<SearchScope>) -> String {
        let names = orderedKinds(visibleKinds).map(\.rawValue)
        guard let last = names.last else { return "type: matches no kind here." }
        let list = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " or " + last
        return "type: takes \(list)."
    }

    static func dateProblem(_ field: String) -> String { "\(field): takes a date like 2026-12-01." }

    /// Notes, meetings, dictations, chats: the order of result groups and of every list of kinds.
    static func orderedKinds(_ kinds: Set<SearchScope>) -> [SearchScope] {
        [.note, .meeting, .dictation, .chat].filter(kinds.contains)
    }

    /// The FTS5 text for `kind`, the negated FTS5 texts, and the filters, or nil when the kind cannot match.
    func plan(for kind: SearchScope) -> Plan? {
        if matchesNothing { return nil }
        let types = filters.compactMap { filter -> (SearchScope, Bool)? in
            if case .type(let scope) = filter.kind { return (scope, filter.negated) }
            return nil
        }
        let included = types.filter { !$0.1 }.map(\.0)
        if !included.isEmpty, !included.contains(kind) { return nil }
        if types.contains(where: { $0.1 && $0.0 == kind }) { return nil }
        for filter in filters where !filter.negated {
            switch filter.kind {
            case .tag, .path: if kind != .note { return nil }
            case .audio: if kind == .note || kind == .chat { return nil }
            case .type, .after, .before: break
            }
        }
        var match: String?
        if let positive {
            guard let emitted = Self.emit(positive, for: kind) else { return nil }
            match = emitted
        }
        return Plan(match: match, negations: negations.compactMap { Self.emit($0, for: kind) }, filters: filters)
    }

    /// FTS5 text for one node, or nil when the node cannot match `kind`.
    static func emit(_ node: Node, for kind: SearchScope) -> String? {
        switch node {
        case .text(let value, let column, let prefix):
            let quoted = "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" + (prefix ? "*" : "")
            switch (column, kind) {
            case (nil, _): return quoted
            case (.title, .dictation), (.content, .meeting): return nil
            case (.title, _): return "{title} : " + quoted
            case (.content, .note): return "{body} : " + quoted
            case (.content, .chat): return "{your_words halo_words} : " + quoted
            case (.content, _): return "{raw_text cleaned_text corrected_text} : " + quoted
            }
        case .and(let children):
            var parts: [String] = []
            for child in children {
                guard let part = emit(child, for: kind) else { return nil }
                parts.append(wrap(child, part))
            }
            return parts.joined(separator: " AND ")
        case .or(let children):
            let parts = children.compactMap { child in emit(child, for: kind).map { (child, $0) } }
            if parts.count == 1 { return parts[0].1 }
            return parts.isEmpty ? nil : parts.map { wrap($0.0, $0.1) }.joined(separator: " OR ")
        }
    }

    private static func wrap(_ node: Node, _ text: String) -> String {
        if case .text = node { return text }
        return "(" + text + ")"
    }

    static func tagKey(_ value: String) -> String {
        var trimmed = Substring(value.trimmingCharacters(in: .whitespaces))
        if trimmed.first == "#" { trimmed = trimmed.dropFirst() }
        return Tags.key(String(trimmed))
    }

    static func pathKey(_ value: String) -> String {
        value.split(separator: "/").map { Folders.key($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// True when unicode61 would find a token: a letter, a number, or a private-use character.
    static func hasToken(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                .decimalNumber, .letterNumber, .otherNumber, .privateUse:
                true
            default:
                false
            }
        }
    }
}

extension SearchQuery {
    enum Column: Equatable, Sendable {
        case title
        case content
    }

    indirect enum Node: Equatable, Sendable {
        case text(String, column: Column?, prefix: Bool)
        case and([Node])
        case or([Node])
    }

    struct Day: Equatable, Sendable {
        let year: Int
        let month: Int
        let day: Int

        /// `YYYY-MM-DD` naming a real Gregorian day, else nil.
        init?(_ text: String) {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
                let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
            else { return nil }
            let components = DateComponents(year: year, month: month, day: day)
            guard components.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
            self.year = year
            self.month = month
            self.day = day
        }

        /// The start of this day in `calendar` and its time zone.
        func start(in calendar: Calendar) -> Date {
            let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
            return calendar.startOfDay(for: noon ?? .distantPast)
        }
    }

    struct Filter: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case tag(String)
            case path(String)
            case type(SearchScope)
            case after(Day)
            case before(Day)
            case audio
        }

        let kind: Kind
        let negated: Bool
    }

    struct Plan: Equatable, Sendable {
        let match: String?
        let negations: [String]
        let filters: [Filter]
    }
}

// MARK: - Lexer

private enum Token: Equatable {
    case open
    case close
    case or
    case minus
    case word(String, prefix: Bool)
    case phrase(String)
    case field(name: String, value: String, raw: String)
}

private struct Lexer {
    static let fields: Set<String> = ["file", "content", "tag", "path", "type", "after", "before", "has", "person"]

    private let chars: [Character]
    private var index = 0

    private init(_ text: String) {
        chars = Array(text)
    }

    static func tokens(_ text: String) -> [Token] {
        var lexer = Lexer(text)
        var tokens: [Token] = []
        while let token = lexer.next(after: tokens.last) { tokens.append(token) }
        if case .word(let value, _) = tokens.last, tokens.dropLast().last != .minus {
            tokens[tokens.count - 1] = .word(value, prefix: true)
        }
        return tokens
    }

    private mutating func next(after previous: Token?) -> Token? {
        while index < chars.count, chars[index].isWhitespace { index += 1 }
        guard index < chars.count else { return nil }
        let char = chars[index]
        switch char {
        case "(":
            index += 1
            return .open
        case ")":
            index += 1
            return .close
        case "\"":
            return .phrase(readPhrase())
        case "-"
        where index + 1 < chars.count && !chars[index + 1].isWhitespace && chars[index + 1] != ")"
            && previous != .minus:
            index += 1
            return .minus
        default:
            return readWord()
        }
    }

    private mutating func readPhrase() -> String {
        index += 1
        var value = ""
        while index < chars.count, chars[index] != "\"" {
            value.append(chars[index])
            index += 1
        }
        index += 1
        return value
    }

    private mutating func readWord() -> Token {
        var word = ""
        while index < chars.count, !chars[index].isWhitespace, chars[index] != "(", chars[index] != ")" {
            // `field:"a b"` takes the phrase as its value.
            if chars[index] == "\"", word.hasSuffix(":"), Self.fields.contains(word.dropLast().lowercased()) { break }
            word.append(chars[index])
            index += 1
        }
        if word == "OR" { return .or }
        guard let colon = word.firstIndex(of: ":") else { return .word(word, prefix: false) }
        let name = word[..<colon].lowercased()
        guard Self.fields.contains(name) else { return .word(word, prefix: false) }
        var value = String(word[word.index(after: colon)...])
        var raw = word
        if value.isEmpty, index < chars.count, chars[index] == "\"" {
            value = readPhrase()
            raw += "\"" + value + "\""
        }
        return .field(name: name, value: value, raw: raw)
    }
}

// MARK: - Parser

/// OR of ANDs of possibly negated items.
private typealias RawExpr = [[RawUnary]]

private struct RawUnary {
    let negated: Bool
    let item: RawItem
}

private indirect enum RawItem {
    case word(String, prefix: Bool)
    case phrase(String)
    case field(name: String, value: String, raw: String)
    case group(RawExpr)
}

private struct Parser {
    let tokens: [Token]
    var index = 0

    init(tokens: [Token]) {
        self.tokens = tokens
    }

    mutating func parseTop() -> RawExpr { parseOr(depth: 0) }

    private var peek: Token? { index < tokens.count ? tokens[index] : nil }

    private mutating func parseOr(depth: Int) -> RawExpr {
        var branches = [parseAnd(depth: depth)]
        while peek == .or {
            index += 1
            branches.append(parseAnd(depth: depth))
        }
        return branches.filter { !$0.isEmpty }
    }

    private mutating func parseAnd(depth: Int) -> [RawUnary] {
        var items: [RawUnary] = []
        while let token = peek {
            switch token {
            case .or:
                return items
            case .close:
                if depth > 0 { return items }
                index += 1
            case .minus:
                index += 1
                if let item = parsePrimary(depth: depth) { items.append(RawUnary(negated: true, item: item)) }
            default:
                if let item = parsePrimary(depth: depth) { items.append(RawUnary(negated: false, item: item)) }
            }
        }
        return items
    }

    private mutating func parsePrimary(depth: Int) -> RawItem? {
        guard let token = peek else { return nil }
        switch token {
        case .open:
            index += 1
            let inner = parseOr(depth: depth + 1)
            if peek == .close { index += 1 }
            return inner.isEmpty ? nil : .group(inner)
        case .word(let value, let prefix):
            index += 1
            return .word(value, prefix: prefix)
        case .phrase(let value):
            index += 1
            return .phrase(value)
        case .field(let name, let value, let raw):
            index += 1
            return .field(name: name, value: value, raw: raw)
        case .or, .close, .minus:
            return nil
        }
    }
}

// MARK: - Resolver

private struct Resolver {
    static let filterNames: Set<String> = ["tag", "path", "type", "after", "before", "has"]

    let visibleKinds: Set<SearchScope>
    var problems: [String] = []
    private var ignoredNoteFilters: [String] = []
    var positive: SearchQuery.Node?
    var negations: [SearchQuery.Node] = []
    var filters: [SearchQuery.Filter] = []
    var matchesNothing = false

    init(visibleKinds: Set<SearchScope>) {
        self.visibleKinds = visibleKinds
    }

    mutating func resolveTop(_ expr: RawExpr) {
        guard expr.count == 1 else {
            positive = group(expr)
            return
        }
        var positives: [SearchQuery.Node] = []
        for unary in expr[0] {
            if case .field(let name, let value, _) = unary.item, Self.filterNames.contains(name) {
                filter(name: name, value: value, negated: unary.negated)
            } else if let node = text(unary.item, grouped: false) {
                if unary.negated { negations.append(node) } else { positives.append(node) }
            }
        }
        positive = Self.combine(positives, or: false)
    }

    private mutating func group(_ expr: RawExpr) -> SearchQuery.Node? {
        let branches = expr.compactMap { and -> SearchQuery.Node? in
            let nodes = and.compactMap { unary -> SearchQuery.Node? in
                if unary.negated {
                    if case .field(let name, _, _) = unary.item, name == "person" {
                        add(SearchQuery.personProblem)
                    } else {
                        add(SearchQuery.minusPlacementProblem)
                    }
                    return nil
                }
                return text(unary.item, grouped: true)
            }
            return Self.combine(nodes, or: false)
        }
        return Self.combine(branches, or: true)
    }

    private mutating func text(_ item: RawItem, grouped: Bool) -> SearchQuery.Node? {
        switch item {
        case .word(let value, let prefix):
            return Self.term(value, column: nil, prefix: prefix)
        case .phrase(let value):
            return Self.term(value, column: nil, prefix: false)
        case .group(let expr):
            return group(expr)
        case .field(let name, let value, let raw):
            switch name {
            case "person":
                add(SearchQuery.personProblem)
                return nil
            case "file":
                if visibleKinds.contains(.note) || visibleKinds.contains(.meeting) {
                    return Self.term(value, column: .title, prefix: false)
                }
                add(SearchQuery.titleProblem)
                return Self.term(value, column: nil, prefix: false)
            case "content":
                return Self.term(value, column: .content, prefix: false)
            default:
                if grouped { add(SearchQuery.filterPlacementProblem) }
                return Self.term(raw, column: nil, prefix: false)
            }
        }
    }

    private mutating func filter(name: String, value: String, negated: Bool) {
        if name == "tag" || name == "path" {
            guard visibleKinds.contains(.note) else {
                guard !ignoredNoteFilters.contains(name) else { return }
                let earlier = problems.firstIndex(of: SearchQuery.notesProblem(ignoredNoteFilters))
                ignoredNoteFilters.append(name)
                let problem = SearchQuery.notesProblem(ignoredNoteFilters)
                if let earlier { problems[earlier] = problem } else { add(problem) }
                return
            }
            if name == "tag" {
                let key = SearchQuery.tagKey(value)
                if !key.isEmpty { filters.append(.init(kind: .tag(key), negated: negated)) }
            } else {
                let key = SearchQuery.pathKey(value)
                if !key.isEmpty { filters.append(.init(kind: .path(key), negated: negated)) }
            }
            return
        }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return }
        let kind: SearchQuery.Filter.Kind?
        let problem: String
        switch name {
        case "type":
            let lowered = trimmed.lowercased()
            let singular = lowered.hasSuffix("s") ? String(lowered.dropLast()) : lowered
            kind = SearchScope(rawValue: singular).flatMap { visibleKinds.contains($0) ? .type($0) : nil }
            problem = SearchQuery.typeProblem(visibleKinds: visibleKinds)
        case "after", "before":
            kind = SearchQuery.Day(trimmed).map { name == "after" ? .after($0) : .before($0) }
            problem = SearchQuery.dateProblem(name)
        default:
            kind = trimmed.lowercased() == "audio" ? .audio : nil
            problem = SearchQuery.audioProblem
        }
        guard let kind else {
            add(problem)
            if !negated { matchesNothing = true }
            return
        }
        filters.append(.init(kind: kind, negated: negated))
    }

    private mutating func add(_ problem: String) {
        if !problems.contains(problem) { problems.append(problem) }
    }

    private static func term(_ value: String, column: SearchQuery.Column?, prefix: Bool) -> SearchQuery.Node? {
        SearchQuery.hasToken(value) ? .text(value, column: column, prefix: prefix) : nil
    }

    private static func combine(_ nodes: [SearchQuery.Node], or: Bool) -> SearchQuery.Node? {
        switch nodes.count {
        case 0: nil
        case 1: nodes[0]
        default: or ? .or(nodes) : .and(nodes)
        }
    }
}
