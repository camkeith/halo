import AppKit
import HaloCore
import HaloUI
import SwiftUI

extension CalendarGridDirection {
    /// The arrow key `event` carries, or nil.
    init?(_ event: NSEvent) {
        switch event.keyCode {
        case 123: self = .left
        case 124: self = .right
        case 125: self = .down
        case 126: self = .up
        default: return nil
        }
    }

    init?(_ key: KeyEquivalent) {
        switch key {
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .downArrow: self = .down
        case .upArrow: self = .up
        default: return nil
        }
    }
}

/// The Day and Week grid's own keys (add-calendar-views D20, "Grid keyboard"): Tab through the visible events, "+N
/// more" blocks and dictation marks in time order, the arrows to the nearest one or along the slot cursor, Return and
/// Space to open, Esc back to the slot cursor. The strip's scroll view holds the keyboard focus; the selection, the
/// focused "+N more" and the slot cursor live in the model.
@MainActor struct CalendarGridKeyboard {
    static let slotMinutes = 30

    let model: CalendarModel
    let strip: CalendarStripState
    let settings: CalendarSettings
    let calendar: Calendar
    let now: Date
    let periodColumns: Int
    /// Weak: the coordinator keeps `neighbor`.
    weak var popovers: CalendarPopoverCoordinator?
    weak var view: DayStripScrollView?

    /// The leading visible column, by the strip's settled offset.
    private var firstColumn: Int { Int((strip.offset / max(1, strip.columnWidth)).rounded()) }

    private var days: [Date] {
        (firstColumn..<(firstColumn + periodColumns)).map { strip.window.date(atColumn: $0) }
    }

    // MARK: Stops

    private func stops(on days: [Date]) -> [CalendarGridStops<CalendarGridFocus>.Stop] {
        var stops: [CalendarGridStops<CalendarGridFocus>.Stop] = []
        if model.service.access == .fullAccess {
            stops +=
                CalendarWeekGrid(
                    days: days, occurrences: Array(model.occurrences.values), calendar: calendar, settings: settings,
                    dayWidth: max(1, strip.columnWidth - 8), allDayOpen: model.allDayExpanded
                ).focusStops
        }
        if settings.haloKinds.contains(.dictation) {
            for (column, day) in days.enumerated() {
                let dictations = model.haloItems.filter {
                    $0.kind == .dictation && calendar.isDate($0.start, inSameDayAs: day)
                }
                stops += DictationCalendarSource.clusters(dictations, calendar: calendar).compactMap(\.first).map {
                    .init(
                        id: .dictation($0.id), column: column, minute: minute(of: $0.start),
                        x: Double(strip.columnWidth))
                }
            }
        }
        // An event across midnight draws a block on each day; its first is its stop.
        var seen: Set<CalendarGridFocus> = []
        return stops.sorted { ($0.column, $0.minute) < ($1.column, $1.minute) }.filter { seen.insert($0.id).inserted }
    }

    private func minute(of date: Date) -> Double { Double(CalendarTimeRules.wallClockMinute(of: date, in: calendar)) }

    /// The selected object or the focused "+N more", when it is one of `stops`.
    private func current(in stops: CalendarGridStops<CalendarGridFocus>) -> CalendarGridFocus? {
        stops.stops.first { stop in
            switch stop.id {
            case .event(let key): model.selection == .event(key)
            case .dictation(let id): model.selection == .halo(.dictation, id)
            case .more(_, let first): model.focusedMore == first
            }
        }?.id
    }

    /// The slot cursor's visible day and minute.
    private func cursor(in days: [Date]) -> (column: Int, minute: Double)? {
        guard model.selection == nil, let slot = model.slotCursor,
            let column = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: slot) })
        else { return nil }
        return (column, minute(of: slot))
    }

    // MARK: Keys

    /// Tab and Shift-Tab. False past the last (first) stop, where focus leaves the grid.
    func tab(backward: Bool) -> Bool {
        let days = days
        let stops = CalendarGridStops(stops(on: days))
        guard let next = stops.next(after: current(in: stops), cursor: cursor(in: days), backward: backward) else {
            return false
        }
        select(next, in: stops)
        return true
    }

    func arrow(_ direction: CalendarGridDirection) {
        let days = days
        let stops = CalendarGridStops(stops(on: days))
        guard let current = current(in: stops), let stop = stops.stops.first(where: { $0.id == current }) else {
            moveCursor(direction, in: days)
            return
        }
        if let next = stops.nearest(direction, to: current) {
            select(next, in: stops)
            return
        }
        guard direction == .left || direction == .right else { return }
        // Past the visible days: the strip follows by a day, to that day's nearest event or a slot at the same time.
        let step = direction == .left ? -1 : 1
        let edge = direction == .left ? firstColumn - 1 : firstColumn + periodColumns
        let day = strip.window.date(atColumn: edge)
        view?.move(byColumns: step)
        let beyond = CalendarGridStops(self.stops(on: [day]))
        if let next = beyond.stops.min(by: { abs($0.minute - stop.minute) < abs($1.minute - stop.minute) }) {
            select(next.id, in: beyond)
        } else {
            place(minute: max(0, stop.minute), on: day)
        }
    }

    /// Return and Space: the focused "+N more", the selected dictation's popover, or the selected event's details.
    func open(event: () -> Bool) -> Bool {
        if let first = model.focusedMore, let open = popovers?.overflowOpeners[first] {
            open()
            return true
        }
        if case .halo(.dictation, let id)? = model.selection, let popovers, popovers.canShowDictation(id, in: model) {
            popovers.toggleDictation(id, in: model, calendar: calendar)
            return true
        }
        if event() { return true }
        guard model.selection == nil, model.slotCursor != nil, let popovers, popovers.canAddEvents() else {
            return false
        }
        popovers.newEvent()
        return true
    }

    /// Esc: the selection clears and the slot cursor takes its place (D20).
    func escape() -> Bool {
        if popovers?.cancelNudge() == true { return true }
        if model.focusedMore != nil {
            model.focusedMore = nil
            return true
        }
        let start: Date?
        switch model.selection {
        case .event(let key): start = model.occurrences[key].map { project($0).start }
        case .halo(_, let id): start = model.haloItems.first { $0.id == id }?.start
        case nil: return false
        }
        model.selection = nil
        if let start { model.slotCursor = start }
        return true
    }

    /// The nearest event to the open popover's object (D12), scrolled into view so the popover can point at it.
    func neighbor(of object: CalendarObjectKey, _ direction: CalendarGridDirection) -> OccurrenceKey? {
        let origin: CalendarGridFocus
        switch object {
        case .event(let key): origin = .event(key)
        case .halo(_, let id): origin = .dictation(id)
        }
        let stops = CalendarGridStops(
            stops(on: days).filter { stop in
                if case .event = stop.id { true } else { stop.id == origin }
            })
        guard case .event(let key)? = stops.nearest(direction, to: origin) else { return nil }
        reveal(.event(key), in: stops)
        return key
    }

    /// Scrolls the hours to a drawn event or dictation mark.
    func reveal(_ focus: CalendarGridFocus) {
        reveal(focus, in: CalendarGridStops(stops(on: days)))
    }

    // MARK: Moves

    private func select(_ focus: CalendarGridFocus, in stops: CalendarGridStops<CalendarGridFocus>) {
        switch focus {
        case .event(let key): model.selection = .event(key)
        case .dictation(let id): model.selection = .halo(.dictation, id)
        case .more(_, let first):
            model.selection = nil
            model.focusedMore = first
        }
        reveal(focus, in: stops)
    }

    private func reveal(_ focus: CalendarGridFocus, in stops: CalendarGridStops<CalendarGridFocus>) {
        guard let minute = stops.stops.first(where: { $0.id == focus })?.minute, minute >= 0 else { return }
        reveal(minute: minute)
    }

    /// Scrolls the hours just enough to show an hour from `minute`, with a quarter hour above it.
    private func reveal(minute: Double) {
        guard let document = view?.documentView else { return }
        let hour = settings.hourHeight
        document.scrollToVisible(
            NSRect(x: 0, y: CGFloat(minute) / 60 * hour - hour / 4, width: 1, height: hour * 5 / 4))
    }

    private func moveCursor(_ direction: CalendarGridDirection, in days: [Date]) {
        model.selection = nil
        guard let cursor = cursor(in: days) else {
            placeFirstSlot(in: days)
            return
        }
        switch direction {
        case .up, .down:
            let next = cursor.minute + Double(direction == .up ? -Self.slotMinutes : Self.slotMinutes)
            place(
                minute: min(Double(CalendarTimeRules.minutesPerDay - Self.slotMinutes), max(0, next)),
                on: days[cursor.column])
        case .left, .right:
            let step = direction == .left ? -1 : 1
            let day = strip.window.date(atColumn: firstColumn + cursor.column + step)
            if !days.indices.contains(cursor.column + step) { view?.move(byColumns: step) }
            place(minute: cursor.minute, on: day)
        }
    }

    /// The first arrow places the cursor: at the current half hour when today shows, else at the top of the first day.
    private func placeFirstSlot(in days: [Date]) {
        let slot = Double(Self.slotMinutes)
        if let today = days.first(where: { calendar.isDate($0, inSameDayAs: now) }) {
            place(minute: (minute(of: now) / slot).rounded(.down) * slot, on: today)
        } else if let first = days.first {
            place(minute: (Double(model.scrollAnchor.minute) / slot).rounded(.up) * slot, on: first)
        }
    }

    private func place(minute: Double, on day: Date) {
        let minute = Int(minute)
        guard let slot = CalendarTimeRules.resolve(hour: minute / 60, minute: minute % 60, onDay: day, in: calendar)
        else { return }
        model.selection = nil
        model.slotCursor = slot
        reveal(minute: Double(minute))
    }

    private func project(_ event: CalendarOccurrence) -> CalendarOccurrence {
        CalendarWeekGrid.project(event, to: calendar.timeZone)
    }
}
