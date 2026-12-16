import CoreGraphics

/// Calendar zoom (add-calendar-views D4, U11): the hour heights ⌘+ and ⌘− step through, and the pinch that steps
/// the same way.
public enum CalendarZoom {
    /// The height `steps` stops from `height`, clamped to the ends. A height off the list starts from the nearest.
    public static func hourHeight(from height: CGFloat, steps: Int) -> CGFloat {
        let heights = TimeGridLayout<String>.hourHeights
        let current =
            heights.firstIndex(of: height)
            ?? heights.indices.min { abs(heights[$0] - height) < abs(heights[$1] - height) } ?? 0
        return heights[min(max(current + steps, 0), heights.count - 1)]
    }

    /// The block and pill title size at a zoom step: 12, 13, 14 and 16 pt.
    public static func titleSize(forHourHeight height: CGFloat) -> CGFloat {
        EventBlockFontMeasure.titleSize(forHourHeight: height)
    }

    /// A pinch's accumulated magnification turned into steps: each 0.25 of magnification is one step.
    public struct Pinch: Sendable, Equatable {
        public static let threshold: CGFloat = 0.25
        private var pending: CGFloat = 0

        public init() {}

        /// Adds one magnify event's delta and returns the steps it completes (positive zooms in).
        public mutating func add(_ magnification: CGFloat) -> Int {
            pending += magnification
            let steps = Int((pending / Self.threshold).rounded(.towardZero))
            pending -= CGFloat(steps) * Self.threshold
            return steps
        }

        /// The gesture ended: a partial step is dropped.
        public mutating func end() { pending = 0 }
    }
}
