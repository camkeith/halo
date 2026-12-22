import Foundation
import Synchronization

/// A row's mark on the rail (improve-timeline D5): the shape carries the kind, so color is never the only cue.
enum RailMark: Equatable, Sendable {
    /// A dictation: a filled circle (`timelineMark`).
    case dot
    /// A note: a filled square (`timelineMark`).
    case square
    /// A meeting: a hollow ring (`timelineRing`).
    case ring

    init(kind: ItemKind) {
        switch kind {
        case .dictation: self = .dot
        case .note: self = .square
        case .meeting: self = .ring
        // Chats live in Ask, never on the rail; the square is the written-words mark.
        // Dictionary and snippet rows are Trash only. A conversation gets its own mark with its place on Home.
        case .chat, .heard, .word, .spelling, .suggestion, .snippet: self = .square
        }
    }
}

/// What a row draws in the rail column (D6): its mark, and whether the rail runs from the row's top edge to the mark
/// and from the mark to the bottom edge.
struct RailCell: Equatable, Sendable {
    let mark: RailMark
    let linksAbove: Bool
    let linksBelow: Bool
}

/// One entry of the rail, top to bottom (D2): a day header, an item row, a gap marker, the now line, or the empty
/// runway after the last entry that lets the now line reach the center. Ids are stable across rebuilds.
struct RailEntry: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable {
        /// "Today", "Yesterday" or the weekday, and the short date ("Fri, Dec 4"); `dayStart` is the local start.
        case day(header: String, date: String, dayStart: Date)
        case row(TimelineRow, RailCell)
        /// More than two hours within a day (D10); `hours` is whole hours, rounded down.
        case gap(hours: Int)
        /// The now line at the window's clock (D4). Live state is read by the view, not stored here.
        case now(Date)
        case runway
    }

    static let nowID = "now"
    static let runwayID = "runway"

    let id: String
    let kind: Kind

    /// A gap marker's text ("3 hours later"); nil for other entries.
    var gapText: String? {
        guard case .gap(let hours) = kind else { return nil }
        return "\(hours) hours later"
    }
}

/// The library's Timeline as a chronological rail (improve-timeline D2, D3): one page of items, oldest at the top,
/// cut at whole days, with day headers, gap markers, the now line and the runway. A value: the window state stores
/// it and rebuilds it only when its inputs change.
public struct TimelineRail: Equatable, Sendable {
    /// Items per page (D3).
    public static let pageSize = 200
    /// More than this between two consecutive entries of one day draws a gap marker (D10).
    static let gapThreshold: TimeInterval = 7_200

    let entries: [RailEntry]
    /// The rows' ids in drawing order (oldest first), for Copy, Open and the context menu.
    public let rowIDs: [String]
    /// Whether items older than this page remain.
    public let hasOlder: Bool
    /// Whether the rail draws the now line.
    public let containsNow: Bool

    init(entries: [RailEntry] = [], hasOlder: Bool = false) {
        self.entries = entries
        self.hasOlder = hasOlder
        rowIDs = entries.compactMap { entry in
            if case .row = entry.kind { return entry.id }
            return nil
        }
        // The now line sits near the end, before the runway.
        containsNow = entries.lastIndex { $0.id == RailEntry.nowID } != nil
    }

    /// The day pinned at the top of the list (D7): the day of the topmost visible entry, or nil when that day's own
    /// header entry is visible (or nothing is).
    func pinnedDay(visible: Set<String>) -> (header: String, date: String)? {
        guard let top = entries.firstIndex(where: { visible.contains($0.id) }) else { return nil }
        for index in stride(from: top, through: 0, by: -1) {
            guard case .day(let header, let date, _) = entries[index].kind else { continue }
            return visible.contains(entries[index].id) ? nil : (header, date)
        }
        return nil
    }
}

/// Formatted Timeline rows per item (D3), so a clock tick or a page load formats only new or changed items, and the
/// second stage of K5: the filtered items oldest first with their day starts, kept while the snapshot, section,
/// Lens, kinds and calendar are unchanged, and the day headers' text, kept while today is the same day. It holds
/// derived values only, so two memos are always equal; the `Mutex`es keep the window state `Sendable`.
final class TimelineRowMemo: Equatable, Sendable {
    private struct Key: Hashable {
        let kind: ItemKind
        let id: String
    }

    private struct Entry {
        let item: LibraryItem
        let showsKind: Bool
        let folder: String?
        let row: TimelineRow
    }

    /// The rows, formatted with one calendar and fineness option.
    private struct Rows {
        var calendar: Calendar?
        var showFineness = false
        var entries: [Key: Entry] = [:]
    }

    /// The inputs of the filtered and sorted items, and the result.
    fileprivate struct Sorted {
        let snapshot: LibrarySnapshot
        let section: LibrarySection
        let registry: LibrarySectionRegistry
        let lens: Lens
        let kinds: Set<ItemKind>
        let calendar: Calendar
        let items: [LibraryItem]
        let days: [Date]
    }

    /// Day header text by day start, for one `today` and calendar.
    private struct Days {
        let today: Date
        let calendar: Calendar
        var labels: [Date: (header: String, date: String)]
    }

    private let rows = Mutex(Rows())
    private let sorted = Mutex<Sorted?>(nil)
    private let days = Mutex<Days?>(nil)

    init() {}

    static func == (lhs: TimelineRowMemo, rhs: TimelineRowMemo) -> Bool { true }

    /// How many rows are cached.
    var count: Int { rows.withLock { $0.entries.count } }

    /// Forgets every row when the calendar or the fineness option changed, since both shape every row. A build
    /// calls it once before its rows.
    fileprivate func prepareRows(calendar: Calendar, showFineness: Bool) {
        rows.withLock {
            guard $0.calendar != calendar || $0.showFineness != showFineness else { return }
            $0 = Rows(calendar: calendar, showFineness: showFineness)
        }
    }

    /// The cached row for `item` when the item, the kind label and its folder are unchanged, otherwise `make()`,
    /// cached.
    fileprivate func row(
        _ item: LibraryItem, showsKind: Bool, folder: String?, make: () -> TimelineRow
    ) -> TimelineRow {
        let key = Key(kind: item.kind, id: item.id)
        if let hit = rows.withLock({ $0.entries[key] }), hit.item == item, hit.showsKind == showsKind,
            hit.folder == folder
        {
            return hit.row
        }
        let row = make()
        rows.withLock { $0.entries[key] = Entry(item: item, showsKind: showsKind, folder: folder, row: row) }
        return row
    }

    /// The cached items and day starts when `state`, `lens`, `kinds` and `calendar` are unchanged, otherwise
    /// `make()`, cached. An unchanged snapshot compares by its arrays' storage, so a hit costs almost nothing.
    fileprivate func sorted(
        _ state: LibraryViewState, lens: Lens, kinds: Set<ItemKind>, calendar: Calendar,
        make: () -> (items: [LibraryItem], days: [Date])
    ) -> (items: [LibraryItem], days: [Date]) {
        if let hit = sorted.withLock({ $0 }), hit.snapshot == state.snapshot, hit.section == state.section,
            hit.registry == state.registry, hit.lens == lens, hit.kinds == kinds, hit.calendar == calendar
        {
            return (hit.items, hit.days)
        }
        let made = make()
        sorted.withLock {
            $0 = Sorted(
                snapshot: state.snapshot, section: state.section, registry: state.registry, lens: lens, kinds: kinds,
                calendar: calendar, items: made.items, days: made.days)
        }
        return made
    }

    /// The cached header and date for the day starting at `day`, while today's start and the calendar are
    /// unchanged (the header names today and yesterday, and the date drops the year in today's year).
    fileprivate func dayLabels(
        _ day: Date, today: Date, calendar: Calendar, make: () -> (header: String, date: String)
    ) -> (header: String, date: String) {
        if let hit = days.withLock({ $0?.today == today && $0?.calendar == calendar ? $0?.labels[day] : nil }) {
            return hit
        }
        let made = make()
        days.withLock {
            if $0?.today != today || $0?.calendar != calendar {
                $0 = Days(today: today, calendar: calendar, labels: [:])
            }
            $0?.labels[day] = made
        }
        return made
    }
}

extension LibraryViewState {
    /// The Timeline's rail (D2, D3, D6, D10): the filtered items oldest first, the newest `limit` of them extended
    /// back to whole days (a single day over `2 * pageSize` items is cut inside the day), with day headers, gap
    /// markers within a day, and, when the Lens range contains `now` and admits an item, the now line after the last
    /// item at or before now (with the Today header even when today has no item) and the runway as the last entry.
    /// Rows come from `memo` when their item is unchanged. The fineness option is the view state's.
    func rail(
        lens: Lens, kinds: Set<ItemKind>, calendar: Calendar, now: Date, limit: Int = TimelineRail.pageSize,
        memo: TimelineRowMemo = TimelineRowMemo()
    ) -> TimelineRail {
        let (items, itemDays) = memo.sorted(self, lens: lens, kinds: kinds, calendar: calendar) {
            var items = filtered(lens: lens, kinds: kinds)
            items.sort { Self.newestFirst($1, $0) }
            return (items, Self.dayStarts(items, calendar: calendar))
        }
        guard !items.isEmpty else { return TimelineRail() }

        var start = max(0, items.count - max(1, limit))
        if start > 0 {
            let day = itemDays[start]
            var dayStart = start
            while dayStart > 0, itemDays[dayStart - 1] == day { dayStart -= 1 }
            let dayCount = itemDays[dayStart...].prefix { $0 == day }.count
            if dayCount <= 2 * TimelineRail.pageSize { start = dayStart }
        }
        let page = items[start...]

        // The page's elements in time order: items, and the now line after the last item at or before now.
        // An item is its index in `items`.
        enum Element {
            case item(Int)
            case now
        }
        // Each element's local day start; the now line's is today's.
        var elements = page.indices.map { Element.item($0) }
        var days = Array(itemDays[start...])
        let today = calendar.startOfDay(for: now)
        let showsNow = lens.range.map { $0.start <= now && now < $0.end } ?? true
        if showsNow {
            let after = page.firstIndex { $0.createdAt > now }.map { $0 - start } ?? elements.count
            elements.insert(.now, at: after)
            days.insert(today, at: after)
        }
        func date(_ element: Element) -> Date {
            switch element {
            case .item(let index): items[index].createdAt
            case .now: now
            }
        }
        func id(_ element: Element) -> String {
            switch element {
            case .item(let index): "\(items[index].kind.rawValue):\(items[index].id)"
            case .now: RailEntry.nowID
            }
        }

        let showsKind = kinds.intersection(registry.kinds(in: section)).count > 1
        let folders = Dictionary(snapshot.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        memo.prepareRows(calendar: calendar, showFineness: showFineness)
        var entries: [RailEntry] = []
        for (index, element) in elements.enumerated() {
            let day = days[index]
            let sameDayBefore = index > 0 && days[index - 1] == day
            let sameDayAfter = index + 1 < elements.count && days[index + 1] == day
            if !sameDayBefore {
                let labels = memo.dayLabels(day, today: today, calendar: calendar) {
                    (
                        LibraryFormat.dayHeader(day, calendar: calendar, now: now),
                        LibraryFormat.headerDate(day, calendar: calendar, now: now)
                    )
                }
                entries.append(
                    RailEntry(
                        id: "day:\(Int(day.timeIntervalSince1970))",
                        kind: .day(header: labels.header, date: labels.date, dayStart: day)))
            } else {
                let elapsed = date(element).timeIntervalSince(date(elements[index - 1]))
                if elapsed > TimelineRail.gapThreshold {
                    entries.append(RailEntry(id: "gap:\(id(element))", kind: .gap(hours: Int(elapsed / 3_600))))
                }
            }
            switch element {
            case .item(let itemIndex):
                let item = items[itemIndex]
                var linksAbove = false
                if sameDayBefore, case .item = elements[index - 1] { linksAbove = true }
                let folder = item.folderID.flatMap { folders[$0] }
                let row = memo.row(item, showsKind: showsKind, folder: folder) {
                    timelineRow(item, showsKind: showsKind, calendar: calendar)
                }
                let cell = RailCell(mark: RailMark(kind: item.kind), linksAbove: linksAbove, linksBelow: sameDayAfter)
                entries.append(RailEntry(id: row.id, kind: .row(row, cell)))
            case .now:
                entries.append(RailEntry(id: RailEntry.nowID, kind: .now(now)))
            }
        }
        if showsNow { entries.append(RailEntry(id: RailEntry.runwayID, kind: .runway)) }
        return TimelineRail(entries: entries, hasOlder: start > 0)
    }

    /// Each item's local day start, for items oldest first: one calendar call per day, not per item.
    private static func dayStarts(_ items: [LibraryItem], calendar: Calendar) -> [Date] {
        var days: [Date] = []
        days.reserveCapacity(items.count)
        var day: DateInterval?
        for item in items {
            if let current = day, current.start <= item.createdAt, item.createdAt < current.end {
                days.append(current.start)
                continue
            }
            day = calendar.dateInterval(of: .day, for: item.createdAt)
            days.append(day?.start ?? calendar.startOfDay(for: item.createdAt))
        }
        return days
    }
}
