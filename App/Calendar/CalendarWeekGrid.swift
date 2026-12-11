import AppKit
import HaloCore
import HaloUI

/// HaloCore's time rules as the HaloUI grid takes them (D4): one implementation for layout and the popover.
nonisolated enum CalendarGridRules {
    static let rules = TimeGridRules(
        minuteSpan: { CalendarTimeRules.minuteSpan(start: $0, end: $1, onDay: $2, in: $3) },
        allDaySpan: { start, end, calendar in
            let span = CalendarTimeRules.allDaySpan(start: start, end: end, in: calendar)
            return (span.firstDay, span.dayCount)
        })
}

/// A focus stop on the Day and Week grid (D23): an event block or a cluster's "+N more" block, in time order.
nonisolated enum CalendarGridFocus: Hashable, Sendable {
    case event(OccurrenceKey)
    /// The "+N more" block of a cluster on `day`, named by the first event it hides.
    case more(day: Date, first: OccurrenceKey)
}

/// What Day and Week draw for a run of days (D4, D28): the days in column order, the layout of their occurrences,
/// each column's grounds and the keyboard focus order. Pure, so tests read it without drawing.
nonisolated struct CalendarWeekGrid: Sendable {
    let days: [Date]
    let layout: TimeGridLayout<OccurrenceKey>
    let occurrences: [OccurrenceKey: CalendarOccurrence]
    let calendar: Calendar
    let settings: CalendarSettings

    /// The days a period shows: one day in Day view; in Week, the week from the first weekday, weekdays only with a
    /// 5-day week (D21).
    static func days(for period: CalendarPeriod, settings: CalendarSettings, calendar: Calendar) -> [Date] {
        let first = calendar.startOfDay(for: period.interval.start)
        guard period.view == .week else { return [first] }
        let back = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let start = calendar.date(byAdding: .day, value: -back, to: first) ?? first
        let week = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        return settings.weekdaysOnly ? week.filter { !calendar.isDateInWeekend($0) } : week
    }

    /// The interval a run of days covers, from the first day's start to the day after the last.
    static func interval(of days: [Date], calendar: Calendar) -> DateInterval {
        let start = days.first ?? Date()
        let last = days.last ?? start
        let end = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        return DateInterval(start: start, end: max(start, end))
    }

    init(
        days: [Date], occurrences: [CalendarOccurrence], calendar: Calendar, settings: CalendarSettings,
        dayWidth: CGFloat, allDayOpen: Bool
    ) {
        self.days = days
        self.calendar = calendar
        self.settings = settings
        let interval = Self.interval(of: days, calendar: calendar)
        let shown = occurrences.filter { settings.showDeclined || $0.ownStatus != .declined }
            .map { Self.project($0, to: calendar.timeZone) }
            .filter { CalendarOccurrenceCache.overlaps($0, interval) }
            .sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
        self.occurrences = Dictionary(shown.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        layout = TimeGridLayout(
            items: shown.map { TimeGridItem(key: $0.key, start: $0.start, end: $0.end, isAllDay: $0.isAllDay) },
            days: days, calendar: calendar, rules: CalendarGridRules.rules, hourHeight: settings.hourHeight,
            dayWidth: dayWidth, allDayOpen: allDayOpen)
    }

    /// Make a display-only copy so filtering, layout, labels and progress use the same endpoints.
    static func project(_ event: CalendarOccurrence, to displayZone: TimeZone) -> CalendarOccurrence {
        guard let fetchZone = event.fetchZone, fetchZone != displayZone else { return event }
        var projected = event
        projected.start = CalendarTimeRules.displayDate(
            event.start, eventZone: event.timeZone, isAllDay: event.isAllDay, fetchZone: fetchZone,
            displayZone: displayZone)
        projected.end = CalendarTimeRules.displayDate(
            event.end, eventZone: event.timeZone, isAllDay: event.isAllDay, fetchZone: fetchZone,
            displayZone: displayZone)
        projected.fetchZone = nil
        return projected
    }

    /// A column's grounds, top to bottom: `sunken` outside the day start and end, `surface` for today inside them,
    /// `ground` otherwise (U3).
    func grounds(column: Int, now: Date) -> [(minutes: Range<Int>, token: ColorToken)] {
        CalendarColumnGround.bands(
            isToday: calendar.isDate(days[column], inSameDayAs: now), dayStart: settings.dayStart,
            dayEnd: settings.dayEnd)
    }

    /// The timed blocks and "+N more" blocks of every day, in time order, then by column (D23).
    var focusOrder: [CalendarGridFocus] {
        var stops: [(minute: Double, column: Int, x: CGFloat, stop: CalendarGridFocus)] = []
        for (column, day) in layout.days.enumerated() {
            for block in day.blocks {
                stops.append((block.minutes.lowerBound, column, block.frame.minX, .event(block.key)))
            }
            for more in day.more {
                guard let first = more.hidden.first else { continue }
                stops.append((more.minutes.lowerBound, column, more.frame.minX, .more(day: day.date, first: first)))
            }
        }
        return stops.sorted { ($0.column, $0.minute, $0.x) < ($1.column, $1.minute, $1.x) }.map(\.stop)
    }
}

/// An occurrence as its block shows it (D5): the text, the glyphs and the state, apart from hover and selection.
nonisolated enum CalendarBlockContent {
    static func content(_ occurrence: CalendarOccurrence, calendar: Calendar) -> EventBlockContent {
        var glyphs: [EventBlockGlyph] = []
        if occurrence.recurrence != nil || occurrence.isDetached { glyphs.append(.repeating) }
        if occurrence.callLinkHost != nil { glyphs.append(.videoCall) }
        if occurrence.isReadOnly { glyphs.append(.readOnly) }
        let title = occurrence.title.isEmpty ? "New Event" : occurrence.title
        return EventBlockContent(
            title: title,
            timeRange: CalendarTimeText.range(occurrence.start, occurrence.end, calendar: calendar),
            startTime: CalendarTimeText.time(occurrence.start, calendar: calendar),
            location: occurrence.location, glyphs: glyphs)
    }

    static func status(_ occurrence: CalendarOccurrence) -> EventBlockStatus {
        if occurrence.status == .canceled { return .canceled }
        switch occurrence.ownStatus {
        case .declined: return .declined
        case .needsReply: return .needsReply
        case .tentative: return .tentative
        default: return occurrence.status == .tentative ? .tentative : .confirmed
        }
    }

    /// The state at `now`: past, or in progress with how far through and the minutes left.
    static func state(_ occurrence: CalendarOccurrence, now: Date, selected: Bool, focused: Bool, hovered: Bool = false)
        -> EventBlockState
    {
        var state = EventBlockState(
            isHovered: hovered, isSelected: selected, isFocused: focused, isPast: occurrence.end <= now,
            status: status(occurrence))
        let length = occurrence.end.timeIntervalSince(occurrence.start)
        if !occurrence.isAllDay, occurrence.start <= now, now < occurrence.end, length > 0 {
            state.progress = now.timeIntervalSince(occurrence.start) / length
            state.minutesLeft = Int((occurrence.end.timeIntervalSince(now) / 60).rounded(.up))
        }
        return state
    }

    static func swatch(_ color: CalendarColor) -> CalendarSwatch {
        CalendarSwatch(
            light: BlockRGB(red: color.light.red, green: color.light.green, blue: color.light.blue),
            dark: BlockRGB(red: color.dark.red, green: color.dark.green, blue: color.dark.blue))
    }
}
