import Foundation
import HaloCore

/// One Trash row: the title, kind, "Trashed <date>" and when Halo erases the item. The erase instant is
/// the store's (trashed plus 30 days); this only words it. The date is a timestamp in Martian Mono; the words around
/// it are SF Pro.
public struct TrashRowState: Equatable, Sendable, Identifiable {
    public let itemID: String
    public let target: LibraryTrashTarget
    public var kind: ItemKind? { target.itemKind }
    public var id: String { target.rowID(itemID) }
    public var deleteAlert: LibraryAlert {
        if let kind { return .deleteNow(id: itemID, kind: kind) }
        return .deleteGraphIdentityNow(rowID: id)
    }
    public let title: String
    /// The trash date alone ("12/03/2026").
    public let trashedDate: String
    public let erasedText: String

    public init(
        id: String, title: String, trashedAt: Date, eraseAt: Date, now: Date, calendar: Calendar,
        kind: ItemKind = .note
    ) {
        self.init(
            id: id, title: title, trashedAt: trashedAt, eraseAt: eraseAt, now: now,
            calendar: calendar, target: .item(kind))
    }

    public init(
        id: String, title: String, trashedAt: Date, eraseAt: Date, now: Date, calendar: Calendar,
        target: LibraryTrashTarget
    ) {
        itemID = id
        self.target = target
        self.title = title.isEmpty && target.itemKind == .dictation ? DictationsCopy.audioOnly : title
        trashedDate = LibraryFormat.numericDate(trashedAt, calendar: calendar)
        let remaining = eraseAt.timeIntervalSince(now)
        if remaining < 24 * 3600 {
            erasedText = "Erased today"
        } else {
            let days = Int((remaining / (24 * 3600)).rounded(.up))
            erasedText = "Erased in \(days) days"
        }
    }

    /// "Trashed 12/03/2026".
    public var trashedText: String { "Trashed " + trashedDate }

    public var accessibilityLabel: String {
        "\(title), \(target.title), \(trashedText), \(erasedText)"
    }
}

/// One search hit as the window receives it (mirrors `HaloData.SearchHit`). The excerpt marks matches with
/// U+E000 and U+E001.
public struct SearchHitValue: Equatable, Sendable {
    public let id: String
    public let kind: ItemKind
    public let title: String
    public let createdAt: Date
    public let excerpt: String?
    public let versionID: String?

    public init(id: String, kind: ItemKind, title: String, createdAt: Date, excerpt: String?, versionID: String? = nil)
    {
        self.id = id
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.excerpt = excerpt
        self.versionID = versionID
    }
}

/// The hits of one kind and how many matched in all (mirrors `HaloData.SearchGroup`).
public struct SearchGroupValue: Equatable, Sendable {
    public let kind: ItemKind
    public let hits: [SearchHitValue]
    public let total: Int

    public init(kind: ItemKind, hits: [SearchHitValue], total: Int) {
        self.kind = kind
        self.hits = hits
        self.total = total
    }
}

/// A piece of an excerpt; matched runs are drawn semibold ink, never gold (D9).
public struct ExcerptRun: Equatable, Sendable {
    public let text: String
    public let isMatch: Bool
}

/// Excerpt markers from `snippet()`.
public enum Excerpt {
    public static let matchStart: Character = "\u{E000}"
    public static let matchEnd: Character = "\u{E001}"

    /// Splits an excerpt on the markers. An unclosed match runs to the end.
    public static func runs(_ excerpt: String) -> [ExcerptRun] {
        var runs: [ExcerptRun] = []
        var text = ""
        var inMatch = false
        func flush() {
            if !text.isEmpty { runs.append(ExcerptRun(text: text, isMatch: inMatch)) }
            text = ""
        }
        for character in excerpt {
            if character == matchStart || character == matchEnd {
                flush()
                inMatch = character == matchStart
            } else {
                text.append(character)
            }
        }
        flush()
        return runs
    }

    /// The excerpt as a row draws it, on at most two lines of about `line` characters. `snippet()` centers the match,
    /// which a narrow window would cut off, so the words before it are cut when the whole does not fit.
    static func drawn(_ runs: [ExcerptRun], line: Int) -> [ExcerptRun] {
        var runs = runs.map { run in
            ExcerptRun(text: String(run.text.map { $0.isNewline ? " " : $0 }), isMatch: run.isMatch)
        }
        let rest = runs.dropFirst().reduce(0) { $0 + $1.text.count }
        let room = max(line * 2 / 3, line * 2 - rest)
        if let lead = runs.first, !lead.isMatch, runs.count > 1, lead.text.count > room {
            let end = lead.text.suffix(room)
            let words = end.firstIndex(of: " ").map { end[$0...].drop(while: { $0 == " " }) } ?? end
            runs[0] = ExcerptRun(text: "\u{2026}" + words, isMatch: false)
        }
        return runs
    }
}

/// One result row: title, time and the excerpt (nil for a filters-only query, which has none).
public struct SearchResultRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let itemID: String
    public let kind: ItemKind
    public let title: String
    public let createdAt: Date
    public let time: String
    public let excerpt: [ExcerptRun]?
    public let versionID: String?
    public let accessibilityLabel: String
}

/// The results of one kind, best match first, with "showing 200 of 1,204" when the total is over the limit.
public struct SearchResultGroup: Equatable, Sendable, Identifiable {
    /// The grouped results' order, named on the group's header.
    public static let orderTitle = "Best matches"
    /// The heading over items found by meaning, not by the words typed (add-context-retrieval D11).
    public static let similarTitle = "Similar in meaning"

    public let kind: ItemKind
    public let title: String
    public let rows: [SearchResultRow]
    public let cappedText: String?

    public var id: ItemKind { kind }
}

/// The no-result sentence and at most one action (D9).
public struct SearchNoResult: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Clears the Lens range.
        case searchAllTime
        /// Searches Home's wider scope.
        case searchEverything

        public var title: String {
            switch self {
            case .searchAllTime: "Search All Time"
            case .searchEverything: "Search Everything"
            }
        }
    }

    public let sentence: String
    public let action: Action?
}

/// What the results view draws for one query (D9): groups by kind, the problem lines, or the no-result state.
public struct SearchResultsState: Equatable, Sendable {
    public let query: String
    public let groups: [SearchResultGroup]
    public let problems: [String]
    public let noResult: SearchNoResult?
    /// Every match the query found, capped groups counted in full ("1,204").
    public let total: Int
    /// Items that mean something close to the query in other words, in one list for every kind.
    public private(set) var similar: [SearchResultRow] = []

    /// `kinds` is the scope the query ran over; `range` is its Lens range, with the chosen preset if any.
    public init(
        query: String, groups: [SearchGroupValue], problems: [String], section: LibrarySection,
        registry: LibrarySectionRegistry, kinds: Set<ItemKind>, range: DateInterval?, calendar: Calendar, now: Date,
        rangePreset: DateRangePreset? = nil
    ) {
        self.query = query
        self.problems = problems
        total = groups.reduce(0) { $0 + $1.total }
        let locale = calendar.locale ?? .current
        self.groups = groups.filter { !$0.hits.isEmpty }.sorted { $0.kind < $1.kind }
            .map { group in
                let rows = group.hits.map { Self.row($0, calendar: calendar) }
                let capped =
                    group.total > group.hits.count
                    ? "showing \(group.hits.count.formatted(.number.locale(locale))) of "
                        + group.total.formatted(.number.locale(locale))
                    : nil
                return SearchResultGroup(
                    kind: group.kind, title: group.kind.section.title, rows: rows, cappedText: capped)
            }
        guard self.groups.isEmpty else {
            noResult = nil
            return
        }
        let scope = kinds.sorted().map(\.plural).formatted(.list(type: .or).locale(locale))
        var sentence = "No matches for '\(query)' in \(scope)"
        let action: SearchNoResult.Action?
        if let range {
            let phrase = LibraryFormat.relativeRangePhrase(range, calendar: calendar, now: now, preset: rangePreset)
            sentence += " " + phrase
            action = .searchAllTime
        } else if section != .home && registry.widerScopeAddsKinds(from: section) {
            action = .searchEverything
        } else {
            action = nil
        }
        noResult = SearchNoResult(sentence: sentence + ".", action: action)
    }

    private static func row(_ hit: SearchHitValue, calendar: Calendar) -> SearchResultRow {
        let time = LibraryFormat.time(hit.createdAt, calendar: calendar)
        return SearchResultRow(
            id: "\(hit.kind.rawValue):\(hit.id)", itemID: hit.id, kind: hit.kind, title: hit.title,
            createdAt: hit.createdAt, time: time, excerpt: hit.excerpt.map(Excerpt.runs),
            versionID: hit.versionID,
            accessibilityLabel: LibraryViewState.rowLabel(time: time, title: hit.title, kind: hit.kind))
    }

    /// Adds items close in meaning, best first, without the ones the words already found.
    public mutating func addSimilar(_ hits: [SearchHitValue], calendar: Calendar) {
        let found = Set(groups.flatMap { $0.rows.map(\.id) })
        similar = hits.map { Self.row($0, calendar: calendar) }.filter { !found.contains($0.id) }
    }

    /// The hits in Timeline's day buckets, newest first; each row's second line is its excerpt (D5).
    public func days(calendar: Calendar, now: Date) -> [SearchResultDay] {
        let rows = groups.flatMap(\.rows).sorted { lhs, rhs in
            lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id > rhs.id
        }
        var days: [SearchResultDay] = []
        for row in rows {
            let day = calendar.startOfDay(for: row.createdAt)
            if days.last?.id == day {
                days[days.count - 1].rows.append(row)
            } else {
                days.append(
                    SearchResultDay(
                        id: day, header: LibraryFormat.dayHeader(day, calendar: calendar, now: now),
                        date: LibraryFormat.headerDate(day, calendar: calendar, now: now), rows: [row]))
            }
        }
        return days
    }
}

/// One day of search hits in Timeline.
public struct SearchResultDay: Equatable, Sendable, Identifiable {
    public let id: Date
    public let header: String
    public let date: String
    public internal(set) var rows: [SearchResultRow]
}

/// Whether the library has answered (D20).
public enum LibraryLoadState: Equatable, Sendable {
    case loading
    case ready
    case unavailable

    /// Nothing is drawn for the first 300 ms of a load; skeleton rows after that, never a spinner.
    public static let skeletonDelay: TimeInterval = 0.3

    public func showsSkeleton(elapsed: TimeInterval) -> Bool {
        self == .loading && elapsed >= Self.skeletonDelay
    }
}

/// An empty or error state in the Touchstone form: an Archivo 24 headline, one sentence, at most one action.
public struct EmptyStateCopy: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Opens Settings on the Dictation tab, where the key is chosen and tested.
        case dictationSettings
        /// Opens the store again and reloads.
        case tryAgain
        /// Creates "Untitled" and opens it with its title selected (add-notes-editor D18).
        case newNote
        /// Starts a meeting, as Option-Cmd-R does (add-meeting-capture D16).
        case recordMeeting

        public var title: String {
            switch self {
            case .dictationSettings: "Dictation Settings…"
            case .tryAgain: "Try Again"
            case .newNote: "New Note"
            case .recordMeeting: "Record Now"
            }
        }
    }

    public let title: String
    public let sentence: String
    public let action: Action?

    static let voiceOverDictationInstruction =
        "VoiceOver uses Control and Option. Choose another key in Dictation Settings."

    /// A section with no items at all. A nil key means the selected chord is reserved by VoiceOver.
    public static func section(_ section: LibrarySection, registry: LibrarySectionRegistry, keyName: String?)
        -> EmptyStateCopy
    {
        let dictationAction: Action? = registry.visibleKinds.contains(.dictation) ? .dictationSettings : nil
        switch section {
        case .dictations:
            return dictations(keyName: keyName)
        case .meetings:
            return EmptyStateCopy(
                title: "Your next call lands here",
                sentence: "Halo notices when Zoom, Meet or Teams starts using the mic and asks before it records.",
                action: .recordMeeting)
        case .notes:
            return EmptyStateCopy(
                title: "No notes yet", sentence: "Notes you write stay on this Mac, encrypted, with their history.",
                action: .newNote)
        case .trash:
            let kinds = [ItemKind.note, .meeting, .chat, .dictation, .heard].filter(registry.visibleKinds.contains)
            let names = kinds.isEmpty ? "Notes" : list(kinds.map(\.plural))
            return EmptyStateCopy(
                title: "Trash is empty",
                sentence: names.prefix(1).uppercased() + names.dropFirst()
                    + " you delete stay here for 30 days, then Halo erases them.",
                action: nil)
        default:
            // With only dictations, Home is where a new user lands: say how to dictate, as Dictations does.
            if registry.kinds(in: .home) == [.dictation] { return dictations(keyName: keyName) }
            let kinds = registry.kinds(in: .home).sorted()
            let verb = kinds == [.meeting] ? "record" : kinds.contains(.meeting) ? "make or record" : "make"
            let names = list(kinds.map(\.plural))
            return EmptyStateCopy(
                title: "Nothing here yet",
                sentence: names.prefix(1).uppercased() + names.dropFirst() + " you \(verb) on this Mac appear here.",
                action: dictationAction)
        }
    }

    /// No dictations: how to make one, with the key that starts it.
    static func dictations(keyName: String?) -> EmptyStateCopy {
        let sentence = keyName.map { "Hold \($0) in any app and speak." } ?? voiceOverDictationInstruction
        return EmptyStateCopy(title: "No dictations yet", sentence: sentence, action: .dictationSettings)
    }

    /// A folder with no notes.
    public static func folder(named name: String) -> EmptyStateCopy {
        EmptyStateCopy(title: "This folder is empty", sentence: "Notes you move to \(name) appear here.", action: nil)
    }

    /// A tag with no notes.
    public static func tag(_ path: String) -> EmptyStateCopy {
        EmptyStateCopy(title: "Nothing tagged #\(path)", sentence: "Notes you tag #\(path) appear here.", action: nil)
    }

    /// The library could not be opened or read (D20). Named from the visible kinds. `outOfSpace` says the Mac's disk
    /// is nearly full, the likely cause, and what to do (QA RES-3).
    public static func unavailable(registry: LibrarySectionRegistry, outOfSpace: Bool = false) -> EmptyStateCopy {
        let kinds = registry.visibleKinds.sorted().map(\.plural)
        let names = kinds.isEmpty ? "notes" : list(kinds)
        let kept = "Your \(names) are still on this Mac."
        guard outOfSpace else { return EmptyStateCopy(title: unavailableTitle, sentence: kept, action: .tryAgain) }
        return EmptyStateCopy(title: outOfSpaceTitle, sentence: "\(kept) \(outOfSpaceAdvice)", action: .tryAgain)
    }

    /// The library could not be opened.
    public static let unavailableTitle = "Couldn't open your library"
    /// The library could not be opened and the Mac's disk is nearly full.
    public static let outOfSpaceTitle = "Your Mac is out of space"
    public static let outOfSpaceAdvice = "Free up some space, then try again."

    /// "a", "a and b", "a, b and c".
    static func list(_ words: [String]) -> String {
        guard words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " and " + words.last!
    }
}

/// What a collection's column draws, from the load state and the collection's content (D20). The library-empty
/// copy appears only after a load that succeeded with no items.
public enum LibraryBody: Equatable, Sendable {
    /// The first 300 ms of a load: nothing.
    case blank
    case skeleton
    case unavailable(EmptyStateCopy)
    case empty(EmptyStateCopy)
    case filteredEmpty(FilteredEmpty)
    case items

    public static func resolve(
        load: LibraryLoadState, elapsed: TimeInterval, content: CollectionContent, empty: EmptyStateCopy,
        registry: LibrarySectionRegistry, outOfSpace: Bool = false
    ) -> LibraryBody {
        switch load {
        case .loading: return load.showsSkeleton(elapsed: elapsed) ? .skeleton : .blank
        case .unavailable: return .unavailable(.unavailable(registry: registry, outOfSpace: outOfSpace))
        case .ready:
            switch content {
            case .items: return .items
            case .libraryEmpty: return .empty(empty)
            case .filteredEmpty(let filtered): return .filteredEmpty(filtered)
            }
        }
    }
}

extension CalendarDay {
    /// "Friday 4 December, 3 dictations" (D21); several kinds are listed in sidebar order.
    public func accessibilityLabel(calendar: Calendar) -> String {
        let counts = kindCounts.keys.sorted().map { $0.count(kindCounts[$0]!) }
        let items = counts.isEmpty ? "nothing" : counts.joined(separator: ", ")
        return LibraryFormat.dayLabel(date, calendar: calendar) + ", " + items
    }

    /// "2 more on Friday 4 December", or nil when every item is listed.
    public func overflowLabel(calendar: Calendar) -> String? {
        overflow > 0 ? "\(overflow) more on \(LibraryFormat.dayLabel(date, calendar: calendar))" : nil
    }
}
