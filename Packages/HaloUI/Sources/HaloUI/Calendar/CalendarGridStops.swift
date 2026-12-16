/// An arrow key on the Calendar grid, or at an open popover's root.
public enum CalendarGridDirection: Sendable, CaseIterable {
    case up, down, left, right
}

/// Where the keyboard goes next on the Day and Week grid (add-calendar-views D20, D12): Tab in time order, and the
/// arrows to the nearest stop above, below, or on the previous or next day that has one. Pure; the App supplies the
/// events, "+N more" blocks and dictation marks of the visible days.
public struct CalendarGridStops<ID: Hashable & Sendable>: Sendable {
    public struct Stop: Equatable, Sendable {
        public let id: ID
        /// The visible day, from 0.
        public let column: Int
        /// The start's minute in its day; -1 for an all-day bar, which sits above the hours.
        public let minute: Double
        /// The leading edge in the day, so side-by-side blocks keep their visual order.
        public let x: Double

        public init(id: ID, column: Int, minute: Double, x: Double = 0) {
            self.id = id
            self.column = column
            self.minute = minute
            self.x = x
        }
    }

    public let stops: [Stop]

    public init(_ stops: [Stop]) {
        self.stops = stops.sorted { ($0.column, $0.minute, $0.x) < ($1.column, $1.minute, $1.x) }
    }

    /// The next stop in time (the previous with `backward`) after `current`, or after the slot cursor when nothing is
    /// selected, or the first (last) with neither. Nil past either end, where Tab leaves the grid.
    public func next(after current: ID?, cursor: (column: Int, minute: Double)? = nil, backward: Bool = false) -> ID? {
        if let current, let index = stops.firstIndex(where: { $0.id == current }) {
            let next = index + (backward ? -1 : 1)
            return stops.indices.contains(next) ? stops[next].id : nil
        }
        guard let cursor else { return (backward ? stops.last : stops.first)?.id }
        return backward
            ? stops.last { ($0.column, $0.minute) < (cursor.column, cursor.minute) }?.id
            : stops.first { ($0.column, $0.minute) >= (cursor.column, cursor.minute) }?.id
    }

    /// The nearest stop in `direction` from `current`, or nil at the visible days' edge.
    public func nearest(_ direction: CalendarGridDirection, to current: ID) -> ID? {
        guard let index = stops.firstIndex(where: { $0.id == current }) else { return nil }
        let here = stops[index]
        switch direction {
        case .up, .down:
            let next = index + (direction == .up ? -1 : 1)
            return stops.indices.contains(next) && stops[next].column == here.column ? stops[next].id : nil
        case .left, .right:
            let columns = stops.map(\.column).filter { direction == .left ? $0 < here.column : $0 > here.column }
            guard let column = direction == .left ? columns.max() : columns.min() else { return nil }
            return stops.filter { $0.column == column }
                .min { abs($0.minute - here.minute) < abs($1.minute - here.minute) }?.id
        }
    }
}
