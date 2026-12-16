import CoreGraphics
import Foundation

/// The appearance rules every calendar popover shares (add-calendar-views D12, D35). The system popover material runs
/// under the content, so the content draws no background of its own; every fill inside is an opaque token, never a
/// material. `increaseContrast` is an explicit input, read by the model from `NSWorkspace` (D12), so tests and the
/// Increase Contrast snapshots set it directly. Pure.
public struct PopoverStyle: Equatable, Sendable {
    /// A fill: an opaque token, or nothing. There is deliberately no material case (D35).
    public enum Fill: Equatable, Sendable {
        case none
        case token(ColorToken)
    }

    public let increaseContrast: Bool
    public let reduceMotion: Bool

    public init(increaseContrast: Bool, reduceMotion: Bool = false) {
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
    }

    /// The content's own background and its inner scroll view's: none, so the system material shows as one shape
    /// with the arrow (D12 Appearance).
    public var contentBackground: Fill { .none }

    /// The hidden-calendars list's body: an opaque `surface` (D35's fallback for this popover, issue #201). It opens
    /// over the header and the all-day strip, whose bold text read through the system's glass and made it look half
    /// faded.
    public var hiddenCalendarsBackground: Fill { .token(HaloTokens.Color.surface) }
    public var scrollBackground: Fill { .none }

    /// Separators between rows and sections: `rule`, or `border` with Increase Contrast.
    public var separator: ColorToken { increaseContrast ? HaloTokens.Color.border : HaloTokens.Color.rule }

    /// A calendar swatch's ring: none, or a 1 pt `border` ring with Increase Contrast.
    public var swatchRing: ColorToken? { increaseContrast ? HaloTokens.Color.border : nil }
    public var swatchRingWidth: CGFloat { increaseContrast ? 1 : 0 }

    /// The system popover border shows with Increase Contrast (add-date-picker D6).
    public var showsSystemBorder: Bool { increaseContrast }

    /// Skeleton lines while a detail loads: `sunken`, or `border` at 40 percent with Increase Contrast.
    public var skeleton: (token: ColorToken, opacity: Double) {
        increaseContrast ? (HaloTokens.Color.border, 0.4) : (HaloTokens.Color.sunken, 1)
    }

    /// A clickable row or plain button (Open in Calendar): the `sunken` fill step on hover, the `selection` fill when
    /// selected (selection wins over hover so the two stay distinct), nothing at rest or disabled.
    public func rowFill(hovered: Bool, selected: Bool = false, enabled: Bool = true) -> Fill {
        guard enabled else { return .none }
        if selected { return .token(HaloTokens.Color.selection) }
        return hovered ? .token(HaloTokens.Color.sunken) : .none
    }

    /// A link: ink-2 at rest, ink on hover.
    public func linkInk(hovered: Bool) -> ColorToken { hovered ? HaloTokens.Color.ink : HaloTokens.Color.ink2 }

    /// Hover fades in over about 110 ms and out over 160 ms; Reduce Motion makes both instant (HOVER STATES).
    public var hoverIn: Double { reduceMotion ? 0 : 0.11 }
    public var hoverOut: Double { reduceMotion ? 0 : HaloTokens.Motion.detent }

    /// Content changes (a live update, a re-anchor) crossfade over 120 ms in every mode (D12).
    public var contentFade: Double { HaloTokens.Motion.reduceMotionFade }

    /// The title: SF Pro 17 semibold in every state (ux M1).
    public static let titleSize: CGFloat = 17
    public static let titleWeightIsSemibold = true

    /// Fixed widths per popover kind (D12), so content never changes width.
    public enum Width {
        public static let event: CGFloat = 320
        public static let haloItem: CGFloat = 320
        public static let overflow: CGFloat = 320
        public static let hiddenCalendars: CGFloat = 280
    }

    /// The maximum popover height on a screen whose visible frame is `visibleHeight` tall (D12).
    public static func maximumHeight(visibleHeight: CGFloat) -> CGFloat { min(visibleHeight - 24, 640) }
}
