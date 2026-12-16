import CoreGraphics

/// The all-day strip's row heights (issue #201, owner rule NO TRUNCATION WHERE SPACE ALLOWS): a row is as tall as its
/// tallest bar's title needs when it wraps at word boundaries, up to `maxTitleLines`, so a title is cut only when that
/// many lines cannot hold it. A row whose titles all fit one line keeps the one-line height.
public struct AllDayRowHeights: Equatable, Sendable {
    /// The most lines an all-day title wraps over before it is cut at a word with an ellipsis.
    public static var maxTitleLines: Int { 3 }
    /// The bar sits 1 pt inside its row at the top and bottom.
    public static var barGap: CGFloat { 2 }

    public let heights: [CGFloat]

    /// `titleLines[row]` is the most lines any bar in that row needs; `baseHeight` is a one-line row.
    public init(titleLines: [Int], baseHeight: CGFloat, lineHeight: CGFloat) {
        heights = titleLines.map { lines in
            let lines = min(max(lines, 1), Self.maxTitleLines)
            guard lines > 1 else { return baseHeight }
            return max(baseHeight, Self.barGap + 2 * EventBlockText.verticalInset + CGFloat(lines) * lineHeight)
        }
    }

    /// The rows of `allDay` as drawn: each bar's title wrapped at its bar's text width.
    public init<Key: Hashable & Sendable>(
        _ allDay: TimeGridAllDay<Key>, barWidth: (TimeGridAllDaySegment<Key>) -> CGFloat, title: (Key) -> String?,
        baseHeight: CGFloat, measure: some EventBlockTextMeasuring
    ) {
        var lines = Array(repeating: 1, count: allDay.visibleRowCount)
        for segment in allDay.segments where lines.indices.contains(segment.row) {
            guard let text = title(segment.key) else { continue }
            let width = max(1, barWidth(segment) - EventBlockText.leadingInset - EventBlockText.trailingInset)
            let needed = EventBlockText.wrap(text, width: width, role: .title, measure: measure).count
            lines[segment.row] = max(lines[segment.row], needed)
        }
        self.init(titleLines: lines, baseHeight: baseHeight, lineHeight: measure.lineHeight(of: .title))
    }

    /// The top of `row`, from the strip's top.
    public func offset(ofRow row: Int) -> CGFloat { heights.prefix(max(0, row)).reduce(0, +) }

    public func height(ofRow row: Int) -> CGFloat { heights.indices.contains(row) ? heights[row] : 0 }

    /// The bar's height in `row`.
    public func barHeight(ofRow row: Int) -> CGFloat { max(0, height(ofRow: row) - Self.barGap) }

    public var total: CGFloat { heights.reduce(0, +) }
}
