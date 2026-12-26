import CoreGraphics
import Foundation

/// The calendar's time rules as the grid needs them (add-calendar-views D4). HaloUI has no package dependencies, so
/// the app passes HaloCore's `CalendarTimeRules.minuteSpan` and `allDaySpan` here: layout and the popover's date line
/// use one implementation.
public struct TimeGridRules: Sendable {
    /// The wall-clock minutes, 0 to 1,440, that `start` to `end` covers in the day column of `day`, or nil.
    public var minuteSpan:
        @Sendable (_ start: Date, _ end: Date, _ day: Date, _ calendar: Calendar) -> ClosedRange<Double>?
    /// The first calendar day and the number of days an all-day event covers.
    public var allDaySpan:
        @Sendable (_ start: Date, _ end: Date, _ calendar: Calendar) -> (firstDay: Date, dayCount: Int)

    public init(
        minuteSpan: @escaping @Sendable (Date, Date, Date, Calendar) -> ClosedRange<Double>?,
        allDaySpan: @escaping @Sendable (Date, Date, Calendar) -> (firstDay: Date, dayCount: Int)
    ) {
        self.minuteSpan = minuteSpan
        self.allDaySpan = allDaySpan
    }
}

/// One occurrence as the grid places it: display dates (a floating or all-day occurrence already moved to its wall
/// clock in the display zone) and nothing else.
public struct TimeGridItem<Key: Hashable & Sendable>: Hashable, Sendable {
    public var key: Key
    public var start: Date
    public var end: Date
    public var isAllDay: Bool

    public init(key: Key, start: Date, end: Date, isAllDay: Bool = false) {
        self.key = key
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
    }
}

/// One event block in a day column. `frame` is in the day's event area (x from its leading edge, y from midnight),
/// already inset 1 pt from its column's edges.
public struct TimeGridBlock<Key: Hashable & Sendable>: Equatable, Sendable {
    public var key: Key
    /// Wall-clock minutes the event covers on this day.
    public var minutes: ClosedRange<Double>
    public var frame: CGRect
    /// The first column it occupies, how many it spans after expanding into free columns, and the cluster's columns.
    public var column: Int
    public var columnSpan: Int
    public var columnCount: Int
}

/// The list block over the events of a dense cluster that got no readable column (D28, issue #201). It lists them
/// as rows (calendar color, start time, title) as many as its height holds, and only when some do not fit does its
/// last row read "+N more" for the rest. A block too short for two rows over two or more events is one "+N more".
public struct TimeGridMore<Key: Hashable & Sendable>: Equatable, Sendable {
    /// Every event without a column, in start order: the rows, then the overflow.
    public var hidden: [Key]
    /// The events listed as rows, in start order (a prefix of `hidden`).
    public var rows: [Key]
    /// Every event of the cluster, shown and hidden, in start order: what the cluster overflow popover lists (D16).
    public var cluster: [Key]
    /// The hidden events' span in wall-clock minutes.
    public var minutes: ClosedRange<Double>
    public var frame: CGRect

    /// The events behind "+N more": the hidden events without a row.
    public var overflow: [Key] { Array(hidden.dropFirst(rows.count)) }

    /// "+N more" for the events without a row, or nil when every hidden event has one.
    public var label: String? { overflow.isEmpty ? nil : "+\(overflow.count) more" }

    /// Row `index`'s frame inside the block; index `rows.count` is the "+N more" row. With no rows the label takes
    /// the whole block.
    public func rowFrame(_ index: Int) -> CGRect {
        let layout = TimeGridLayout<Key>.self
        guard !rows.isEmpty else { return CGRect(origin: .zero, size: frame.size) }
        return CGRect(
            x: 0, y: layout.listPadding + CGFloat(index) * layout.listRowHeight, width: frame.width,
            height: layout.listRowHeight)
    }

    /// Where "+N more" goes: its row, and, where the now line (`nowMark`, from the block's top) runs through that row,
    /// the room below it too, so the label has a place clear of the line.
    public func labelFrame(nowMark: ClosedRange<CGFloat>?) -> CGRect {
        var row = rowFrame(rows.count)
        if let nowMark, nowMark.upperBound > row.minY, nowMark.lowerBound < row.maxY {
            row.size.height = max(row.height, frame.height - row.minY)
        }
        return row
    }

    /// How many rows a block `height` tall holds, at least one.
    static func capacity(height: CGFloat) -> Int {
        let layout = TimeGridLayout<Key>.self
        return max(1, Int(((height - 2 * layout.listPadding) / layout.listRowHeight).rounded(.down)))
    }
}

/// One day column of the grid.
public struct TimeGridDay<Key: Hashable & Sendable>: Equatable, Sendable {
    public var date: Date
    public var blocks: [TimeGridBlock<Key>]
    public var more: [TimeGridMore<Key>]
}

/// One all-day or multi-day bar across the visible columns it covers. A closed strip may draw one event as several
/// pieces in its last row, each with its own `firstColumn`.
public struct TimeGridAllDaySegment<Key: Hashable & Sendable>: Hashable, Sendable {
    public var key: Key
    public var row: Int
    public var firstColumn: Int
    public var columnCount: Int
    /// The event starts before the first visible column or ends after the last, so that end is drawn flat.
    public var continuesBefore: Bool
    public var continuesAfter: Bool
}

/// The all-day strip: up to three rows, then "+N more" per column until the user opens it (D4).
public struct TimeGridAllDay<Key: Hashable & Sendable>: Hashable, Sendable {
    /// The bars drawn in the strip's current state.
    public var segments: [TimeGridAllDaySegment<Key>]
    /// Every row the bars need.
    public var rowCount: Int
    /// The rows the strip is tall: every row when open or when three are enough, else three (two of bars and a last
    /// row of bars and "+N more").
    public var visibleRowCount: Int
    /// Hidden bars per column index, only while the strip is closed and needs more than three rows.
    public var hiddenCounts: [Int: Int]
    public var isOpen: Bool

    /// Whether the strip has more rows than it shows closed, so it offers "+N more" and opening. A bar in row 3 or
    /// lower shares its first column with the bar its row 2 conflicted with, so a closed strip that needs more than
    /// three rows always hides at least one bar.
    public var canOpen: Bool { rowCount > TimeGridLayout<Key>.allDayRowLimit }

    public func moreLabel(column: Int) -> String? {
        guard let count = hiddenCounts[column], count > 0 else { return nil }
        return "+\(count) more"
    }
}

/// Day and Week grid layout (CD 2.2, D4, D28): wall-clock placement through `TimeGridRules`, overlap clusters side by
/// side with each event expanding into free columns, a 22 pt minimum block, events across midnight split over their
/// days, the 60 pt minimum readable column with "+N more" beyond it, and all-day packing.
public struct TimeGridLayout<Key: Hashable & Sendable>: Equatable, Sendable {
    /// ⌘+ and ⌘− step through these hour heights; 48 is the default (U11).
    public static var hourHeights: [CGFloat] { [32, 40, 48, 64, 80, 96] }
    public static var defaultHourHeight: CGFloat { 48 }
    public static var minimumBlockHeight: CGFloat { 22 }
    /// No event column is narrower than this: the stripe, padding and about seven characters (D28).
    public static var minimumColumnWidth: CGFloat { 60 }
    /// Blocks sit 1 pt inside their column's edges so neighbors read as separate (D5).
    public static var blockInset: CGFloat { 1 }
    public static var allDayRowLimit: Int { 3 }
    /// One listed event in a dense cluster's list block: a caption line and its padding (issue #201).
    public static var listRowHeight: CGFloat { 18 }
    /// The list block's padding above its first row and below its last.
    public static var listPadding: CGFloat { 2 }

    public let hourHeight: CGFloat
    public let dayWidth: CGFloat
    public let days: [TimeGridDay<Key>]
    public let allDay: TimeGridAllDay<Key>

    /// Every day is 24 rows tall, a 23 or 25-hour day included (rule a).
    public var dayHeight: CGFloat { hourHeight * 24 }

    /// Lays out `items` over `days` (each a day start in `calendar`'s zone, in column order; a 5-day week passes
    /// weekdays only). `dayWidth` is one day's event area.
    public init(
        items: [TimeGridItem<Key>], days: [Date], calendar: Calendar, rules: TimeGridRules,
        hourHeight: CGFloat = TimeGridLayout.defaultHourHeight, dayWidth: CGFloat, allDayOpen: Bool = false
    ) {
        self.hourHeight = hourHeight
        self.dayWidth = dayWidth
        let timed = items.enumerated().filter { !$0.element.isAllDay }
        self.days = days.map { day in
            var pieces: [Piece] = []
            for (order, item) in timed {
                guard let minutes = rules.minuteSpan(item.start, item.end, day, calendar) else { continue }
                pieces.append(Piece(key: item.key, order: order, minutes: minutes))
            }
            return Self.layoutDay(day, pieces, hourHeight: hourHeight, dayWidth: dayWidth)
        }
        allDay = Self.layoutAllDay(
            items.filter(\.isAllDay), days: days, calendar: calendar, rules: rules, isOpen: allDayOpen)
    }

    private struct Piece {
        var key: Key
        var order: Int
        var minutes: ClosedRange<Double>
        /// The bottom the block draws to, at least the minimum height, so a short event's neighbor steps right.
        var drawnBottom: Double = 0
        var column = 0
    }

    private static func layoutDay(_ day: Date, _ input: [Piece], hourHeight: CGFloat, dayWidth: CGFloat)
        -> TimeGridDay<Key>
    {
        let minimumMinutes = Double(minimumBlockHeight / hourHeight * 60)
        let pieces = input.map { piece -> Piece in
            var piece = piece
            piece.drawnBottom = max(piece.minutes.upperBound, piece.minutes.lowerBound + minimumMinutes)
            return piece
        }.sorted(by: startThenLonger)
        var blocks: [TimeGridBlock<Key>] = []
        var more: [TimeGridMore<Key>] = []
        var cluster: [Piece] = []
        var clusterBottom = -Double.infinity
        func flush() {
            guard !cluster.isEmpty else { return }
            let (clusterBlocks, clusterMore) = layoutCluster(cluster, hourHeight: hourHeight, dayWidth: dayWidth)
            blocks += clusterBlocks
            more += clusterMore
            cluster = []
        }
        for piece in pieces {
            if piece.minutes.lowerBound >= clusterBottom { flush() }
            cluster.append(piece)
            clusterBottom = cluster.count == 1 ? piece.drawnBottom : max(clusterBottom, piece.drawnBottom)
        }
        flush()
        return TimeGridDay(date: day, blocks: blocks, more: more)
    }

    /// Events by start, then longer first, then input order (D28's choice of which events stay drawn).
    private static func startThenLonger(_ lhs: Piece, _ rhs: Piece) -> Bool {
        if lhs.minutes.lowerBound != rhs.minutes.lowerBound { return lhs.minutes.lowerBound < rhs.minutes.lowerBound }
        let lhsLength = lhs.minutes.upperBound - lhs.minutes.lowerBound
        let rhsLength = rhs.minutes.upperBound - rhs.minutes.lowerBound
        if lhsLength != rhsLength { return lhsLength > rhsLength }
        return lhs.order < rhs.order
    }

    private static func overlaps(_ lhs: Piece, _ rhs: Piece) -> Bool {
        lhs.minutes.lowerBound < rhs.drawnBottom && rhs.minutes.lowerBound < lhs.drawnBottom
    }

    private static func layoutCluster(_ input: [Piece], hourHeight: CGFloat, dayWidth: CGFloat)
        -> ([TimeGridBlock<Key>], [TimeGridMore<Key>])
    {
        // Greedy columns: each event takes the first column whose last event has ended.
        var pieces = input
        var columnBottoms: [Double] = []
        for index in pieces.indices {
            if let free = columnBottoms.firstIndex(where: { $0 <= pieces[index].minutes.lowerBound }) {
                pieces[index].column = free
                columnBottoms[free] = pieces[index].drawnBottom
            } else {
                pieces[index].column = columnBottoms.count
                columnBottoms.append(pieces[index].drawnBottom)
            }
        }
        let needed = columnBottoms.count
        let fit = max(1, Int((dayWidth / minimumColumnWidth).rounded(.down)))
        let columnCount = min(needed, fit)
        // With more columns than fit, the last readable column becomes the list block for the rest.
        let eventColumns = needed > fit ? fit - 1 : needed
        let columnWidth = dayWidth / CGFloat(columnCount)
        let kept = pieces.filter { $0.column < eventColumns }
        let hidden = pieces.filter { $0.column >= eventColumns }

        let blocks = kept.map { piece -> TimeGridBlock<Key> in
            var span = 1
            while piece.column + span < eventColumns,
                !kept.contains(where: { $0.column == piece.column + span && overlaps($0, piece) })
            {
                span += 1
            }
            return TimeGridBlock(
                key: piece.key, minutes: piece.minutes,
                frame: frame(
                    column: piece.column, span: span, columnWidth: columnWidth, top: piece.minutes.lowerBound,
                    bottom: piece.minutes.upperBound, hourHeight: hourHeight),
                column: piece.column, columnSpan: span, columnCount: columnCount)
        }

        // One "+N more" block per run of overlapping hidden events, over their span.
        var more: [TimeGridMore<Key>] = []
        let clusterKeys = pieces.map(\.key)
        var run: [Piece] = []
        var runBottom = -Double.infinity
        func flushRun() {
            guard let first = run.first else { return }
            let top = first.minutes.lowerBound
            let bottom = run.map(\.minutes.upperBound).max() ?? top
            let blockFrame = frame(
                column: eventColumns, span: 1, columnWidth: columnWidth, top: top, bottom: bottom,
                hourHeight: hourHeight)
            // Every hidden event that fits gets a row; "+N more" takes the last row only for the rest.
            let capacity = TimeGridMore<Key>.capacity(height: blockFrame.height)
            let rows = run.count <= capacity ? run.count : capacity - 1
            more.append(
                TimeGridMore(
                    hidden: run.map(\.key), rows: run.prefix(rows).map(\.key), cluster: clusterKeys,
                    minutes: top...max(top, bottom), frame: blockFrame))
            run = []
        }
        for piece in hidden.sorted(by: startThenLonger) {
            if piece.minutes.lowerBound >= runBottom { flushRun() }
            run.append(piece)
            runBottom = run.count == 1 ? piece.drawnBottom : max(runBottom, piece.drawnBottom)
        }
        flushRun()
        return (blocks, more)
    }

    private static func frame(
        column: Int, span: Int, columnWidth: CGFloat, top: Double, bottom: Double, hourHeight: CGFloat
    ) -> CGRect {
        let dayHeight = hourHeight * 24
        let height = min(dayHeight, max(CGFloat(bottom - top) / 60 * hourHeight, minimumBlockHeight))
        // A late short event keeps its minimum height by starting higher, never by running past midnight.
        let y = min(CGFloat(top) / 60 * hourHeight, dayHeight - height)
        return CGRect(
            x: CGFloat(column) * columnWidth + blockInset, y: y,
            width: max(0, CGFloat(span) * columnWidth - 2 * blockInset), height: height)
    }

    private struct Bar {
        var key: Key
        var order: Int
        var first: Int
        var last: Int
        var continuesBefore: Bool
        var continuesAfter: Bool
    }

    private static func layoutAllDay(
        _ items: [TimeGridItem<Key>], days: [Date], calendar: Calendar, rules: TimeGridRules, isOpen: Bool
    ) -> TimeGridAllDay<Key> {
        var bars: [Bar] = []
        for (order, item) in items.enumerated() {
            let span = rules.allDaySpan(item.start, item.end, calendar)
            let firstDay = calendar.startOfDay(for: span.firstDay)
            guard let lastDay = calendar.date(byAdding: .day, value: span.dayCount - 1, to: firstDay) else { continue }
            let covered = days.indices.filter { index in
                let day = calendar.startOfDay(for: days[index])
                return day >= firstDay && day <= lastDay
            }
            guard let first = covered.first, let last = covered.last else { continue }
            bars.append(
                Bar(
                    key: item.key, order: order, first: first, last: last,
                    continuesBefore: firstDay < calendar.startOfDay(for: days[first]),
                    continuesAfter: lastDay > calendar.startOfDay(for: days[last])))
        }
        bars.sort { lhs, rhs in
            if lhs.first != rhs.first { return lhs.first < rhs.first }
            if lhs.last - lhs.first != rhs.last - rhs.first { return lhs.last - lhs.first > rhs.last - rhs.first }
            return lhs.order < rhs.order
        }
        var rows: [[ClosedRange<Int>]] = []
        var segments: [TimeGridAllDaySegment<Key>] = []
        for bar in bars {
            let range = bar.first...bar.last
            let row = rows.firstIndex { $0.allSatisfy { !$0.overlaps(range) } } ?? rows.count
            if row == rows.count { rows.append([]) }
            rows[row].append(range)
            segments.append(
                TimeGridAllDaySegment(
                    key: bar.key, row: row, firstColumn: bar.first, columnCount: bar.last - bar.first + 1,
                    continuesBefore: bar.continuesBefore, continuesAfter: bar.continuesAfter))
        }
        let rowCount = rows.count
        guard rowCount > allDayRowLimit, !isOpen else {
            return TimeGridAllDay(
                segments: segments, rowCount: rowCount, visibleRowCount: rowCount, hiddenCounts: [:], isOpen: isOpen)
        }
        // Closed: rows 0 and 1 as packed. In the last row each column shows the one bar that is its only bar from
        // row 2 down, or "+N more" when it has two or more (SHOW WHAT FITS, issue #201). A bar from row 2 down is
        // drawn in the last row over every run of columns where it is alone, so a column never hides a bar that
        // would fit in its place.
        let lastRow = allDayRowLimit - 1
        var lower: [Int: Int] = [:]
        for segment in segments where segment.row >= lastRow {
            for column in segment.firstColumn..<(segment.firstColumn + segment.columnCount) {
                lower[column, default: 0] += 1
            }
        }
        var shown: [TimeGridAllDaySegment<Key>] = []
        var hiddenCounts: [Int: Int] = [:]
        for segment in segments {
            guard segment.row >= lastRow else {
                shown.append(segment)
                continue
            }
            let end = segment.firstColumn + segment.columnCount
            var column = segment.firstColumn
            while column < end {
                guard lower[column] == 1 else {
                    hiddenCounts[column, default: 0] += 1
                    column += 1
                    continue
                }
                var last = column
                while last + 1 < end, lower[last + 1] == 1 { last += 1 }
                var piece = segment
                piece.row = lastRow
                piece.firstColumn = column
                piece.columnCount = last - column + 1
                // A piece cut beside a "+N more" column is drawn flat on that side, as the event goes on there.
                piece.continuesBefore = segment.continuesBefore || column > segment.firstColumn
                piece.continuesAfter = segment.continuesAfter || last < end - 1
                shown.append(piece)
                column = last + 1
            }
        }
        return TimeGridAllDay(
            segments: shown, rowCount: rowCount, visibleRowCount: allDayRowLimit, hiddenCounts: hiddenCounts,
            isOpen: false)
    }
}
