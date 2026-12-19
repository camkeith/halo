import Foundation
import HaloNotes

/// The note inspector's tabs (design D18).
public enum NoteInspectorTab: String, CaseIterable, Sendable, Identifiable {
    case properties, links, outline, history

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .properties: "Properties"
        case .links: "Links"
        case .outline: "Outline"
        case .history: "History"
        }
    }

    /// ⌃⌥1 to ⌃⌥4 inside the inspector.
    public var shortcutDigit: Character {
        switch self {
        case .properties: "1"
        case .links: "2"
        case .outline: "3"
        case .history: "4"
        }
    }
}

/// The calendar, locale and time zone notes are shown in, and the current instant.
public struct NoteClock: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var locale: Locale
    public var timeZone: TimeZone

    public init(
        now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current, timeZone: TimeZone = .current
    ) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.timeZone = timeZone
    }

    /// The localized short time ("14:02", "2:02 PM").
    public func time(_ date: Date) -> String {
        formatter(time: true, template: nil).string(from: date)
    }

    /// The day ("3 Dec 2026" in an English locale that writes the day first).
    public func day(_ date: Date) -> String {
        formatter(time: false, template: "dMMMy").string(from: date)
    }

    /// An instant: "3 Dec 2026 at 14:02" (design D14).
    public func instant(_ date: Date) -> String {
        "\(day(date)) at \(time(date))"
    }

    /// A version's time: the time alone today, else the instant.
    public func versionTime(_ date: Date) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        return calendar.isDate(date, inSameDayAs: now) ? time(date) : instant(date)
    }

    private func formatter(time: Bool, template: String?) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        if let template {
            formatter.setLocalizedDateFormatFromTemplate(template)
        } else {
            formatter.dateStyle = .none
            formatter.timeStyle = time ? .short : .none
        }
        return formatter
    }
}

// MARK: Properties (design D4)

extension PropertyType {
    /// The type menu's title.
    public var title: String { rawValue.capitalized }
}

/// One front matter property as the Properties panel shows it.
public struct PropertyRowState: Sendable, Equatable, Identifiable {
    public var name: String
    public var nameKey: String
    public var value: PropertyValue
    /// The library's type for this name, nil until one is set.
    public var type: PropertyType?

    public var id: String { nameKey }

    public init(name: String, nameKey: String, value: PropertyValue, type: PropertyType?) {
        self.name = name
        self.nameKey = nameKey
        self.value = value
        self.type = type
    }

    public var isSupported: Bool {
        if case .unsupported = value { false } else { true }
    }

    /// The value as text: a list joined with commas, an unsupported entry as written.
    public var displayValue: String {
        switch value {
        case .empty: ""
        case .scalar(let scalar): scalar
        case .list(let items): items.joined(separator: ", ")
        case .unsupported(let text): text
        }
    }

    /// "Doesn't match the type date." when the value does not fit the name's type.
    public var mismatch: String? {
        guard isSupported, let type, !type.fits(value) else { return nil }
        return NoteInspectorCopy.mismatch(type)
    }
}

public struct PropertiesPanelState: Sendable, Equatable {
    public var rows: [PropertyRowState]

    public init(rows: [PropertyRowState]) {
        self.rows = rows
    }

    /// The rows of `properties`, typed by the library's `types` (by name key).
    public static func make(_ properties: [Property], types: [String: PropertyType]) -> PropertiesPanelState {
        PropertiesPanelState(
            rows: properties.map {
                PropertyRowState(
                    name: $0.name, nameKey: $0.nameKey, value: $0.value,
                    type: types[$0.nameKey] ?? PropertyType.reserved($0.name) ?? $0.inferredType)
            })
    }

    public var supported: [PropertyRowState] { rows.filter(\.isSupported) }
    public var unsupported: [PropertyRowState] { rows.filter { !$0.isSupported } }
}

// MARK: Links (design D10)

/// A line of another note, with the link text marked, as Backlinks and Unlinked mentions show it.
public struct LinkLine: Sendable, Equatable {
    public var text: String
    /// UTF-16 ranges in `text` to mark.
    public var marked: [NSRange]

    public init(text: String, marked: [NSRange]) {
        self.text = text
        self.marked = marked
    }

    /// The line as a reader sees it: every wikilink shown as its display text (or target),
    /// and the link at `linkRange` (UTF-16, in `line`) marked. "Ask [[Q1 plan]] owners"
    /// reads "Ask Q1 plan owners" with "Q1 plan" marked.
    public static func backlink(line: String, linkRange: NSRange) -> LinkLine {
        let source = line as NSString
        let links = HaloMarkdown.parse(line).links.filter { $0.syntax == .wikilink }
            .sorted { $0.range.location < $1.range.location }
        var text = ""
        var marked: [NSRange] = []
        var position = 0
        for link in links where link.range.location >= position {
            text += source.substring(with: NSRange(location: position, length: link.range.location - position))
            let shown = link.display ?? (link.target.isEmpty ? anchorText(link.anchor) : link.target)
            let start = (text as NSString).length
            text += shown
            if NSIntersectionRange(link.range, linkRange).length > 0 || link.range.location == linkRange.location {
                marked.append(NSRange(location: start, length: (shown as NSString).length))
            }
            position = NSMaxRange(link.range)
        }
        text += source.substring(from: position)
        return trimmed(LinkLine(text: text, marked: marked))
    }

    /// A mention line with the matched words (UTF-16, in `line`) marked.
    public static func mention(line: String, match: NSRange) -> LinkLine {
        trimmed(LinkLine(text: line, marked: [match]))
    }

    private static func anchorText(_ anchor: Link.Anchor?) -> String {
        switch anchor {
        case .heading(let heading): heading
        case .block(let id): "^" + id
        case nil: ""
        }
    }

    private static func trimmed(_ line: LinkLine) -> LinkLine {
        let text = line.text as NSString
        var start = 0
        var end = text.length
        while start < end, Character(UnicodeScalar(text.character(at: start)) ?? " ").isWhitespace { start += 1 }
        while end > start, Character(UnicodeScalar(text.character(at: end - 1)) ?? " ").isWhitespace { end -= 1 }
        return LinkLine(
            text: text.substring(with: NSRange(location: start, length: end - start)),
            marked: line.marked.map { NSRange(location: max(0, $0.location - start), length: $0.length) })
    }
}

/// One occurrence of a backlink.
public struct BacklinkOccurrence: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case link
        case embed
        case property(name: String)
    }

    public var id: Int
    public var kind: Kind
    public var line: LinkLine

    public init(id: Int, kind: Kind, line: LinkLine) {
        self.id = id
        self.kind = kind
        self.line = line
    }

    /// "Embedded in" or "Property <name>"; nil for a plain link.
    public var label: String? {
        switch kind {
        case .link: nil
        case .embed: NoteInspectorCopy.embeddedIn
        case .property(let name): NoteInspectorCopy.property(name)
        }
    }
}

/// The backlinks from one note.
public struct BacklinkGroup: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var occurrences: [BacklinkOccurrence]

    public init(id: String, title: String, occurrences: [BacklinkOccurrence]) {
        self.id = id
        self.title = title
        self.occurrences = occurrences
    }
}

/// An unlinked mention in another note.
public struct MentionHit: Sendable, Equatable, Identifiable {
    public var id: String
    public var noteID: String
    public var noteTitle: String
    public var line: LinkLine

    public init(id: String, noteID: String, noteTitle: String, line: LinkLine) {
        self.id = id
        self.noteID = noteID
        self.noteTitle = noteTitle
        self.line = line
    }
}

/// A note that says something close to the open one (add-context-retrieval D11).
public struct RelatedNote: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// The start of the passage that is closest.
    public var line: String

    public init(id: String, title: String, line: String) {
        self.id = id
        self.title = title
        self.line = line
    }
}

public struct LinksPanelState: Sendable, Equatable {
    public var backlinks: [BacklinkGroup]
    /// Titles of the notes this note links to.
    public var outgoing: [String]
    /// Link targets with no note yet.
    public var unresolved: [String]
    public var mentions: [MentionHit]
    public var related: [RelatedNote]

    public init(
        backlinks: [BacklinkGroup] = [], outgoing: [String] = [], unresolved: [String] = [],
        mentions: [MentionHit] = [], related: [RelatedNote] = []
    ) {
        self.backlinks = backlinks
        self.outgoing = outgoing
        self.unresolved = unresolved
        self.mentions = mentions
        self.related = related
    }

    public var isEmpty: Bool {
        backlinks.isEmpty && outgoing.isEmpty && unresolved.isEmpty && mentions.isEmpty
    }
}

// MARK: Outline (design D11)

public struct OutlineItem: Sendable, Equatable, Identifiable {
    public var id: Int
    public var level: Int
    public var text: String
    /// The heading's offset in the note.
    public var offset: Int
}

public struct OutlineState: Sendable, Equatable {
    public var items: [OutlineItem]
    /// The heading whose section holds the caret.
    public var currentID: Int?

    public init(items: [OutlineItem], currentID: Int? = nil) {
        self.items = items
        self.currentID = currentID
    }

    /// The headings of `document`, with the section that holds `caret` current.
    public static func make(_ document: NoteDocument, caret: Int) -> OutlineState {
        let items = document.headings.enumerated().map { index, block in
            let level: Int
            if case .heading(let value) = block.kind { level = value } else { level = 1 }
            return OutlineItem(id: index, level: level, text: block.headingText ?? "", offset: block.range.location)
        }
        return OutlineState(items: items, currentID: items.last { $0.offset <= caret }?.id)
    }
}

// MARK: History (design D14)

public enum NoteAuthor: Sendable, Equatable {
    case owner
    case agent

    public var label: String {
        switch self {
        case .owner: "You"
        case .agent: "Halo agent"
        }
    }
}

public struct HistoryRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var createdAt: Date
    public var author: NoteAuthor
    /// The change message, rendered from live titles.
    public var message: String
    /// The name of a named version.
    public var name: String?

    public init(id: String, createdAt: Date, author: NoteAuthor, message: String, name: String? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.author = author
        self.message = message
        self.name = name
    }
}

public struct HistoryPanelState: Sendable, Equatable {
    /// Newest first.
    public var rows: [HistoryRow]
    public var selectedID: String?
    public var noteTitle: String

    public init(rows: [HistoryRow], selectedID: String? = nil, noteTitle: String) {
        self.rows = rows
        self.selectedID = selectedID
        self.noteTitle = noteTitle
    }

    /// Versions before the current one, which Remove from History deletes.
    public var earlierCount: Int { max(0, rows.count - 1) }
}

/// One line of a diff.
public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case unchanged, added, removed
    }

    public var kind: Kind
    public var text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    /// VoiceOver's value: the fills are neutral and the strike is visual only.
    public var accessibilityValue: String {
        switch kind {
        case .unchanged: text
        case .added: "Added: \(text)"
        case .removed: "Removed: \(text)"
        }
    }
}

public enum DiffRow: Sendable, Equatable, Identifiable {
    case line(Int, DiffLine)
    /// A run of unchanged lines folded away: its first index and count.
    case folded(Int, count: Int)

    public var id: Int {
        switch self {
        case .line(let index, _), .folded(let index, _): index
        }
    }
}

public struct DiffState: Sendable, Equatable {
    /// Unchanged lines kept on each side of a change.
    public static let context = 3

    public var comparedAt: Date
    public var rows: [DiffRow]

    public init(comparedAt: Date, lines: [DiffLine]) {
        self.comparedAt = comparedAt
        rows = Self.fold(lines)
    }

    /// Unchanged runs longer than the context around changes fold to one row.
    public static func fold(_ lines: [DiffLine], context: Int = context) -> [DiffRow] {
        var rows: [DiffRow] = []
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .unchanged else {
                rows.append(.line(index, lines[index]))
                index += 1
                continue
            }
            var end = index
            while end < lines.count, lines[end].kind == .unchanged { end += 1 }
            let keepBefore = index == 0 ? 0 : context
            let keepAfter = end == lines.count ? 0 : context
            if end - index > keepBefore + keepAfter + 1 {
                for offset in index..<(index + keepBefore) { rows.append(.line(offset, lines[offset])) }
                rows.append(.folded(index + keepBefore, count: end - index - keepBefore - keepAfter))
                for offset in (end - keepAfter)..<end { rows.append(.line(offset, lines[offset])) }
            } else {
                for offset in index..<end { rows.append(.line(offset, lines[offset])) }
            }
            index = end
        }
        return rows
    }
}

/// A read-only view of the note at an instant (design D14).
public struct AsOfState: Sendable, Equatable {
    public var instant: Date
    /// False when the instant is before the note was created.
    public var existed: Bool

    public init(instant: Date, existed: Bool) {
        self.instant = instant
        self.existed = existed
    }
}

// MARK: Attachments (design D12)

public enum AttachmentRefusal: Sendable, Equatable {
    case unsupportedType
    case tooLarge

    public var message: String {
        switch self {
        case .unsupportedType: NoteInspectorCopy.attachmentType
        case .tooLarge: NoteInspectorCopy.attachmentTooLarge
        }
    }
}

// MARK: Copy

/// Every sentence the inspector, the history views and the note sheets show (design D10, D12,
/// D14, D16), so tests and snapshots read one source.
public enum NoteInspectorCopy {
    // Properties (D4)
    public static let editInSource = "Edit in source"
    public static let typeMenu = "Type"
    public static let noProperties = "No properties"
    public static func mismatch(_ type: PropertyType) -> String { "Doesn't match the type \(type.rawValue)." }

    // Links (D10)
    public static let backlinks = "Backlinks"
    public static let outgoing = "Outgoing links"
    public static let notCreatedYet = "Not created yet"
    public static let create = "Create"
    public static let unlinkedMentions = "Unlinked mentions"
    public static let link = "Link"
    public static let linkAll = "Link All"
    public static let embeddedIn = "Embedded in"
    public static let noLinks = "No links yet"
    public static let related = "Related notes"
    public static func property(_ name: String) -> String { "Property \(name)" }

    // Outline (D11)
    public static let noHeadings = "No headings"

    // History (D14)
    public static let historyFooter =
        "Halo keeps every version for a day, then one an hour for 30 days, then one a day. Save Version keeps one for good."
    public static let noVersions = "No earlier versions"
    public static let restoreVersion = "Restore This Version"
    public static let openAsOf = "Open As Of\u{2026}"
    public static let removeFromHistory = "Remove from History\u{2026}"
    public static let removeFromHistoryTitle = "Remove from History"
    public static let remove = "Remove"
    public static let done = "Done"
    public static let cancel = "Cancel"
    public static let didNotExist = "This note didn't exist yet."
    public static func comparing(_ time: String) -> String { "Comparing \(time) with the version before" }
    public static func asOf(_ instant: String) -> String { "As of \(instant)" }
    public static func folded(_ count: Int) -> String { count == 1 ? "1 unchanged line" : "\(count) unchanged lines" }
    public static func removeConfirmation(count: Int, title: String) -> String {
        let versions = count == 1 ? "1 earlier version" : "\(count) earlier versions"
        return
            "Remove \(versions) of '\(title)'? The current text stays. Images and PDFs that only these versions use are deleted too. The note's earlier titles stay in its history until you erase the note. This can't be undone."
    }

    // Save Version (D14)
    public static let saveVersionTitle = "Save Version"
    public static let versionName = "Version name"
    public static let save = "Save"
    public static func defaultVersionName(_ day: String) -> String { "Version \(day)" }

    // Templates (D16)
    public static let templates = "Templates"
    public static let newTemplate = "New Template"
    public static let edit = "Edit"
    public static let moveToTrash = "Move to Trash"
    public static let insertTemplate = "Insert Template"
    public static let newNoteFromTemplate = "New Note from Template"
    public static let insert = "Insert"
    public static let createNote = "Create Note"
    public static let noTemplates = "No templates yet"
    public static let templatesLine =
        "A template is a note you start other notes from. Templates stay out of Notes and search."

    // Attachments (D12)
    public static let attachmentType = "Halo keeps images and PDFs in notes. This file wasn't added."
    public static let attachmentTooLarge = "That file is over 100 MB, so Halo didn't add it."
    public static let dismiss = "Dismiss"
}
