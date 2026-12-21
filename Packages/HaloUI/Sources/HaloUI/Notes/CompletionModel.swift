import Foundation
import HaloCore
import HaloNotes
import Observation

/// A note the link popover can offer (design D11).
public struct NoteCandidate: Sendable, Equatable {
    public var title: String
    /// The folder path shown under the title, if the note is in a folder.
    public var folderPath: String?
    public var aliases: [String]
    /// The note's own `halo:` link, for a title a wikilink cannot hold (add-notes-live-editing D5).
    public var url: String?

    public init(title: String, folderPath: String? = nil, aliases: [String] = [], url: String? = nil) {
        self.title = title
        self.folderPath = folderPath
        self.aliases = aliases
        self.url = url
    }
}

/// A block of a note the `^` popover can offer: its first 80 characters and its id, if it has one.
public struct BlockCandidate: Sendable, Equatable {
    public var excerpt: String
    public var blockID: String?
    /// The block's range in its note, for the App to add an id when it has none (design D9).
    public var range: NSRange

    public init(excerpt: String, blockID: String?, range: NSRange) {
        self.excerpt = excerpt
        self.blockID = blockID
        self.range = range
    }
}

/// The relative days `@` offers (design D11).
public enum RelativeDay: String, Sendable, CaseIterable {
    case today, tomorrow, yesterday
}

/// Where the popover's candidates come from: closures the App supplies over the store.
/// HaloUI never reads the store (design D2).
public struct CompletionSource {
    /// Every note that can be linked, titles and aliases.
    public var notes: @MainActor () -> [NoteCandidate]
    /// The headings of the note with this title, in order.
    public var headings: @MainActor (_ title: String) -> [String]
    /// The blocks of the note with this title (paragraphs, list items, quotes).
    public var blocks: @MainActor (_ title: String) -> [BlockCandidate]
    /// Every tag path in the library.
    public var tags: @MainActor () -> [String]
    /// The daily note title for a relative day, in the "Daily note title" format (design D16).
    public var dailyTitle: @MainActor (RelativeDay) -> String
    /// Gives a block that has none a new id, written into its note in the same change set
    /// as the link (design D9); returns the id, or nil when it could not be added.
    public var ensureBlockID: @MainActor (_ title: String, BlockCandidate) -> String?
    /// Ranks titles for a query when the library's `TitleMatcher` is present; nil ranks by
    /// prefix, then substring.
    public var rank: (@MainActor (_ query: String, [NoteCandidate]) -> [NoteCandidate])?
    /// The clock Date… and the link editor's date picker open on, so their today is the note's (the App passes its
    /// note clock).
    public var clock: @MainActor () -> NoteClock = { NoteClock() }
    /// The daily note title for any day, for Date… (add-notes-live-editing D2); the App passes its format.
    public var dailyNoteTitle: @MainActor (Date) -> String = { date in
        MomentFormat.format("YYYY-MM-DD", date: date, calendar: .current, locale: Locale(identifier: "en_US_POSIX"))
    }
    /// The day a daily note title names, or nil for any other title, so the link editor offers the date picker for
    /// a daily note link (add-notes-live-editing D5); the App passes its format.
    public var dailyNoteDate: @MainActor (String) -> Date? = { title in
        // The default format, YYYY-MM-DD.
        let parts = title.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        let calendar = Calendar.current
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    public init(
        notes: @escaping @MainActor () -> [NoteCandidate] = { [] },
        headings: @escaping @MainActor (String) -> [String] = { _ in [] },
        blocks: @escaping @MainActor (String) -> [BlockCandidate] = { _ in [] },
        tags: @escaping @MainActor () -> [String] = { [] },
        dailyTitle: @escaping @MainActor (RelativeDay) -> String = { $0.rawValue },
        ensureBlockID: @escaping @MainActor (String, BlockCandidate) -> String? = { _, block in block.blockID },
        rank: (@MainActor (String, [NoteCandidate]) -> [NoteCandidate])? = nil
    ) {
        self.notes = notes
        self.headings = headings
        self.blocks = blocks
        self.tags = tags
        self.dailyTitle = dailyTitle
        self.ensureBlockID = ensureBlockID
        self.rank = rank
    }

    public static var empty: CompletionSource { CompletionSource() }
}

/// What the text before the caret asks to complete (design D11).
public enum CompletionTrigger: Sendable, Equatable {
    /// `[[query` (or `![[query`).
    case link(query: String)
    /// `[[Target#query`.
    case heading(target: String, query: String)
    /// `[[Target#^query`.
    case block(target: String, query: String)
    /// `@query` at a word start.
    case mention(query: String)
    /// `#query` after whitespace or at a line start.
    case tag(query: String)
    /// `/query` at a line start or after whitespace.
    case slash(query: String)
}

/// The trigger and the range it covers: from the trigger's first character to the caret.
public struct CompletionContext: Sendable, Equatable {
    public var trigger: CompletionTrigger
    public var range: NSRange
    /// For a link: the text right after the caret up to `]]` when the link is already closed
    /// or carries display text (`|selection]]`, design D11 ⌘K), which a choice keeps.
    public var suffix: String
    /// True when only whitespace precedes the trigger on its line.
    public var atLineStart: Bool
    /// True when the trigger is in a table row, where "/" lists only the inline items (add-notes-live-editing D2).
    public var inTableRow: Bool

    public init(
        trigger: CompletionTrigger, range: NSRange, suffix: String = "", atLineStart: Bool = false,
        inTableRow: Bool = false
    ) {
        self.trigger = trigger
        self.range = range
        self.suffix = suffix
        self.atLineStart = atLineStart
        self.inTableRow = inTableRow
    }
}

/// One row of the popover.
public struct CompletionItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case note(title: String)
        /// "Create 'typed text'": the link is inserted and the App creates the note.
        case create(title: String)
        case heading(target: String, heading: String)
        case block(target: String, BlockCandidate)
        case day(RelativeDay, title: String)
        case tag(path: String)
        case command(SlashCommand)
    }

    public var id: Int
    public var kind: Kind
    public var title: String
    /// Secondary text in `ink2`: a folder path, the alias that matched, a block id.
    public var detail: String?
}

/// The edit a choice makes, applied by the text view as one undoable change.
public struct CompletionEdit: Sendable, Equatable {
    public var range: NSRange
    public var text: String
    /// The caret, as an offset into `text`.
    public var caret: Int
    /// True when the popover stays open (⇥ completes without closing).
    public var keepsOpen: Bool
    /// A note the App creates for a "Create" row (design D9, D16).
    public var createsNote: String?
    /// A slash command the App performs instead of inserting text (Insert Template…).
    public var command: SlashCommand?
    /// A component the text view writes in place of the range, after its chooser when it has one
    /// (add-notes-live-editing D2); the range is left as typed until then.
    public var component: NoteComponent?
}

/// The popover's state: the trigger, its rows and the selected row (design D11). Pure, so
/// the trigger rules, ranking and edits are tested without a window.
@MainActor @Observable public final class CompletionModel {
    public static let rowLimit = 50

    @ObservationIgnored public let source: CompletionSource
    public private(set) var context: CompletionContext?
    public private(set) var rows: [CompletionItem] = []
    public private(set) var selectedIndex = 0
    /// The clock for Today's Date and Current Time.
    @ObservationIgnored public var now: () -> Date = Date.init

    public init(source: CompletionSource) {
        self.source = source
    }

    public var isActive: Bool { context != nil && !rows.isEmpty }
    public var selectedRow: CompletionItem? { rows.indices.contains(selectedIndex) ? rows[selectedIndex] : nil }

    /// Re-reads the trigger at `caret` and rebuilds the rows; closes when there is none.
    /// `scanStart` is a block start at or before the caret with the scanner state there (the
    /// styler's), so only one block is scanned (the per-keystroke rule, design D5).
    public func update(text: NSString, caret: Int, scanStart: ScanStart? = nil) {
        guard let found = Self.context(in: text, caret: caret, scanStart: scanStart) else {
            close()
            return
        }
        // A refresh of the same trigger keeps the selected row; a new query starts at the top.
        let previous = context?.trigger == found.trigger ? selectedRow?.kind : nil
        context = found
        rows = makeRows(for: found)
        selectedIndex = previous.flatMap { kind in rows.firstIndex { $0.kind == kind } } ?? 0
    }

    public func close() {
        context = nil
        rows = []
        selectedIndex = 0
    }

    public func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + rows.count) % rows.count
    }

    public func select(_ index: Int) {
        if rows.indices.contains(index) { selectedIndex = index }
    }

    /// ⏎: the selected row's full insertion; the popover closes.
    public func accept() -> CompletionEdit? {
        guard let row = selectedRow, let context else { return nil }
        let edit = edit(for: row, in: context, complete: true)
        if edit?.keepsOpen != true { close() }
        return edit
    }

    /// ⇥: completes the selected row's name without closing the link, and stays open.
    public func complete() -> CompletionEdit? {
        guard let row = selectedRow, let context else { return nil }
        return edit(for: row, in: context, complete: false)
    }

    // MARK: Trigger rules

    /// A line start where the block scanner can begin, with its state there.
    public typealias ScanStart = (start: Int, state: BlockScanner.State)

    /// The trigger the text before `caret` holds, or nil. Inside code (a fenced block, front
    /// matter or a code span) nothing triggers.
    public static func context(in text: NSString, caret: Int, scanStart: ScanStart? = nil) -> CompletionContext? {
        guard caret >= 0, caret <= text.length else { return nil }
        let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: caret - lineStart))
        guard var found = trigger(before: before, lineStart: lineStart, text: text, caret: caret) else { return nil }
        let start = scanStart.flatMap { $0.start <= found.range.location ? $0 : nil } ?? (0, .initial)
        let block = BlockScanner.scanBlock(
            containing: found.range.location, in: text, from: start.start, state: start.state)
        guard !isInsideCode(text, offset: found.range.location, block: block) else { return nil }
        found.inTableRow = block?.kind == .tableRow
        return found
    }

    private static func trigger(before: String, lineStart: Int, text: NSString, caret: Int) -> CompletionContext? {
        let units = Array(before.utf16)
        if let open = lastLinkOpen(units) {
            let inner = String(decoding: units[(open + 2)...], as: UTF16.self)
            guard !inner.contains("|"), !inner.contains("]") else { return nil }
            let range = NSRange(location: lineStart + open, length: units.count - open)
            let suffix = linkSuffix(text, caret: caret)
            if let hash = inner.firstIndex(of: "#") {
                let target = String(inner[..<hash])
                let rest = String(inner[inner.index(after: hash)...])
                if rest.hasPrefix("^") {
                    return CompletionContext(
                        trigger: .block(target: target, query: String(rest.dropFirst())), range: range, suffix: suffix)
                }
                return CompletionContext(trigger: .heading(target: target, query: rest), range: range, suffix: suffix)
            }
            return CompletionContext(trigger: .link(query: inner), range: range, suffix: suffix)
        }
        // `@`, `#` and `/` take the word before the caret.
        var start = units.count
        while start > 0, !isSpace(units[start - 1]) { start -= 1 }
        guard start < units.count else { return nil }
        let word = String(decoding: units[start...], as: UTF16.self)
        let range = NSRange(location: lineStart + start, length: units.count - start)
        let query = String(word.dropFirst())
        switch word.first {
        case "@":
            guard !query.contains("@") else { return nil }
            return CompletionContext(trigger: .mention(query: query), range: range)
        case "#":
            guard query.unicodeScalars.allSatisfy(isTagScalar) else { return nil }
            return CompletionContext(trigger: .tag(query: query), range: range)
        case "/":
            guard !query.contains("/") else { return nil }
            let leading = units[..<start].allSatisfy { $0 == 0x20 || $0 == 0x09 }
            return CompletionContext(trigger: .slash(query: query), range: range, atLineStart: leading)
        default:
            return nil
        }
    }

    /// The offset of the last `[[` on the line with no `]]` after it, when it opens a link.
    private static func lastLinkOpen(_ units: [UInt16]) -> Int? {
        var index = units.count - 2
        while index >= 0 {
            if units[index] == 0x5D, units[index + 1] == 0x5D { return nil }
            if units[index] == 0x5B, units[index + 1] == 0x5B { return index }
            index -= 1
        }
        return nil
    }

    /// The text after the caret that belongs to the link: `|display]]` or `]]`.
    private static func linkSuffix(_ text: NSString, caret: Int) -> String {
        let lineEnd = NSMaxRange(text.lineRange(for: NSRange(location: caret, length: 0)))
        let after = text.substring(with: NSRange(location: caret, length: lineEnd - caret))
        guard let close = after.range(of: "]]") else { return "" }
        let inside = after[..<close.lowerBound]
        guard inside.isEmpty || inside.hasPrefix("|"), !inside.contains("[") else { return "" }
        return String(after[..<close.upperBound])
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x28 || unit == 0x0A || unit == 0x0D
    }

    private static func isTagScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil || "/-_".unicodeScalars.contains(scalar)
    }

    private static func isInsideCode(_ text: NSString, offset: Int, block: BlockScanner.ScannedBlock?) -> Bool {
        guard let block else { return false }
        switch block.kind {
        case .codeBlock, .frontMatter: return true
        default: break
        }
        return BlockScanner.tokens(of: block, in: text).contains {
            $0.kind == .codeSpan && $0.range.location < offset && offset < NSMaxRange($0.range)
        }
    }

    // MARK: Rows

    private func makeRows(for context: CompletionContext) -> [CompletionItem] {
        var kinds: [(CompletionItem.Kind, String, String?)] = []
        switch context.trigger {
        case .link(let query):
            kinds = noteRows(query)
            let typed = query.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, !source.notes().contains(where: { TitleKey.make($0.title) == TitleKey.make(typed) }) {
                kinds.append((.create(title: typed), "Create '\(typed)'", nil))
            }
        case .heading(let target, let query):
            kinds = Self.filter(source.headings(target), query: query) { $0 }.map {
                (.heading(target: target, heading: $0), $0, nil)
            }
        case .block(let target, let query):
            kinds = Self.filter(source.blocks(target), query: query) { $0.excerpt }.map {
                (.block(target: target, $0), $0.excerpt, $0.blockID.map { "^" + $0 })
            }
        case .mention(let query):
            let days = RelativeDay.allCases.filter { query.isEmpty || $0.rawValue.hasPrefix(query.lowercased()) }
            kinds = days.map { day in
                let title = source.dailyTitle(day)
                return (.day(day, title: title), day.rawValue.capitalized, title)
            }
            kinds += noteRows(query)
        case .tag(let query):
            let tags = Self.filter(source.tags(), query: query) { $0 }
            kinds = tags.map { (.tag(path: $0), "#" + $0, nil) }
            if !query.isEmpty, TagEditor.isValidPath(query),
                !tags.contains(where: { TitleKey.make($0) == TitleKey.make(query) })
            {
                kinds.append((.tag(path: query), "#" + query, "New tag"))
            }
        case .slash(let query):
            kinds = SlashCommand.matching(query, inTableRow: context.inTableRow).map {
                (.command($0), $0.title, $0.help)
            }
        }
        return kinds.prefix(Self.rowLimit).enumerated().map { index, item in
            CompletionItem(id: index, kind: item.0, title: item.1, detail: item.2)
        }
    }

    private func noteRows(_ query: String) -> [(CompletionItem.Kind, String, String?)] {
        let notes = source.notes()
        let key = TitleKey.make(query)
        let ranked: [NoteCandidate] = source.rank?(query, notes) ?? Self.rank(key, notes)
        return ranked.map { note in
            let alias =
                key.isEmpty || TitleKey.make(note.title).contains(key)
                ? nil : note.aliases.first { TitleKey.make($0).contains(key) }
            let detail = [alias, note.folderPath].compactMap { $0 }.joined(separator: " \u{00B7} ")
            return (.note(title: note.title), note.title, detail.isEmpty ? nil : detail)
        }
    }

    /// Prefix matches first, then substring matches, each in the order given; titles before aliases.
    static func rank(_ key: String, _ notes: [NoteCandidate]) -> [NoteCandidate] {
        guard !key.isEmpty else { return notes }
        func score(_ note: NoteCandidate) -> Int? {
            let title = TitleKey.make(note.title)
            if title.hasPrefix(key) { return 0 }
            if title.contains(key) { return 1 }
            let aliases = note.aliases.map(TitleKey.make)
            if aliases.contains(where: { $0.hasPrefix(key) }) { return 2 }
            if aliases.contains(where: { $0.contains(key) }) { return 3 }
            return nil
        }
        return notes.enumerated().compactMap { index, note in score(note).map { ($0, index, note) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    static func filter<T>(_ items: [T], query: String, key: (T) -> String) -> [T] {
        let wanted = TitleKey.make(query)
        guard !wanted.isEmpty else { return items }
        let prefix = items.filter { TitleKey.make(key($0)).hasPrefix(wanted) }
        let rest = items.filter {
            let candidate = TitleKey.make(key($0))
            return !candidate.hasPrefix(wanted) && candidate.contains(wanted)
        }
        return prefix + rest
    }

    // MARK: Edits

    private func edit(for row: CompletionItem, in context: CompletionContext, complete: Bool) -> CompletionEdit? {
        let range = context.range
        func link(_ inner: String, creates: String? = nil) -> CompletionEdit {
            if complete, !context.suffix.isEmpty {
                // The link is already closed (or carries `|display`): only the target changes,
                // so display text keeps its provenance, and the caret goes past the `]]`.
                let text = "[[" + inner
                let caret = (text as NSString).length + (context.suffix as NSString).length
                return CompletionEdit(range: range, text: text, caret: caret, keepsOpen: false, createsNote: creates)
            }
            if complete {
                let text = "[[" + inner + "]]"
                return CompletionEdit(
                    range: range, text: text, caret: (text as NSString).length, keepsOpen: false, createsNote: creates)
            }
            let text = "[[" + inner
            return CompletionEdit(range: range, text: text, caret: (text as NSString).length, keepsOpen: true)
        }
        switch row.kind {
        case .note(let title):
            if case .mention = context.trigger {
                return CompletionEdit(
                    range: range, text: "[[\(title)]]", caret: ("[[\(title)]]" as NSString).length, keepsOpen: false)
            }
            return link(title)
        case .create(let title):
            return link(title, creates: complete ? title : nil)
        case .heading(let target, let heading):
            return link("\(target)#\(heading)")
        case .block(let target, let block):
            guard complete else { return link("\(target)#^\(block.blockID ?? "")") }
            guard let id = block.blockID ?? source.ensureBlockID(target, block) else { return nil }
            return link("\(target)#^\(id)")
        case .day(_, let title):
            let text = "[[\(title)]]"
            return CompletionEdit(range: range, text: text, caret: (text as NSString).length, keepsOpen: false)
        case .tag(let path):
            let text = "#" + path
            return CompletionEdit(range: range, text: text, caret: (text as NSString).length, keepsOpen: !complete)
        case .command(let command):
            guard complete else { return nil }
            return command.edit(replacing: range, now: now())
        }
    }
}
