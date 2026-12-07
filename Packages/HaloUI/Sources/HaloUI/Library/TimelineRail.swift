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
        containsNow = entries.contains { $0.id == RailEntry.nowID }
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

/// Formatted Timeline rows per item (D3), so a clock tick or a page load formats only new or changed items. It holds
/// derived values only, so two memos are always equal; the `Mutex` keeps the window state `Sendable`.
final class TimelineRowMemo: Equatable, Sendable {
    private struct Entry {
        let item: LibraryItem
        let showsKind: Bool
        let folder: String?
        let calendar: Calendar
        let showFineness: Bool
        let row: TimelineRow
    }

    private let entries = Mutex<[String: Entry]>([:])

    init() {}

    static func == (lhs: TimelineRowMemo, rhs: TimelineRowMemo) -> Bool { true }

    /// How many rows are cached.
    var count: Int { entries.withLock { $0.count } }

    /// The cached row for `item` when everything that shapes it is unchanged, otherwise `make()`, cached.
    fileprivate func row(
        _ item: LibraryItem, showsKind: Bool, folder: String?, calendar: Calendar, showFineness: Bool,
        make: () -> TimelineRow
    ) -> TimelineRow {
        let key = "\(item.kind.rawValue):\(item.id)"
        if let hit = entries.withLock({ $0[key] }), hit.item == item, hit.showsKind == showsKind,
            hit.folder == folder, hit.calendar == calendar, hit.showFineness == showFineness
        {
            return hit.row
        }
        let row = make()
        entries.withLock {
            $0[key] = Entry(
                item: item, showsKind: showsKind, folder: folder, calendar: calendar, showFineness: showFineness,
                row: row)
        }
        return row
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
        let items = filtered(lens: lens, kinds: kinds).sorted { Self.newestFirst($1, $0) }
        guard !items.isEmpty else { return TimelineRail() }

        var start = max(0, items.count - max(1, limit))
        if start > 0 {
            let day = calendar.startOfDay(for: items[start].createdAt)
            var dayStart = start
            while dayStart > 0, calendar.startOfDay(for: items[dayStart - 1].createdAt) == day { dayStart -= 1 }
            let dayCount = items[dayStart...].prefix { calendar.startOfDay(for: $0.createdAt) == day }.count
            if dayCount <= 2 * TimelineRail.pageSize { start = dayStart }
        }
        let page = items[start...]

        // The page's elements in time order: items, and the now line after the last item at or before now.
        enum Element {
            case item(LibraryItem)
            case now
        }
        var elements = page.map { Element.item($0) }
        let showsNow = lens.range.map { $0.start <= now && now < $0.end } ?? true
        if showsNow {
            let after = page.firstIndex { $0.createdAt > now }.map { $0 - start } ?? elements.count
            elements.insert(.now, at: after)
        }
        func date(_ element: Element) -> Date {
            switch element {
            case .item(let item): item.createdAt
            case .now: now
            }
        }
        func id(_ element: Element) -> String {
            switch element {
            case .item(let item): "\(item.kind.rawValue):\(item.id)"
            case .now: RailEntry.nowID
            }
        }

        let showsKind = kinds.intersection(registry.kinds(in: section)).count > 1
        let folders = Dictionary(snapshot.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let days = elements.map { calendar.startOfDay(for: date($0)) }
        var entries: [RailEntry] = []
        for (index, element) in elements.enumerated() {
            let day = days[index]
            let sameDayBefore = index > 0 && days[index - 1] == day
            let sameDayAfter = index + 1 < elements.count && days[index + 1] == day
            if !sameDayBefore {
                entries.append(
                    RailEntry(
                        id: "day:\(Int(day.timeIntervalSince1970))",
                        kind: .day(
                            header: LibraryFormat.dayHeader(day, calendar: calendar, now: now),
                            date: LibraryFormat.headerDate(day, calendar: calendar, now: now), dayStart: day)))
            } else {
                let elapsed = date(element).timeIntervalSince(date(elements[index - 1]))
                if elapsed > TimelineRail.gapThreshold {
                    entries.append(RailEntry(id: "gap:\(id(element))", kind: .gap(hours: Int(elapsed / 3_600))))
                }
            }
            switch element {
            case .item(let item):
                var linksAbove = false
                if sameDayBefore, case .item = elements[index - 1] { linksAbove = true }
                let folder = item.folderID.flatMap { folders[$0] }
                let row = memo.row(
                    item, showsKind: showsKind, folder: folder, calendar: calendar, showFineness: showFineness
                ) { timelineRow(item, showsKind: showsKind, calendar: calendar) }
                let cell = RailCell(mark: RailMark(kind: item.kind), linksAbove: linksAbove, linksBelow: sameDayAfter)
                entries.append(RailEntry(id: row.id, kind: .row(row, cell)))
            case .now:
                entries.append(RailEntry(id: RailEntry.nowID, kind: .now(now)))
            }
        }
        if showsNow { entries.append(RailEntry(id: RailEntry.runwayID, kind: .runway)) }
        return TimelineRail(entries: entries, hasOlder: start > 0)
    }
}
