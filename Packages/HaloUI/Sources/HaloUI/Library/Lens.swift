import Foundation

/// The window's one Lens (design.md D5, report 15 "Reading a day"): a range, tags and the query. Its range and
/// tags filter Timeline, List, Calendar and search results in every section the same way. Kinds stay per section
/// (`KindSelection`).
public struct Lens: Equatable, Sendable {
    /// nil is All time. The end is exclusive.
    public var range: DateInterval?
    /// Tag paths; a note matches a path when it has that tag or a descendant. Every path must match.
    public var tagPaths: Set<String>
    /// The toolbar search field's text.
    public var query: String

    public init(range: DateInterval? = nil, tagPaths: Set<String> = [], query: String = "") {
        self.range = range
        self.tagPaths = tagPaths
        self.query = query
    }

    public static let allTime = Lens()

    /// The Lens bar shows Clear only when the Lens is not All time with no tags.
    public var showsClear: Bool { range != nil || !tagPaths.isEmpty }

    /// Whether the range and tags admit `item`. `tagPaths` maps tag ids to paths.
    public func admits(_ item: LibraryItem, tagPaths paths: [String: String]) -> Bool {
        if let range, !(range.start <= item.createdAt && item.createdAt < range.end) { return false }
        guard !tagPaths.isEmpty else { return true }
        guard item.kind == .note else { return false }
        let itemPaths = item.tagIDs.compactMap { paths[$0] }.map(Self.key)
        return tagPaths.allSatisfy { wanted in
            let wanted = Self.key(wanted)
            return itemPaths.contains { $0 == wanted || $0.hasPrefix(wanted + "/") }
        }
    }

    /// Tags compare without regard to case (D11).
    static func key(_ path: String) -> String { path.folding(options: [.caseInsensitive], locale: nil) }
}

/// The range menu (D5).
public enum LensRangeOption: CaseIterable, Hashable, Sendable {
    case allTime, today, thisWeek, thisMonth, custom

    public var title: String {
        switch self {
        case .allTime: "All time"
        case .today: "Today"
        case .thisWeek: "This week"
        case .thisMonth: "This month"
        case .custom: "Custom…"
        }
    }

    /// The preset's interval at `now`; nil for All time and Custom, which have none of their own.
    public func interval(now: Date, calendar: Calendar) -> DateInterval? {
        switch self {
        case .allTime, .custom: nil
        case .today: calendar.dateInterval(of: .day, for: now)
        case .thisWeek: calendar.dateInterval(of: .weekOfYear, for: now)
        case .thisMonth: calendar.dateInterval(of: .month, for: now)
        }
    }

    /// The option a range shows as selected in the menu.
    public static func option(for range: DateInterval?, now: Date, calendar: Calendar) -> LensRangeOption {
        guard let range else { return .allTime }
        return [.today, .thisWeek, .thisMonth].first { $0.interval(now: now, calendar: calendar) == range } ?? .custom
    }
}

/// The Custom… popover's two days (D5). Apply is disabled while `error` is set.
public struct CustomRange: Equatable, Sendable {
    public static let endBeforeStart = "The end date is before the start date."

    public var from: Date
    public var to: Date

    public init(from: Date, to: Date) {
        self.from = from
        self.to = to
    }

    public func error(calendar: Calendar) -> String? {
        calendar.startOfDay(for: to) < calendar.startOfDay(for: from) ? Self.endBeforeStart : nil
    }

    public func canApply(calendar: Calendar) -> Bool { error(calendar: calendar) == nil }

    /// From the start of `from`'s day to the start of the day after `to`, or nil while invalid.
    public func interval(calendar: Calendar) -> DateInterval? {
        guard canApply(calendar: calendar) else { return nil }
        let start = calendar.startOfDay(for: from)
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to)) else { return nil }
        return DateInterval(start: start, end: end)
    }
}

/// One entry of Home's kinds menu.
public enum KindOption: Hashable, Sendable {
    case all
    case kind(ItemKind)

    public var title: String {
        switch self {
        case .all: "All kinds"
        case .kind(let kind): kind.section.title
        }
    }
}

/// Kinds per section (D5). Only Home has a choice, offered when two or more kinds are visible; its default is
/// All kinds. Other sections list their one kind.
public struct KindSelection: Equatable, Sendable {
    private var chosen: [LibrarySection: Set<ItemKind>] = [:]

    public init() {}

    /// The kinds `section` lists now: the stored choice narrowed to the section's visible kinds, or all of them.
    public func kinds(in section: LibrarySection, registry: LibrarySectionRegistry) -> Set<ItemKind> {
        let available = registry.kinds(in: section)
        guard let stored = chosen[section] else { return available }
        let kept = stored.intersection(available)
        return kept.isEmpty ? available : kept
    }

    /// The option the menu shows as selected.
    public func option(in section: LibrarySection, registry: LibrarySectionRegistry) -> KindOption {
        let kinds = kinds(in: section, registry: registry)
        if kinds == registry.kinds(in: section) { return .all }
        return kinds.count == 1 ? .kind(kinds.first!) : .all
    }

    public mutating func choose(_ option: KindOption, in section: LibrarySection) {
        switch option {
        case .all: chosen[section] = nil
        case .kind(let kind): chosen[section] = [kind]
        }
    }

    /// The menu: All kinds, then each visible kind in sidebar order. Empty when the menu is not shown (D2).
    public static func options(registry: LibrarySectionRegistry) -> [KindOption] {
        guard registry.showsKindsMenu else { return [] }
        return [.all] + registry.kinds(in: .home).sorted().map(KindOption.kind)
    }
}
