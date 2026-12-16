import CoreGraphics
import Foundation

/// The continuous day strip's columns (D27): column 0 is a base day, the document spans five years either side of it,
/// and a 5-day Week's strip holds weekdays only. Only the visible columns plus one each side are realized, and the
/// views are reused as the strip moves.
public struct DayStripWindow: Equatable, Sendable {
    public static var yearsEachSide: Int { 5 }

    /// Column 0's day; a Monday when the strip holds weekdays only.
    public let base: Date
    public let weekdaysOnly: Bool
    public let calendar: Calendar
    /// Every column of the document.
    public let columns: ClosedRange<Int>

    public init(around day: Date, weekdaysOnly: Bool, calendar: Calendar) {
        let start = calendar.startOfDay(for: day)
        var base = start
        if weekdaysOnly {
            // The Monday on or before the day (weekday 2 in every Gregorian calendar).
            let back = (calendar.component(.weekday, from: start) - 2 + 7) % 7
            base = calendar.date(byAdding: .day, value: -back, to: start) ?? start
        }
        self.base = base
        self.weekdaysOnly = weekdaysOnly
        self.calendar = calendar
        let years = Self.yearsEachSide
        let first = calendar.date(byAdding: .year, value: -years, to: base) ?? base
        let last = calendar.date(byAdding: .year, value: years, to: base) ?? base
        columns =
            Self.column(
                of: first, base: base, weekdaysOnly: weekdaysOnly, calendar: calendar)...Self.column(
                of: last, base: base, weekdaysOnly: weekdaysOnly, calendar: calendar)
    }

    /// The column that shows `date`; in a weekdays-only strip a weekend day maps to the Monday after it.
    public func column(of date: Date) -> Int {
        Self.column(of: date, base: base, weekdaysOnly: weekdaysOnly, calendar: calendar)
    }

    /// The day column `column` shows. Days are counted with the calendar, so a DST change never shifts a column.
    public func date(atColumn column: Int) -> Date {
        guard weekdaysOnly else { return calendar.date(byAdding: .day, value: column, to: base) ?? base }
        let weeks = Int((Double(column) / 5).rounded(.down))
        return calendar.date(byAdding: .day, value: weeks * 7 + (column - weeks * 5), to: base) ?? base
    }

    /// Whether `date` lies in the document; beyond it, Go to Date rebases the strip with a crossfade.
    public func contains(_ date: Date) -> Bool { columns.contains(column(of: date)) }

    /// A new window around `date`, for a jump beyond the document.
    public func rebased(around date: Date) -> DayStripWindow {
        DayStripWindow(around: date, weekdaysOnly: weekdaysOnly, calendar: calendar)
    }

    /// The columns to realize for a horizontal `offset` (column 0 starts at 0): the visible ones plus one each side.
    public func realized(offset: CGFloat, viewport: CGFloat, columnWidth: CGFloat) -> ClosedRange<Int> {
        let first = Int((offset / columnWidth).rounded(.down)) - 1
        let last = Int(((offset + viewport) / columnWidth).rounded(.up))
        let lower = max(columns.lowerBound, first)
        return lower...max(lower, min(columns.upperBound, last))
    }

    /// Assigns column views (`slot` to column) for `range`: a column still realized keeps its slot, a freed slot takes
    /// a newly realized column, and new slots are added only when there are not enough.
    public static func reuse(_ slots: [Int: Int], for range: ClosedRange<Int>) -> [Int: Int] {
        var kept = slots.filter { range.contains($0.value) }
        var free = slots.keys.filter { kept[$0] == nil }.sorted()
        var nextSlot = (slots.keys.max() ?? -1) + 1
        let placed = Set(kept.values)
        for column in range where !placed.contains(column) {
            if free.isEmpty {
                kept[nextSlot] = column
                nextSlot += 1
            } else {
                kept[free.removeFirst()] = column
            }
        }
        return kept
    }

    private static func column(of date: Date, base: Date, weekdaysOnly: Bool, calendar: Calendar) -> Int {
        let days = calendar.dateComponents([.day], from: base, to: calendar.startOfDay(for: date)).day ?? 0
        guard weekdaysOnly else { return days }
        let weeks = Int((Double(days) / 7).rounded(.down))
        let weekday = days - weeks * 7
        return weekday >= 5 ? (weeks + 1) * 5 : weeks * 5 + weekday
    }
}
