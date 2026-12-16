import AppKit

/// Where a calendar popover's arrow sits relative to its anchor (D12). The calendar runs left to right in every locale
/// Halo ships, so leading is the left.
public enum PopoverEdge: Sendable, Equatable {
    case leading, trailing, below

    /// The `NSRectEdge` for `show(relativeTo:of:preferredEdge:)` in a view that is or is not flipped (review P8).
    public func rectEdge(flipped: Bool) -> NSRectEdge {
        switch self {
        case .leading: .minX
        case .trailing: .maxX
        case .below: flipped ? .maxY : .minY
        }
    }
}

/// What a popover points at, in the positioning view's coordinates (its bounds start at zero).
public enum PopoverAnchor: Sendable, Equatable {
    /// An event block: one rect, or a multi-day or all-day bar's segments, with the clicked one when it was clicked.
    case block(segments: [CGRect], clicked: Int?)
    /// A Month pill, a Month or cluster "+N more", or a dictation tick.
    case gridItem(CGRect)
    /// The period title, the hidden button or a sidebar row: always below, never clipped by the grid.
    case header(CGRect)
}

/// The pure placement of a calendar popover (D12, D32): the positioning rect clipped to the grid's visible area, the
/// semantic edge measured against the anchor screen's visible frame, and the maximum height.
public struct PopoverPlacement: Equatable, Sendable {
    /// Room the arrow needs beside the popover's width.
    public static var arrowRoom: CGFloat { 18 }
    /// A block taller than the visible grid anchors on a band this tall at the top of its visible part.
    public static var tallBlockBand: CGFloat { 44 }
    public static var maximumHeight: CGFloat { 640 }
    public static var screenMargin: CGFloat { 24 }
    /// A clipped anchor is never an empty rect, which AppKit would read as the whole view (review P1).
    public static var minimumStrip: CGSize { CGSize(width: 1, height: 8) }

    /// The positioning rect in the view's coordinates.
    public let rect: CGRect
    public let edge: PopoverEdge
    public let maxHeight: CGFloat
    /// The visible frame of the screen the anchor is on.
    public let screen: CGRect

    /// - Parameters:
    ///   - visibleRect: the clip view's visible rect in the view's coordinates.
    ///   - leadingInset: the pinned gutter's width over the grid.
    ///   - topInset: the pinned day header and all-day strip over the grid.
    ///   - viewOnScreen: the positioning view's bounds in screen coordinates.
    ///   - screens: every screen's visible frame.
    public init(
        anchor: PopoverAnchor, visibleRect: CGRect, leadingInset: CGFloat, topInset: CGFloat, isFlipped: Bool,
        viewOnScreen: CGRect, screens: [CGRect], popoverWidth: CGFloat
    ) {
        var area = visibleRect
        area.origin.x += leadingInset
        area.size.width = max(0, area.width - leadingInset)
        area.size.height = max(0, area.height - topInset)
        if isFlipped { area.origin.y += topInset }

        let rect: CGRect
        switch anchor {
        case .header(let frame):
            rect = frame
        case .gridItem(let frame):
            rect = Self.clamp(frame, to: area)
        case .block(let segments, let clicked):
            let segment =
                clicked.flatMap { segments.indices.contains($0) ? segments[$0] : nil }
                ?? segments.first { $0.intersects(area) } ?? segments.first ?? .zero
            var clipped = Self.clamp(segment, to: area)
            if segment.height > area.height, clipped.height > Self.tallBlockBand {
                // The band at the top of the visible part, so the arrow points at the title.
                let band = Self.tallBlockBand
                clipped = CGRect(
                    x: clipped.minX, y: isFlipped ? clipped.minY : clipped.maxY - band, width: clipped.width,
                    height: band)
            }
            rect = clipped
        }
        self.rect = rect

        let onScreen = CGRect(
            x: viewOnScreen.minX + rect.minX,
            y: isFlipped ? viewOnScreen.maxY - rect.maxY : viewOnScreen.minY + rect.minY, width: rect.width,
            height: rect.height)
        let middle = CGPoint(x: onScreen.midX, y: onScreen.midY)
        let screen =
            screens.first { $0.contains(middle) }
            ?? screens.max { Self.area($0.intersection(onScreen)) < Self.area($1.intersection(onScreen)) }
            ?? viewOnScreen
        self.screen = screen
        maxHeight = min(screen.height - Self.screenMargin, Self.maximumHeight)

        let needed = popoverWidth + Self.arrowRoom
        if case .header = anchor {
            edge = .below
        } else if screen.maxX - onScreen.maxX >= needed {
            edge = .trailing
        } else if onScreen.minX - screen.minX >= needed {
            edge = .leading
        } else {
            edge = .below
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }

    /// `frame` clipped to `area`; when little or nothing of it is visible, a strip of at least 1 by 8 pt at the
    /// visible edge nearest to it.
    static func clamp(_ frame: CGRect, to area: CGRect) -> CGRect {
        func span(_ low: CGFloat, _ high: CGFloat, _ areaLow: CGFloat, _ areaHigh: CGFloat, minimum: CGFloat)
            -> (CGFloat, CGFloat)
        {
            var start = max(low, areaLow)
            var end = min(high, areaHigh)
            if end - start < minimum {
                if high <= areaLow {
                    start = areaLow
                } else if low >= areaHigh {
                    start = areaHigh - minimum
                } else {
                    start = min(max(start, areaLow), areaHigh - minimum)
                }
                end = start + minimum
            }
            return (start, end - start)
        }
        let (x, width) = span(frame.minX, frame.maxX, area.minX, area.maxX, minimum: minimumStrip.width)
        let (y, height) = span(frame.minY, frame.maxY, area.minY, area.maxY, minimum: minimumStrip.height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
