import CoreGraphics
import Foundation

/// The notch membrane (add-notch-membrane M2, M3, M6, M8, M10): as the pointer approaches the camera housing, the
/// lower edge swells toward it and the near side leans out. Pure; the owner-approved mockup's math (2026-12-14)
/// restated in shape-local coordinates: origin on the notch axis at the screen's top edge, x right, y down, the
/// housing `[−N/2, N/2] × [0, H]`.
public enum NotchMembrane {
    private typealias Island = HaloTokens.Island

    /// The lower edge's line segments in the membrane form of the path (48 elements in all).
    public static let edgeSegments = 40

    /// BASE = N/2 + overdraw: the housing's half width plus the 1 pt overdraw.
    public static func base(metrics: NotchMetrics) -> CGFloat { metrics.n / 2 + Island.overdraw }

    /// smoothstep(e) = e² (3 − 2e), e clamped to [0, 1].
    public static func smoothstep(_ value: CGFloat) -> CGFloat {
        let e = min(max(value, 0), 1)
        return e * e * (3 - 2 * e)
    }

    /// The distance from a shape-local point to the housing rectangle (0 inside it). A point off the built-in
    /// screen is infinitely far, so it has closeness 0 and is outside the band: a display arranged above the Mac
    /// gives negative y, which must never read as level with the housing (M2, review round 5 F1).
    public static func distance(_ point: CGPoint, metrics: NotchMetrics) -> CGFloat {
        guard onScreen(point, metrics: metrics) else { return .infinity }
        return hypot(max(abs(point.x) - metrics.n / 2, 0), max(point.y - metrics.h, 0))
    }

    /// True when a shape-local point lies on the built-in screen, as `NSMouseInRect` counts an unflipped rect: the
    /// top edge (y = 0, where the pointer rests against the housing) counts, the bottom and right edges do not.
    public static func onScreen(_ point: CGPoint, metrics: NotchMetrics) -> Bool {
        let x = metrics.cx + point.x
        let y = metrics.top - point.y
        let frame = metrics.frame
        return point.y >= 0 && y > frame.minY && x >= frame.minX && x < frame.maxX
    }

    /// True when a shape-local point is inside the approach band (closer than B to the housing).
    public static func inBand(_ point: CGPoint, metrics: NotchMetrics) -> Bool {
        distance(point, metrics: metrics) < Island.membraneBand
    }

    /// Closeness c = smoothstep(max(0, 1 − dist / B)): 0 at the band's edge and beyond, 1 at the housing (M3).
    public static func closeness(_ point: CGPoint, metrics: NotchMetrics) -> CGFloat {
        smoothstep(max(0, 1 - distance(point, metrics: metrics) / Island.membraneBand))
    }

    /// The below factor b = smoothstep((y − 0.4 H) / (0.8 H)): weak level with the housing, full from 1.2 H down.
    public static func below(y: CGFloat, metrics: NotchMetrics) -> CGFloat {
        smoothstep((y - Island.membraneRampStart * metrics.h) / (Island.membraneRampSpan * metrics.h))
    }

    /// The swell centre's limit L = BASE − 10 − 0.6 σ, so the bulge never runs into a bottom corner.
    public static func centreLimit(metrics: NotchMetrics) -> CGFloat {
        base(metrics: metrics) - Island.membraneCentreInset - Island.membraneCentreSigma * Island.membraneSigma
    }

    /// The membrane's zero shape: the housing plus the overdraw, with no ears, so ordering the hull in at the start
    /// of an approach shows nothing new. `swellX` keeps the last centre so a relaxing bulge does not slide.
    public static func zeroShape(metrics: NotchMetrics, swellX: CGFloat = 0) -> NotchShape {
        NotchShape(w: base(metrics: metrics), d: metrics.h, e: 0, r: Island.membraneCornerFrom, swellX: swellX)
    }

    /// The membrane's target for a shape-local pointer (M3). A sweep forces c to 0 (M5).
    public static func target(pointer: CGPoint, metrics: NotchMetrics, sweeping: Bool = false) -> NotchShape {
        let c = sweeping ? 0 : closeness(pointer, metrics: metrics)
        return target(closeness: c, pointer: pointer, metrics: metrics)
    }

    /// The shape for a given closeness at a pointer (M3); also used for the housing's c = 1 before Aware (M7).
    public static func target(closeness c: CGFloat, pointer: CGPoint, metrics: NotchMetrics) -> NotchShape {
        let limit = centreLimit(metrics: metrics)
        let centre = min(max(pointer.x, -limit), limit)
        guard c > 0 else { return zeroShape(metrics: metrics, swellX: centre) }
        let base = base(metrics: metrics)
        let floor = Island.membraneSwellFloor
        let amplitude = Island.membraneSwell * c * (floor + (1 - floor) * below(y: pointer.y, metrics: metrics))
        let side: CGFloat = pointer.x >= 0 ? 1 : -1
        return NotchShape(
            w: base + (Island.membraneLeanNear + Island.membraneLeanFar) / 2 * c,
            d: metrics.h,
            e: Island.ear * c,
            r: Island.membraneCornerFrom + (Island.wingRadius - Island.membraneCornerFrom) * c,
            tilt: side * (Island.membraneLeanNear - Island.membraneLeanFar) / 2 * c,
            swell: amplitude,
            swellX: centre)
    }

    /// The lower edge's y at x between the corner ends a and b (M3): d + A · t(x) · exp(−((x − X) / σ)²).
    public static func lowerEdge(x: CGFloat, from a: CGFloat, to b: CGFloat, d: CGFloat, shape: NotchShape) -> CGFloat {
        let amplitude = max(0, shape.swell)
        guard amplitude > 0, b > a else { return d }
        let taper = smoothstep(min(x - a, b - x) / Island.membraneTaper)
        let offset = (x - shape.swellX) / Island.membraneSigma
        return d + amplitude * taper * exp(-offset * offset)
    }

    /// The housing in shape-local coordinates: it stays the sensor's for clicks and hover (M8).
    public static func housing(metrics: NotchMetrics) -> CGRect {
        CGRect(x: -metrics.n / 2, y: 0, width: metrics.n, height: metrics.h)
    }

    /// The menu bar rects excluded from the membrane's click area (M8): from the housing's sides out to the panel's
    /// edges, from the screen edge down to T, whatever the lean, the ears or the cached gaps.
    public static func menuBarBands(metrics: NotchMetrics) -> [CGRect] {
        let half = IslandPanelSpec.panelSize(metrics: metrics).width / 2
        let inner = metrics.n / 2
        return [
            CGRect(x: -half, y: 0, width: half - inner, height: metrics.t),
            CGRect(x: inner, y: 0, width: half - inner, height: metrics.t),
        ]
    }

    /// Every rect the membrane's hit test excludes: the housing and the two menu bar rects (M8).
    public static func excludedRects(metrics: NotchMetrics) -> [CGRect] {
        [housing(metrics: metrics)] + menuBarBands(metrics: metrics)
    }

    /// Increase Contrast's lower edge opacity for a drawn swell s (M11): min(1, s / edgeFull).
    public static func edgeOpacity(swell: CGFloat) -> CGFloat {
        min(1, max(0, swell) / Island.membraneEdgeFull)
    }

    // MARK: - Band entry and exit (M6)

    /// Band entry and exit computed from the samples' distance, never from window events (M6).
    public struct Band: Sendable, Equatable {
        public enum Edge: Sendable, Equatable { case entry, exit }

        /// The shortest span of an entry's samples that the sweep filter may judge (M9, review round 5 F2).
        public static let judgeSpan: TimeInterval = 0.005

        public private(set) var inBand = false
        /// The accepted samples since the latest entry, and the entry's time.
        public private(set) var entrySamples = 0
        public private(set) var enteredAt: TimeInterval = 0

        public init() {}

        /// One accepted sample at `distance` from the housing at `time`; returns the edge it crosses, if any.
        public mutating func sample(distance: CGFloat, at time: TimeInterval) -> Edge? {
            let inside = distance < Island.membraneBand
            defer { inBand = inside }
            if inside && !inBand {
                entrySamples = 1
                enteredAt = time
                return .entry
            }
            if inside { entrySamples += 1 }
            if !inside && inBand {
                entrySamples = 0
                return .exit
            }
            return nil
        }

        /// True once the entry has the history a sweep needs to be judged: at least two samples spanning
        /// `judgeSpan`. The entry's first sample, often on the window's side edge, has no move of its own in the
        /// filter, so a pass along the menu bar would otherwise start a pop-up read on every crossing (M9).
        public func judgeable(at time: TimeInterval) -> Bool {
            inBand && entrySamples >= 2 && time - enteredAt >= Self.judgeSpan
        }

        /// A pointer-caused return from Aware or the dial continues the earlier entry (M6, R5).
        public mutating func resume(distance: CGFloat) { inBand = distance < Island.membraneBand }

        public mutating func reset() {
            inBand = false
            entrySamples = 0
        }
    }

    // MARK: - Gate (M10)

    /// The membrane gate's full-screen input (M10, review 2 F3).
    public enum FullScreen: Sendable, Equatable {
        /// A confirmed normal window: opens.
        case normal
        /// The fact was cleared by an app activation in the same Space and the probe is in flight: holds.
        case pendingAfterActivation
        /// The probe answered `.timeout`: closes and retracts on the spring.
        case unknown
        /// A confirmed full-screen app: closes and removes at once.
        case fullScreen
        /// The fact was cleared by a Space or screen change: closes and removes at once.
        case pendingAfterSpaceChange
    }

    /// How a closing gate clears a drawn swell (M10).
    public enum Closing: Sendable, Equatable {
        /// The screen stays as it was: relax to the zero shape on the `membrane` spring.
        case retract
        /// The screen changed or motion is off: remove at once, with no animation.
        case remove
    }

    public struct GateInputs: Sendable, Equatable {
        /// The island is the surface and its sensor is on: not presenting, hidden, locked or on another surface.
        public var sensorOn: Bool
        /// "Open the notch: On click".
        public var openOnClick: Bool
        /// The menu bar hides itself (M = 0 or M < H).
        public var menuBarAutoHides: Bool
        public var fullScreen: FullScreen
        public var reduceMotion: Bool

        public init(
            sensorOn: Bool = true, openOnClick: Bool = false, menuBarAutoHides: Bool = false,
            fullScreen: FullScreen = .normal, reduceMotion: Bool = false
        ) {
            self.sensorOn = sensorOn
            self.openOnClick = openOnClick
            self.menuBarAutoHides = menuBarAutoHides
            self.fullScreen = fullScreen
            self.reduceMotion = reduceMotion
        }
    }

    public enum Gate: Sendable, Equatable {
        case open
        case closed(Closing)

        public var isOpen: Bool { self == .open }
    }

    /// The membrane gate (M10). A pending read after an activation in the same Space holds the previous value.
    /// When several clauses close it, a removing one wins.
    public static func gate(_ inputs: GateInputs, wasOpen: Bool) -> Gate {
        if !inputs.sensorOn || inputs.reduceMotion { return .closed(.remove) }
        switch inputs.fullScreen {
        case .fullScreen, .pendingAfterSpaceChange: return .closed(.remove)
        case .unknown: return .closed(.retract)
        case .pendingAfterActivation:
            if inputs.openOnClick || inputs.menuBarAutoHides { return .closed(.retract) }
            return wasOpen ? .open : .closed(.retract)
        case .normal:
            break
        }
        if inputs.openOnClick || inputs.menuBarAutoHides { return .closed(.retract) }
        return .open
    }
}
