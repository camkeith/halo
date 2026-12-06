import AppKit
import CoreGraphics
import Foundation

/// Screen facts the island geometry needs (add-notch-island design.md 4.1). Tests pass fixtures; live code
/// builds one from `NSScreen` fields without reading `frame.midX`.
public struct NotchScreenMetrics: Sendable, Equatable {
    /// Full screen frame in AppKit coordinates (origin bottom-left).
    public var frame: CGRect
    /// Visible frame (excludes the menu bar strip when one is shown).
    public var visibleFrame: CGRect
    /// Top safe-area inset (notch height H).
    public var safeAreaTop: CGFloat
    /// Left and right auxiliary top areas; both required for a notch.
    public var auxiliaryTopLeft: CGRect?
    public var auxiliaryTopRight: CGRect?

    public init(
        frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat, auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
    }
}

/// Pure notch geometry for one display (add-notch-island design.md 4.1).
public struct NotchGeometry: Sendable, Equatable {
    public var n: CGFloat
    public var h: CGFloat
    public var m: CGFloat
    /// Effective menu-bar strip height: `m` when visible, else `h + 2` (auto-hiding / no menu bar).
    public var mStar: CGFloat
    /// Camera housing in screen coordinates with origin at the top-left of the screen frame.
    public var housing: CGRect
    public var markSize: CGFloat
    /// True when H >= 20 and both auxiliary areas were present (model allowlist is separate, task 5.5).
    public var allowsIsland: Bool
    /// True when the menu bar is treated as auto-hiding (`m < h`), so open is click-only and peek clamps to H + 2.
    public var menuBarAutoHides: Bool

    public var centreX: CGFloat { housing.midX }

    public static let minimumHeight: CGFloat = 20

    public init(
        n: CGFloat, h: CGFloat, m: CGFloat, mStar: CGFloat, housing: CGRect, markSize: CGFloat,
        allowsIsland: Bool, menuBarAutoHides: Bool
    ) {
        self.n = n
        self.h = h
        self.m = m
        self.mStar = mStar
        self.housing = housing
        self.markSize = markSize
        self.allowsIsland = allowsIsland
        self.menuBarAutoHides = menuBarAutoHides
    }

    /// Builds geometry from screen metrics. Returns nil when either auxiliary area is missing.
    public static func make(_ screen: NotchScreenMetrics) -> NotchGeometry? {
        guard let left = screen.auxiliaryTopLeft, let right = screen.auxiliaryTopRight else { return nil }
        let n = right.minX - left.maxX
        guard n > 0 else { return nil }
        let h = screen.safeAreaTop
        let m = screen.frame.maxY - screen.visibleFrame.maxY
        let autoHides = m < h
        let mStar = autoHides ? h + 2 : m
        let housing = CGRect(x: left.maxX, y: 0, width: n, height: h)
        let mark = min(18, max(14, h - 12))
        return NotchGeometry(
            n: n, h: h, m: m, mStar: mStar, housing: housing, markSize: mark,
            allowsIsland: h >= minimumHeight, menuBarAutoHides: autoHides)
    }

    /// Peek lip height under the neck, clamped so it never passes the menu-bar strip.
    public var peekDrop: CGFloat { min(HaloTokens.Island.peek, max(0, mStar - h)) }

    /// Live geometry for one screen. Nil when that screen has no auxiliary areas.
    @MainActor public static func live(screen: NSScreen) -> NotchGeometry? {
        make(
            NotchScreenMetrics(
                frame: screen.frame, visibleFrame: screen.visibleFrame,
                safeAreaTop: screen.safeAreaInsets.top,
                auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                auxiliaryTopRight: screen.auxiliaryTopRightArea))
    }
}
