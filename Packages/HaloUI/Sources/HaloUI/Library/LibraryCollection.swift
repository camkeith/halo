import Foundation

/// One Timeline row (design.md D5): the start time for the gutter, the title (a dictation's preview), the second
/// line (the kind when the section shows more than one, a note's folder, a dictation's app), and on the right the
/// length over the state (a dictation's marker, or its fineness when no marker applies), built by the same rules as
/// the Dictations list's rows (`DictationLedger`).
public struct TimelineRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let itemID: String
    public let hasCopyText: Bool
    public let kind: ItemKind
    public let createdAt: Date
    public let time: String
    public let title: String
    /// The second line: the kind, a note's folder, a dictation's app. Empty when there is nothing to say.
    public let caption: String
    /// The trailing column: a dictation's length ("0:12") over its marker or fineness, a meeting's over its phase.
    public let ledger: DictationLedger
    /// "3:42 PM, Send the pricing deck, dictation" (D21).
    public let accessibilityLabel: String

    /// A meeting waits for its final transcript: the Writing motion in the row's trailing slot.
    public var isWriting: Bool { ledger.phase == .writing }
    /// A meeting records now: the row shows the solid gold dot and the ledger the now line.
    public var isRecording: Bool { ledger.phase == .recording }

    /// Every fact in words ("Mail · 0:12 · Recovered"); empty when there is nothing to say.
    public var detail: String {
        ([caption] + ledger.words).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One List row (design.md D6). Folder and Tags are drawn only with Notes.
public struct ListRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let itemID: String
    public let hasCopyText: Bool
    public let kind: ItemKind
    public let title: String
    public let kindTitle: String
    public let createdAt: Date
    public let created: String
    public let folder: String
    public let tags: String
    /// A dictation's app, length and marker or fineness ("Mail · 0:12 · Recovered"); empty for other kinds.
    public let details: String
    /// `details` with the fineness as its number alone ("Notes · 0:07 · 96%"), for a column too narrow for its words.
    public let shortDetails: String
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
            let ledger = Self.dictationLedger(item, showFineness: showFineness)
            let facts = Self.dictationFacts(item, showFineness: showFineness)
            let shortFacts = facts.map { $0 == ledger.fineness ? String($0.prefix { $0 != " " }) : $0 }
            return ListRow(
                id: "\(item.kind.rawValue):\(item.id)", itemID: item.id, hasCopyText: item.hasCopyText, kind: item.kind,
                title: item.displayTitle,
                kindTitle: item.kind.title, createdAt: item.createdAt,
                created: LibraryFormat.numericDate(item.createdAt, calendar: calendar) + " " + time,
                folder: item.folderID.flatMap { folders[$0] } ?? "",
                tags: item.tagIDs.compactMap { paths[$0] }.sorted().map { "#" + $0 }.joined(separator: " "),
                details: facts.joined(separator: " · "), shortDetails: shortFacts.joined(separator: " · "),
                accessibilityLabel: Self.itemLabel(
                    item, Self.rowLabel(time: time, title: item.displayTitle, kind: item.kind), ledger: ledger))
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
        let names = kinds.intersection(registry.kinds(in: section)).sorted().map(\.plural)
            .formatted(.list(type: .or).locale(calendar.locale ?? .current))
        return .filteredEmpty(
            FilteredEmpty(
                title: "Nothing of this kind", sentence: "There are no \(names) yet.", action: .showAllKinds))
    }

    /// "3:42 PM, Send the pricing deck, dictation" (D21).
    public static func rowLabel(time: String, title: String, kind: ItemKind) -> String {
        "\(time), \(title), \(kind.singular)"
    }

    func timelineRow(_ item: LibraryItem, showsKind: Bool, calendar: Calendar) -> TimelineRow {
        let time = LibraryFormat.time(item.createdAt, calendar: calendar)
        var parts = showsKind ? [item.kind.title] : []
        if let folder = item.folderID.flatMap({ folderNames[$0] }) { parts.append(folder) }
        if let source = Self.source(item) { parts.append(source) }
        let ledger = Self.dictationLedger(item, showFineness: showFineness)
        let label = Self.rowLabel(time: time, title: item.displayTitle, kind: item.kind)
        return TimelineRow(
            id: "\(item.kind.rawValue):\(item.id)", itemID: item.id, hasCopyText: item.hasCopyText, kind: item.kind,
            createdAt: item.createdAt,
            time: time, title: item.displayTitle, caption: parts.joined(separator: " · "), ledger: ledger,
            accessibilityLabel: Self.itemLabel(item, label, ledger: ledger))
    }

    /// The row's VoiceOver label, the same in the List and on the Timeline rail: a meeting adds its source, length and
    /// state ("Design review, meeting, Zoom, 42:10").
    static func itemLabel(_ item: LibraryItem, _ label: String, ledger: DictationLedger) -> String {
        guard item.kind == .meeting else { return label }
        return ([label] + [source(item)].compactMap { $0 } + ledger.words).joined(separator: ", ")
    }

    /// The second line's source: a dictation's app; a meeting's call app, or In person.
    static func source(_ item: LibraryItem) -> String? {
        switch item.kind {
        case .dictation:
            return item.appName.flatMap { $0.isEmpty ? nil : $0 }
        case .meeting:
            if item.inPerson { return "In person" }
            return item.appName.flatMap { $0.isEmpty ? nil : $0 }
        case .note, .chat, .word, .spelling, .suggestion, .snippet:
            return nil
        }
    }

    /// A dictation's app, then its length and its marker or fineness, worded as the Dictations list words them
    /// (add-dictation-history D10); a meeting's source, duration and phase.
    static func dictationFacts(_ item: LibraryItem, showFineness: Bool) -> [String] {
        guard item.kind == .dictation || item.kind == .meeting else { return [] }
        return [source(item)].compactMap { $0 } + dictationLedger(item, showFineness: showFineness).words
    }

    /// A dictation's or a meeting's trailing column; empty for notes and chats.
    static func dictationLedger(_ item: LibraryItem, showFineness: Bool) -> DictationLedger {
        switch item.kind {
        case .dictation:
            DictationLedger(
                milliseconds: item.audioMilliseconds, status: item.status, outcome: item.outcome,
                recovered: item.recovered, fineness: item.fineness, showFineness: showFineness)
        case .meeting:
            DictationLedger(meetingMilliseconds: item.audioMilliseconds, phase: item.meetingPhase)
        case .note, .chat, .word, .spelling, .suggestion, .snippet:
            DictationLedger()
        }
    }

    private var tagPaths: [String: String] {
        Dictionary(snapshot.tags.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
    }

    private var folderNames: [String: String] {
        Dictionary(snapshot.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}
