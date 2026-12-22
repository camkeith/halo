import Foundation

/// The arithmetic behind dragging on the grid (add-calendar-editing D17, D15). Pure, so the same rules serve the
/// pointer, the keyboard nudges and the accessibility actions, and a clock change is tested without a window.
/// Everything snaps to 15 minutes and keeps the event's length unless the person is resizing it.
public enum CalendarDragMath {
    public enum Edge: String, Sendable, CaseIterable {
        case top, bottom
    }

    /// The shortest event a drag or a resize can make.
    public static var minimumMinutes: Int { CalendarWriteTimes.snapMinutes }

    /// The nearest 15 minute mark to `date` in the display zone. A mark the day's clock change skips resolves
    /// forward, as rule (b) does.
    public static func snap(_ date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let minute = CalendarTimeRules.wallClockMinute(of: date, in: calendar)
        let step = Double(CalendarWriteTimes.snapMinutes)
        let snapped = Int((minute / step).rounded() * step)
        guard snapped < CalendarTimeRules.minutesPerDay else {
            return CalendarTimeRules.addingDays(1, to: day, in: calendar) ?? date
        }
        return CalendarTimeRules.resolve(hour: snapped / 60, minute: snapped % 60, onDay: day, in: calendar) ?? date
    }

    /// A drag over empty hours, in either direction: the same range whichever way the pointer went, never shorter
    /// than 15 minutes.
    public static func create(from: Date, to: Date, calendar: Calendar) -> DateInterval {
        let first = snap(min(from, to), calendar: calendar)
        let second = snap(max(from, to), calendar: calendar)
        let end = second <= first ? atLeastMinimum(after: first, calendar: calendar) : second
        return DateInterval(start: first, end: end)
    }

    /// Moves a draft by whole minutes and whole calendar days, keeping its length. Days are calendar days, so 9:00
    /// stays 9:00 across a clock change (rule c), and an all-day event keeps its number of days and ignores minutes,
    /// which would store it on two days.
    public static func move(_ draft: CalendarEventDraft, byMinutes minutes: Int = 0, days: Int = 0, calendar: Calendar)
        -> CalendarEventDraft
    {
        let minutes = draft.isAllDay ? 0 : minutes
        guard minutes != 0 || days != 0 else { return draft }
        var moved = draft
        let start = shift(draft.start, byMinutes: minutes, days: days, calendar: calendar)
        if draft.isAllDay {
            moved.start = start
            moved.end = shift(draft.end, byMinutes: minutes, days: days, calendar: calendar)
        } else {
            moved.start = start
            moved.end = start.addingTimeInterval(draft.duration)
        }
        return moved
    }

    /// Moves a timed draft so that it starts at `date`, keeping its length; an all-day draft moves by whole days.
    public static func move(_ draft: CalendarEventDraft, to date: Date, calendar: Calendar) -> CalendarEventDraft {
        var moved = draft
        if draft.isAllDay {
            let first = calendar.startOfDay(for: date)
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: draft.start), to: first).day ?? 0
            return move(draft, days: days, calendar: calendar)
        }
        moved.start = snap(date, calendar: calendar)
        moved.end = moved.start.addingTimeInterval(draft.duration)
        return moved
    }

    /// Drags one edge to a moment: the other edge stays, and the event never becomes shorter than 15 minutes, so
    /// dragging an edge past the other one stops there.
    public static func resize(_ draft: CalendarEventDraft, edge: Edge, to date: Date, calendar: Calendar)
        -> CalendarEventDraft
    {
        var resized = draft
        let target = snap(date, calendar: calendar)
        switch edge {
        case .top:
            let latest = atMostMinimum(before: draft.end, calendar: calendar)
            resized.start = min(target, latest)
        case .bottom:
            let earliest = atLeastMinimum(after: draft.start, calendar: calendar)
            resized.end = max(target, earliest)
        }
        return resized
    }

    /// Timed to all-day: the event keeps its day, loses its time zone and covers that one day (D15).
    public static func toAllDay(_ draft: CalendarEventDraft, on day: Date? = nil, calendar: Calendar)
        -> CalendarEventDraft
    {
        var all = draft
        let first = calendar.startOfDay(for: day ?? draft.start)
        all.isAllDay = true
        all.timeZone = nil
        all.start = first
        all.end = CalendarTimeRules.addingDays(1, to: first, in: calendar) ?? first
        return all
    }

    /// All-day to timed: a 60 minute event at the drop time, in the display zone (D15).
    public static func toTimed(_ draft: CalendarEventDraft, at date: Date, calendar: Calendar) -> CalendarEventDraft {
        var timed = draft
        timed.isAllDay = false
        timed.timeZone = calendar.timeZone
        timed.start = snap(date, calendar: calendar)
        timed.end =
            calendar.date(byAdding: .minute, value: CalendarWriteTimes.defaultMinutes, to: timed.start)
            ?? timed.start.addingTimeInterval(Double(CalendarWriteTimes.defaultMinutes) * 60)
        return timed
    }

    // MARK: Private

    private static func shift(_ date: Date, byMinutes minutes: Int, days: Int, calendar: Calendar) -> Date {
        var moved = date
        if days != 0 { moved = CalendarTimeRules.addingDays(days, to: moved, in: calendar) ?? moved }
        if minutes != 0 { moved = calendar.date(byAdding: .minute, value: minutes, to: moved) ?? moved }
        return moved
    }

    private static func atLeastMinimum(after start: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .minute, value: minimumMinutes, to: start)
            ?? start.addingTimeInterval(Double(minimumMinutes) * 60)
    }

    private static func atMostMinimum(before end: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .minute, value: -minimumMinutes, to: end)
            ?? end.addingTimeInterval(-Double(minimumMinutes) * 60)
    }
}
