import CoreGraphics
import Foundation

/// What `DatePickerMonthGrid` draws (add-date-picker D1, D8, D13, D14): the shown month, one selected day or a band,
/// today, the marked days, the focused and hovered days and the contrast and motion flags. It knows nothing about
/// Apply, so another view (the calendar's mini month) builds one without a picker state. Day values are the
/// starts of days in the grid's calendar.
public struct MonthGridModel: Equatable, Sendable {
    /// Where a day sits in the selection, for its drawing and its VoiceOver value.
    public enum SelectionPosition: Equatable, Sendable {
        case selected, start, inRange, end
    }

    public var grid: CalendarGrid
    public var today: Date
    /// One day or a band of days, with an exclusive end.
    public var selection: DateInterval?
    /// When provided, only these civil days within the interval belong to the selection band.
    private let selectedDays: Set<Date>?
    /// Graphite ends (the picker's look); false draws the band alone (the mini month's period).
    public var selectionEnds: Bool
    public var marks: Set<Date>
    public var focusedDay: Date?
    public var hoveredDay: Date?
    public var increaseContrast: Bool
    public var reduceMotion: Bool

    public init(
        grid: CalendarGrid, today: Date, selection: DateInterval? = nil, selectedDays: Set<Date>? = nil,
        selectionEnds: Bool = true,
        marks: Set<Date> = [], focusedDay: Date? = nil, hoveredDay: Date? = nil, increaseContrast: Bool = false,
        reduceMotion: Bool = false
    ) {
        self.grid = grid
        self.today = grid.calendar.startOfDay(for: today)
        self.selection = selection
        self.selectedDays = selectedDays.map { Set($0.map { grid.calendar.startOfDay(for: $0) }) }
        self.selectionEnds = selectionEnds
        self.marks = Set(marks.map { grid.calendar.startOfDay(for: $0) })
        self.focusedDay = focusedDay.map { grid.calendar.startOfDay(for: $0) }
        self.hoveredDay = hoveredDay.map { grid.calendar.startOfDay(for: $0) }
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
    }

    public var calendar: Calendar { grid.calendar }

    /// The 42 days in six rows of seven.
    public var rows: [[CalendarDay]] {
        stride(from: 0, to: grid.days.count, by: 7).map { Array(grid.days[$0..<min($0 + 7, grid.days.count)]) }
    }

    /// The header and the grid's VoiceOver label: "December 2026" (English, in the locale's order).
    public var title: String { LibraryFormat.words(grid.interval.start, "MMMMy", calendar: calendar) }

    /// English weekday initials from the calendar's first weekday: "S M T W T F S" or "M T W T F S S".
    public var weekdayInitials: [String] {
        let symbols = ["S", "M", "T", "W", "T", "F", "S"]
        return (0..<7).map { symbols[(calendar.firstWeekday - 1 + $0) % 7] }
    }

    // MARK: Style (D8, D13)

    /// The today ring: 1.5 pt, 2 pt under Increase Contrast.
    public var todayRingWidth: CGFloat { increaseContrast ? 2 : 1.5 }

    /// Under Increase Contrast hovered and in-range days (and chips) add a `border` stroke, so a fill is never the
    /// only boundary.
    public var strokesFills: Bool { increaseContrast }

    // MARK: Day states

    public func isToday(_ day: Date) -> Bool { calendar.startOfDay(for: day) == today }
    public func isMarked(_ day: Date) -> Bool { marks.contains(calendar.startOfDay(for: day)) }
    public func isHovered(_ day: Date) -> Bool { hoveredDay == calendar.startOfDay(for: day) }
    public func isFocused(_ day: Date) -> Bool { focusedDay == calendar.startOfDay(for: day) }

    /// The day lies in the selection (its band, ends included).
    public func isInBand(_ day: Date) -> Bool {
        guard let selection, selection.start < selection.end,
            let cell = calendar.dateInterval(of: .day, for: day)
        else { return false }
        return selection.start < cell.end && cell.start < selection.end && (selectedDays?.contains(cell.start) ?? true)
    }

    /// The day is a graphite end: the first or last day of the selection, only when `selectionEnds`.
    public func isSelectionEnd(_ day: Date) -> Bool {
        guard selectionEnds, isInBand(day), let (first, last) = selectionDays else { return false }
        let start = calendar.startOfDay(for: day)
        return start == first || start == last
    }

    public func position(of day: Date) -> SelectionPosition? {
        guard isInBand(day), let (first, last) = selectionDays else { return nil }
        guard selectionEnds else { return .inRange }
        if first == last { return .selected }
        let start = calendar.startOfDay(for: day)
        if start == first { return .start }
        if start == last { return .end }
        return .inRange
    }

    /// VoiceOver's label for a day button: "Monday, December 7, today, selected, has items" (D14).
    public func accessibilityLabel(for day: Date) -> String {
        var parts = [LibraryFormat.dayLabel(day, calendar: calendar)]
        if isToday(day) { parts.append("today") }
        switch position(of: day) {
        case .selected: parts.append("selected")
        case .start: parts.append("start of range")
        case .inRange: parts.append("in range")
        case .end: parts.append("end of range")
        case nil: break
        }
        if isMarked(day) { parts.append("has items") }
        return parts.joined(separator: ", ")
    }

    /// The 42 days of the grid as one interval, for a marks provider.
    public var interval: DateInterval {
        let first = grid.days.first?.date ?? grid.interval.start
        let last = grid.days.last?.date ?? grid.interval.end
        let end = calendar.dateInterval(of: .day, for: last)?.end ?? grid.interval.end
        return DateInterval(start: first, end: end)
    }

    private var selectionDays: (Date, Date)? {
        guard let selection else { return nil }
        let first = calendar.startOfDay(for: selection.start)
        let last = calendar.lastCivilDay(of: selection)
        return (first, last)
    }
}
