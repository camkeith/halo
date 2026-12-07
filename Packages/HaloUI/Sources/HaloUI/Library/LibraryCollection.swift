import Foundation

/// One Timeline row (design.md D5): the start time for the gutter, the title (a dictation's preview), and the
/// second line: the kind when the section shows more than one, then the item's facts (a dictation's app, length and
/// marker as the Dictations list shows them, a note's folder). Empty when there is nothing to say.
public struct TimelineRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let itemID: String
    public let kind: ItemKind
    public let createdAt: Date
    public let time: String
    public let title: String
    /// The second line before any marker: the kind, a note's folder, a dictation's app and length.
    public let facts: String
    /// A dictation's marker, drawn with its status glyph as the Dictations list draws it.
    public let marker: DictationMarker?
    /// "3:42 PM, Send the pricing deck, dictation" (D21).
    public let accessibilityLabel: String

    /// The whole second line in words ("Mail · 0:12 · Recovered"); empty when there is nothing to say.
    public var detail: String {
        ([facts] + [marker?.title].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One day of the Timeline: "Today", "Yesterday" or the weekday, and the numeric date in Martian Mono.
public struct TimelineDay: Equatable, Sendable, Identifiable {
    /// The local start of the day.
    public let id: Date
    public let header: String
    public let date: String
    public let rows: [TimelineRow]
}

/// One List row (design.md D6). Folder and Tags are drawn only with Notes.
public struct ListRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let itemID: String
    public let kind: ItemKind
    public let title: String
    public let kindTitle: String
    public let createdAt: Date
    public let created: String
    public let folder: String
    public let tags: String
    /// A dictation's app, length and marker ("Mail · 0:12 · Recovered"); empty for other kinds.
    public let details: String
    public let accessibilityLabel: String
}

/// The List's sort: Title or Created, either way. Newest first by default.
public struct ListSort: Equatable, Sendable {
    public enum Key: Sendable, Equatable { case title, created }

    public var key: Key
    public var ascending: Bool

    public init(key: Key = .created, ascending: Bool = false) {
        self.key = key
        self.ascending = ascending
    }
}

/// The state when the library has items but the Lens hides all of them (D5), distinct from the library-empty one.
public struct FilteredEmpty: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Clears the range.
        case showAllTime
        /// Clears the tags.
        case clearTags
        /// Sets Home's kinds back to All kinds.
        case showAllKinds
    }

    public let title: String
    public let sentence: String
    public let action: Action

    public var actionTitle: String {
        switch action {
        case .showAllTime: "Show All Time"
        case .clearTags: "Clear Tags"
        case .showAllKinds: "Show All Kinds"
        }
    }
}

/// What a collection draws, before any view mode: its rows, the library-empty state, or the filtered-empty state.
public enum CollectionContent: Equatable, Sendable {
    case items
    case libraryEmpty
    case filteredEmpty(FilteredEmpty)
}

extension LibraryViewState {
    /// The section's items of `kinds` (narrowed to the section's visible kinds) that the Lens range and tags admit.
    public func filtered(lens: Lens, kinds: Set<ItemKind>) -> [LibraryItem] {
        let wanted = kinds.intersection(registry.kinds(in: section))
        let paths = tagPaths
        return snapshot.items(of: wanted).filter { lens.admits($0, tagPaths: paths) }
    }

    /// Items grouped by local day, newest day first and newest first within a day (D5).
    public func timeline(lens: Lens, kinds: Set<ItemKind>, calendar: Calendar, now: Date = Date()) -> [TimelineDay] {
        let items = filtered(lens: lens, kinds: kinds).sorted(by: Self.newestFirst)
        let showsKind = kinds.intersection(registry.kinds(in: section)).count > 1
        var days: [TimelineDay] = []
        var current: (day: Date, rows: [TimelineRow])?
        func close() {
            guard let open = current else { return }
            days.append(
                TimelineDay(
                    id: open.day, header: LibraryFormat.dayHeader(open.day, calendar: calendar, now: now),
                    date: LibraryFormat.numericDate(open.day, calendar: calendar), rows: open.rows))
        }
        for item in items {
            let day = calendar.startOfDay(for: item.createdAt)
            if current?.day != day {
                close()
                current = (day, [])
            }
            current?.rows.append(timelineRow(item, showsKind: showsKind, calendar: calendar))
        }
        close()
        return days
    }

    /// The List's rows in `sort` order.
    public func list(lens: Lens, kinds: Set<ItemKind>, sort: ListSort, calendar: Calendar) -> [ListRow] {
        let items = filtered(lens: lens, kinds: kinds).sorted { lhs, rhs in
            switch sort.key {
            case .created:
                if lhs.createdAt != rhs.createdAt {
                    return sort.ascending ? lhs.createdAt < rhs.createdAt : lhs.createdAt > rhs.createdAt
                }
            case .title:
                let order = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                if order != .orderedSame { return sort.ascending == (order == .orderedAscending) }
            }
            return Self.newestFirst(lhs, rhs)
        }
        let folders = folderNames
        let paths = tagPaths
        return items.map { item in
            let time = LibraryFormat.time(item.createdAt, calendar: calendar)
            return ListRow(
                id: "\(item.kind.rawValue):\(item.id)", itemID: item.id, kind: item.kind, title: item.displayTitle,
                kindTitle: item.kind.title, createdAt: item.createdAt,
                created: LibraryFormat.numericDate(item.createdAt, calendar: calendar) + " " + time,
                folder: item.folderID.flatMap { folders[$0] } ?? "",
                tags: item.tagIDs.compactMap { paths[$0] }.sorted().map { "#" + $0 }.joined(separator: " "),
                details: Self.dictationFacts(item).joined(separator: " · "),
                accessibilityLabel: Self.rowLabel(time: time, title: item.displayTitle, kind: item.kind))
        }
    }

    /// Rows, library-empty (the section has no item at all) or filtered-empty (the Lens hides every item).
    public func content(lens: Lens, kinds: Set<ItemKind>, calendar: Calendar, now: Date = Date())
        -> CollectionContent
    {
        if items.isEmpty { return .libraryEmpty }
        if !filtered(lens: lens, kinds: kinds).isEmpty { return .items }
        if let range = lens.range {
            let phrase = LibraryFormat.rangePhrase(range, calendar: calendar, now: now)
            return .filteredEmpty(
                FilteredEmpty(title: "Nothing in this range", sentence: "Nothing \(phrase).", action: .showAllTime))
        }
        if !lens.tagPaths.isEmpty {
            let tags = lens.tagPaths.sorted().map { "#" + $0 }.joined(separator: " and ")
            return .filteredEmpty(
                FilteredEmpty(
                    title: "Nothing with these tags", sentence: "Nothing is tagged \(tags).", action: .clearTags))
        }
        // Only Home's kinds choice hides everything.
        let names = kinds.intersection(registry.kinds(in: section)).sorted().map(\.plural).joined(separator: " or ")
        return .filteredEmpty(
            FilteredEmpty(
                title: "Nothing of this kind", sentence: "There are no \(names) yet.", action: .showAllKinds))
    }

    /// "3:42 PM, Send the pricing deck, dictation" (D21).
    public static func rowLabel(time: String, title: String, kind: ItemKind) -> String {
        "\(time), \(title), \(kind.singular)"
    }

    private func timelineRow(_ item: LibraryItem, showsKind: Bool, calendar: Calendar) -> TimelineRow {
        let time = LibraryFormat.time(item.createdAt, calendar: calendar)
        var parts = showsKind ? [item.kind.title] : []
        if let folder = item.folderID.flatMap({ folderNames[$0] }) { parts.append(folder) }
        parts += Self.dictationFacts(item, withMarker: false)
        return TimelineRow(
            id: "\(item.kind.rawValue):\(item.id)", itemID: item.id, kind: item.kind, createdAt: item.createdAt,
            time: time, title: item.displayTitle, facts: parts.joined(separator: " · "),
            marker: Self.dictationMarker(item),
            accessibilityLabel: Self.rowLabel(time: time, title: item.displayTitle, kind: item.kind))
    }

    /// A dictation's app, length and marker, worded as the Dictations list words them (add-dictation-history D10).
    static func dictationFacts(_ item: LibraryItem, withMarker: Bool = true) -> [String] {
        guard item.kind == .dictation else { return [] }
        var facts: [String] = []
        if let app = item.appName, !app.isEmpty { facts.append(app) }
        if let milliseconds = item.audioMilliseconds { facts.append(DictationsViewState.duration(milliseconds)) }
        if withMarker, let marker = dictationMarker(item) { facts.append(marker.title) }
        return facts
    }

    static func dictationMarker(_ item: LibraryItem) -> DictationMarker? {
        guard item.kind == .dictation else { return nil }
        return DictationsViewState.marker(status: item.status, outcome: item.outcome, recovered: item.recovered)
    }

    private var tagPaths: [String: String] {
        Dictionary(snapshot.tags.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
    }

    private var folderNames: [String: String] {
        Dictionary(snapshot.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}
