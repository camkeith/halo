import AppKit
import CoreGraphics
import Foundation

/// The notch inputs for one built-in screen, read at runtime and never per model (improve-notch-island D4,
/// report 17 §2.1). Report 17's symbols map to these properties: N `n`, H `h`, M `m`, T `t`, cx `cx`, s `scale`.
/// The notch is taken from the auxiliary widths and the global frame, so the axis is right whether macOS
/// reports the auxiliary rects in global or screen-local coordinates (report 17 correction 1).
public struct NotchMetrics: Sendable, Equatable {
    /// The screen's global frame (AppKit coordinates, origin bottom-left).
    public var frame: CGRect
    /// The screen's visible frame; its top is the menu bar's lower edge when the menu bar shows.
    public var visibleFrame: CGRect
    /// `auxiliaryTopLeftArea.width` (Lw).
    public var leftAuxWidth: CGFloat
    /// `auxiliaryTopRightArea.width` (Rw).
    public var rightAuxWidth: CGFloat
    /// The auxiliary areas' height, compared with `safeTop` by the detection test.
    public var auxHeight: CGFloat
    /// `safeAreaInsets.top`, the notch height H.
    public var safeTop: CGFloat
    /// `backingScaleFactor`; shape lengths snap to 1 / scale.
    public var scale: CGFloat

    public init(
        frame: CGRect, visibleFrame: CGRect, leftAuxWidth: CGFloat, rightAuxWidth: CGFloat, auxHeight: CGFloat,
        safeTop: CGFloat, scale: CGFloat
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.leftAuxWidth = leftAuxWidth
        self.rightAuxWidth = rightAuxWidth
        self.auxHeight = auxHeight
        self.safeTop = safeTop
        self.scale = scale
    }

    /// The smallest notch height Halo draws around (report 17 §2.1).
    public static let minimumHeight: CGFloat = 20

    /// Notch width N = frame width − Lw − Rw.
    public var n: CGFloat { frame.width - leftAuxWidth - rightAuxWidth }
    /// Notch axis cx = frame minX + Lw + N/2, in global coordinates.
    public var cx: CGFloat { frame.minX + leftAuxWidth + n / 2 }
    /// The screen's top edge in global coordinates.
    public var top: CGFloat { frame.maxY }
    /// Notch height H.
    public var h: CGFloat { safeTop }
    /// Menu bar height M; 0 when the menu bar hides.
    public var m: CGFloat { max(0, frame.maxY - visibleFrame.maxY) }
    /// Content top T = max(H, M).
    public var t: CGFloat { max(h, m) }
    /// The deepest allowed silhouette: min(`island.depthCap`, floor(frame height / 4)) (report 17 correction 7).
    public var dcap: CGFloat { min(HaloTokens.Island.depthCap, (frame.height / 4).rounded(.down)) }
    /// The camera housing in global coordinates.
    public var housing: CGRect { CGRect(x: cx - n / 2, y: top - h, width: n, height: h) }

    /// The runtime notch test of D3 without the model clause: N > 0, H ≥ 20 and H matches the auxiliary
    /// height within 0.5 pt. The built-in and both-auxiliary-areas clauses are `live(_:)`'s, and the
    /// system-island deny list is `SurfaceSelector`'s.
    public var allowsIsland: Bool {
        n > 0 && h >= Self.minimumHeight && abs(h - auxHeight) <= 0.5
    }

    /// Builds metrics from raw screen fields. Nil when either auxiliary area is nil (no notch, or mirroring).
    public static func make(
        frame: CGRect, visibleFrame: CGRect, safeTop: CGFloat, scale: CGFloat, auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?
    ) -> NotchMetrics? {
        guard let left = auxiliaryTopLeft, let right = auxiliaryTopRight else { return nil }
        return NotchMetrics(
            frame: frame, visibleFrame: visibleFrame, leftAuxWidth: left.width, rightAuxWidth: right.width,
            auxHeight: max(left.height, right.height), safeTop: safeTop, scale: scale)
    }

    /// Live metrics for one screen. Nil when the screen is not built in (`CGDisplayIsBuiltin`) or either
    /// auxiliary area is nil. Cheap in-process reads; callers recompute on screen parameter, wake and Space
    /// changes, never per frame.
    @MainActor public static func live(_ screen: NSScreen) -> NotchMetrics? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber,
            CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
        else { return nil }
        return make(
            frame: screen.frame, visibleFrame: screen.visibleFrame, safeTop: screen.safeAreaInsets.top,
            scale: screen.backingScaleFactor, auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea)
    }

    /// Numbers for tests, snapshots and the Debug fixtures, so they need no `NSScreen`.
    public struct Fixture: Sendable, Equatable {
        public var origin: CGPoint
        public var size: CGSize
        public var leftAuxWidth: CGFloat
        public var rightAuxWidth: CGFloat
        public var h: CGFloat
        public var auxHeight: CGFloat
        /// The menu bar height M (the visible frame's top is `size.height − m` above the origin).
        public var m: CGFloat
        public var scale: CGFloat

        public init(
            origin: CGPoint = .zero, size: CGSize, leftAuxWidth: CGFloat, rightAuxWidth: CGFloat, h: CGFloat,
            auxHeight: CGFloat? = nil, m: CGFloat, scale: CGFloat = 2
        ) {
            self.origin = origin
            self.size = size
            self.leftAuxWidth = leftAuxWidth
            self.rightAuxWidth = rightAuxWidth
            self.h = h
            self.auxHeight = auxHeight ?? h
            self.m = m
            self.scale = scale
        }
    }

    public init(fixture: Fixture) {
        let frame = CGRect(origin: fixture.origin, size: fixture.size)
        let visible = CGRect(
            x: frame.minX, y: frame.minY, width: frame.width, height: max(0, frame.height - fixture.m))
        self.init(
            frame: frame, visibleFrame: visible, leftAuxWidth: fixture.leftAuxWidth,
            rightAuxWidth: fixture.rightAuxWidth, auxHeight: fixture.auxHeight, safeTop: fixture.h,
            scale: fixture.scale)
    }

    /// This Mac, measured 2026-12-07: 1728 × 1117 pt at 2x, auxiliary widths 771 and 772, H 32, visible
    /// frame top 1083 (N 185, cx 863.5, M 34, T 34, dcap 279).
    public static let thisMac = NotchMetrics(
        fixture: Fixture(size: CGSize(width: 1728, height: 1117), leftAuxWidth: 771, rightAuxWidth: 772, h: 32, m: 34))
}
