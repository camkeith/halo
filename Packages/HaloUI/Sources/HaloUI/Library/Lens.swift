import Foundation
import HaloCore

/// The window's one Lens (design.md D5, report 15 "Reading a day"): a range, tags and the query. Its range and
/// tags filter Timeline, List, Calendar and search results in every section the same way. Kinds stay per section
/// (`KindSelection`).
public struct Lens: Equatable, Sendable {
    /// A fixed range with an exclusive end. Writing it replaces any relative preset.
    public var range: DateInterval? {
        didSet { rangePreset = nil }
    }
    /// Resolved by the library window against its current day.
    public var rangePreset: DateRangePreset?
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

    /// Commit an exact fixed interval, preserving tags and query. An invalid edit preserves the existing preset.
    mutating func commitFixedRange(_ interval: DateInterval?) {
        guard let interval = Self.validFixedRange(interval) else { return }
        range = interval
    }

    static func validFixedRange(_ interval: DateInterval?) -> DateInterval? {
        guard let interval, interval.start < interval.end else { return nil }
        return interval
    }

    enum RangeEdge { case start, end }

    mutating func stepEdge(_ edge: RangeEdge, by days: Int, calendar: Calendar) {
        guard let range, days != 0 else { return }
        let date = edge == .start ? range.start : range.end
        guard let moved = Self.shiftedDay(date, by: days, calendar: calendar) else { return }
        let start = edge == .start ? moved : range.start
        let end = edge == .end ? moved : range.end
        guard start < end else { return }
        self.range = DateInterval(start: start, end: end)
    }

    mutating func shiftWindow(by days: Int, calendar: Calendar) {
        guard let range, days != 0,
            let start = Self.shiftedDay(range.start, by: days, calendar: calendar),
            let end = Self.shiftedDay(range.end, by: days, calendar: calendar), start < end
        else { return }
        self.range = DateInterval(start: start, end: end)
    }

    private static func shiftedDay(_ date: Date, by days: Int, calendar: Calendar) -> Date? {
        let gregorian = Calendar.gregorian(matching: calendar)
        return gregorian.date(byAdding: .day, value: days, to: gregorian.startOfDay(for: date))
            .map { gregorian.startOfDay(for: $0) }
    }

    /// The Lens bar shows Clear only when the Lens is not All time with no tags.
    public var showsClear: Bool { range != nil || rangePreset != nil || !tagPaths.isEmpty }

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
    case allTime, today, thisWeek, last7Days, thisMonth, last30Days, custom

    public var title: String {
        switch self {
        case .allTime: "All time"
        case .custom: "Custom…"
        case .today: DateRangePreset.today.title
        case .thisWeek: DateRangePreset.thisWeek.title
        case .last7Days: DateRangePreset.last7Days.title
        case .thisMonth: DateRangePreset.thisMonth.title
        case .last30Days: DateRangePreset.last30Days.title
        }
    }

    public var preset: DateRangePreset? {
        switch self {
        case .allTime, .custom: nil
        case .today: .today
        case .thisWeek: .thisWeek
        case .last7Days: .last7Days
        case .thisMonth: .thisMonth
        case .last30Days: .last30Days
        }
    }

    /// The preset's interval at `now`; nil for All time and Custom, which have none of their own.
    public func interval(now: Date, calendar: Calendar) -> DateInterval? {
        preset?.interval(now: now, calendar: calendar)
    }

    /// The menu names the stored preset first, even when multiple presets describe the same days.
    public static func option(for lens: Lens, now: Date, calendar: Calendar) -> LensRangeOption {
        if let preset = lens.rangePreset, let option = allCases.first(where: { $0.preset == preset }) {
            return option
        }
        return option(for: lens.range, now: now, calendar: calendar)
    }

    public static func option(for range: DateInterval?, now: Date, calendar: Calendar) -> LensRangeOption {
        guard let range else { return .allTime }
        return allCases.first { $0.interval(now: now, calendar: calendar) == range } ?? .custom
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
