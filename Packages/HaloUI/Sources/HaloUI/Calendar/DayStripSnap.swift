import CoreGraphics
import Foundation

/// Where the day strip settles when the fingers lift (D27): the nearest unit boundary below the flick threshold;
/// above it, the boundary nearest to the projected resting place, at least one unit in the flick's direction and
/// never more than 14 days from where the gesture began.
public enum DayStripSnap {
    /// Points per second; tuned in the QA pass and recorded in design.md.
    public static var flickThreshold: CGFloat { 300 }
    /// The system's normal scroll deceleration per millisecond; the projection is `velocity * rate / (1 - rate) /
    /// 1000`.
    public static var decelerationRate: CGFloat { 0.998 }
    /// The prefetch on each side (D9): a flick never carries past it.
    public static var maxDays: Int { 14 }

    /// A snap unit in columns: a day, or a week from the first weekday (the weekdays in a 5-day Week). `phase` is a
    /// column where a unit starts.
    public struct Unit: Equatable, Sendable {
        public var columns: Int
        public var phase: Int

        public init(columns: Int, phase: Int) {
            self.columns = columns
            self.phase = phase
        }

        public static let day = Unit(columns: 1, phase: 0)
    }

    /// The unit for a view: always a day in Day view; in Week, a day, or the week from `firstWeekday` when Settings ›
    /// Calendar › Swipe moves by is Week.
    public static func unit(dayView: Bool, swipeByWeek: Bool, window: DayStripWindow, firstWeekday: Int) -> Unit {
        guard !dayView, swipeByWeek else { return .day }
        guard !window.weekdaysOnly else { return Unit(columns: 5, phase: 0) }
        let calendar = window.calendar
        let back = (calendar.component(.weekday, from: window.base) - firstWeekday + 7) % 7
        let start = calendar.date(byAdding: .day, value: -back, to: window.base) ?? window.base
        let column = window.column(of: start)
        return Unit(columns: 7, phase: ((column % 7) + 7) % 7)
    }

    /// The most columns a settle may move from the gesture's start: 14 days, or the weekdays in them.
    public static func maxColumns(weekdaysOnly: Bool) -> Int { weekdaysOnly ? maxDays / 7 * 5 : maxDays }

    /// The settle target, as a horizontal offset (column 0 at 0). `origin` is the offset when the gesture began;
    /// `offset` where the strip is (under Reduce Motion, where the gesture would have put it, since the strip does
    /// not follow the fingers); `velocity` in points per second, positive toward later days.
    public static func target(
        origin: CGFloat, offset: CGFloat, velocity: CGFloat, columnWidth: CGFloat, unit: Unit, maxColumns: Int,
        reduceMotion: Bool
    ) -> CGFloat {
        let size = CGFloat(unit.columns)
        let phase = CGFloat(unit.phase)
        let start = origin / columnWidth
        let current = offset / columnWidth
        func nearest(_ x: CGFloat) -> CGFloat { phase + ((x - phase) / size).rounded() * size }
        func above(_ x: CGFloat) -> CGFloat { phase + (((x - phase) / size).rounded(.down) + 1) * size }
        func below(_ x: CGFloat) -> CGFloat { phase + (((x - phase) / size).rounded(.up) - 1) * size }

        var target = nearest(current)
        let isFlick = abs(velocity) >= flickThreshold
        if isFlick {
            let projected = current + velocity * decelerationRate / (1 - decelerationRate) / 1000 / columnWidth
            target = nearest(projected)
        }
        // A flick, or any gesture under Reduce Motion, moves at least one unit in its direction.
        let moved = current - start
        let direction: CGFloat =
            isFlick ? (velocity > 0 ? 1 : -1) : reduceMotion && abs(moved) > 0.001 ? (moved > 0 ? 1 : -1) : 0
        let reference = reduceMotion ? start : current
        if direction > 0 { target = max(target, above(reference)) }
        if direction < 0 { target = min(target, below(reference)) }
        // Never past the prefetched days.
        let limit = CGFloat(maxColumns)
        if target - start > limit { target = below(start + limit + 0.001) }
        if start - target > limit { target = above(start - limit - 0.001) }
        return target * columnWidth
    }
}
