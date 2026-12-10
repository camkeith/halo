import CoreGraphics
import SwiftUI

/// The picker's motion as values (add-date-picker D8, D12, QUIET MOTION), so the Reduce Motion choice is tested.
/// Nothing in the picker animates while idle.
public enum DatePickerMotion {
    /// A month change: the days slide 12 pt toward the direction of travel and cross-fade over `snap` with no
    /// overshoot, or, under Reduce Motion, change opacity over `reduceMotionFade` with no slide.
    public struct MonthChange: Equatable, Sendable {
        public let duration: Double
        /// How far the days travel; 0 is a fade only.
        public let slide: CGFloat

        public var animation: Animation {
            slide == 0 ? .linear(duration: duration) : .snappy(duration: duration, extraBounce: 0)
        }
    }

    /// The quiet hover fill: in over 110 ms, out over 160 ms.
    public struct Hover: Equatable, Sendable {
        public let fadeIn: Double
        public let fadeOut: Double

        public func animation(hovering: Bool) -> Animation {
            .easeOut(duration: hovering ? fadeIn : fadeOut)
        }
    }

    public static func monthChange(reduceMotion: Bool) -> MonthChange {
        reduceMotion
            ? MonthChange(duration: HaloTokens.Motion.reduceMotionFade, slide: 0)
            : MonthChange(duration: HaloTokens.Motion.snap, slide: 12)
    }

    /// nil under Reduce Motion: the fill changes at once.
    public static func hover(reduceMotion: Bool) -> Hover? {
        reduceMotion ? nil : Hover(fadeIn: 0.11, fadeOut: HaloTokens.Motion.detent)
    }
}

/// The picker's fixed geometry (add-date-picker D6, D8, D12). The popover's content size is fixed per mode and set
/// before it opens, so paging, typing, previews and errors never resize it.
public enum DatePickerLayout {
    public static let cellWidth: CGFloat = 36
    public static let cellHeight: CGFloat = 32
    public static let rows = 6
    public static let columns = 7
    /// Every mode's popover width.
    public static let width: CGFloat = 312
    /// The content's side and top inset.
    public static let inset: CGFloat = 20
    /// The field's minimum height; it grows when its words wrap.
    public static let fieldMinHeight: CGFloat = 28

    // Parts, top to bottom. Each one has a fixed height, so the sum is the content height.
    public static let typedLineHeight: CGFloat = 28
    /// One line under the typed field. Empty until a preview or error shows, so it stays short.
    public static let previewHeight: CGFloat = 16
    /// Chips wrap to at most two rows at this width.
    public static let chipsHeight: CGFloat = 54
    /// The range's own line ("Dec 1 to 7 · 7 days"), range mode only.
    public static let rangeLineHeight: CGFloat = 18
    public static let headerHeight: CGFloat = 28
    public static let weekdayHeight: CGFloat = 18
    public static var gridHeight: CGFloat { cellHeight * CGFloat(rows) }
    /// The time row and its reserved error line, `.dateAndTime` only.
    public static let timeRowHeight: CGFloat = 28
    public static let timeErrorHeight: CGFloat = 16
    public static let footerHeight: CGFloat = 28
    /// The space between parts.
    public static let gap: CGFloat = 10

    /// The popover content's fixed height for a mode.
    public static func contentHeight(for mode: DatePickerState.Mode) -> CGFloat {
        var parts: [CGFloat] = [typedLineHeight, previewHeight, chipsHeight, headerHeight, weekdayHeight + gridHeight]
        switch mode {
        case .date: break
        case .dateAndTime: parts.append(timeRowHeight + timeErrorHeight)
        case .range: parts.insert(rangeLineHeight, at: 3)
        }
        parts.append(footerHeight)
        return inset * 2 + parts.reduce(0, +) + gap * CGFloat(parts.count - 1)
    }

    public static func contentSize(for mode: DatePickerState.Mode) -> CGSize {
        CGSize(width: width, height: contentHeight(for: mode))
    }
}
