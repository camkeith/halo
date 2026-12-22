import CoreGraphics
import Foundation

/// The four silhouette parameters: half-width w (to the walls), depth d, ear e and bottom corner r
/// (improve-notch-island D2), plus the membrane's three (add-notch-membrane M4), each 0 for every other state:
/// `tilt` moves the right wall out and the left wall in by the same amount (right wall at w + tilt, left at
/// w − tilt), `swell` is the lower edge's Gaussian bulge below d and `swellX` its centre.
public struct NotchShape: Sendable, Equatable {
    public var w: CGFloat
    public var d: CGFloat
    public var e: CGFloat
    public var r: CGFloat
    public var tilt: CGFloat
    public var swell: CGFloat
    public var swellX: CGFloat

    public init(
        w: CGFloat, d: CGFloat, e: CGFloat, r: CGFloat, tilt: CGFloat = 0, swell: CGFloat = 0, swellX: CGFloat = 0
    ) {
        self.w = w
        self.d = d
        self.e = e
        self.r = r
        self.tilt = tilt
        self.swell = swell
        self.swellX = swellX
    }

    /// True when the shape needs the membrane form of the path (a non-zero swell or tilt).
    public var usesMembraneForm: Bool { abs(swell) > 1e-6 || abs(tilt) > 1e-6 }

    /// Wall-to-wall width.
    public var wallToWall: CGFloat { 2 * w }
}

/// The states the shape targets (report 17 §2.3).
public enum NotchShapeState: Sendable, Equatable {
    /// Nothing drawn. Its target is the housing itself, so a retract lands there and the hull hides.
    case rest
    /// The lean on a deliberate reach; with `notice` true, an unresolved P2's compact form instead.
    case aware(notice: Bool)
    /// `command` widens the wings for the word Command (add-voice-commands D14).
    case compactCapture(hovered: Bool, command: Bool = false)
    case compactNotice(hovered: Bool)
    /// An expanded notice, `width` being the measured notice width (`NotchLayout.noticeWidth`).
    case notice(width: CGFloat)
    /// The dial at rest, 172 deep with the last dictation's words and 106 without (the short dial).
    case dial(withText: Bool)
    /// The dial opened while a dictation captures.
    case capturingDial
    /// The hub with `rows` shelf rows; without the last dictation's words the shelf sits under the meta row, as
    /// the short dial's body does, so the hub never holds an empty band.
    case hub(rows: Int, withText: Bool = true)
    /// A meeting's full form (add-notch-meetings D1): the live mark and the dot left of the housing, the timer right,
    /// both wings 72 pt (`wingMeeting`).
    case meeting
    /// A meeting settled to the dot alone: both wings 24 pt (`wingBadge`), 30 pt past each side of the housing (D2).
    case meetingSettled
    /// A dictation inside a meeting: the 72 pt wings, so the meeting's dot fits outside the dictation's mark, with
    /// the capture hover's depth.
    case meetingCapture(hovered: Bool)

    public static let shortDial = NotchShapeState.dial(withText: false)

    /// True for the states whose coverage is accepted because they open only on intent (report 17 §2.3).
    public var isExpanded: Bool {
        switch self {
        case .notice, .dial, .capturingDial, .hub: return true
        case .rest, .aware, .compactCapture, .compactNotice, .meeting, .meetingSettled, .meetingCapture: return false
        }
    }
}

/// Shape targets per state from tokens and metrics (improve-notch-island D2, D12; report 17 §2.3). Pure.
public enum NotchLayout {
    private typealias Island = HaloTokens.Island

    /// The dial body plus the 8 pt gap above the shelf: the hub is T + 146 + 28n deep (report 17 §2.3).
    public static let hubBase: CGFloat = Island.dialBody + 8
    /// The short dial body plus the same gap: the hub without the last dictation's words is T + 80 + 28n deep.
    public static let hubBaseShort: CGFloat = Island.dialBodyShort + 8

    /// The shelf's top below T for a hub with or without the words.
    public static func hubBase(withText: Bool) -> CGFloat { withText ? hubBase : hubBaseShort }
    /// The most shelf rows the hub shows.
    public static let maxShelfRows = 3
    /// The controls row's content width (320 minus two 12 pt insets).
    public static let contentWidth: CGFloat = Island.expandedWidth - 24
    /// The eight fixed slots' leading x in the content width (D12): slot 1 is the 40 pt primary, the rest 28 pt.
    public static let slotX: [CGFloat] = [0, 48, 80, 112, 152, 184, 236, 268]

    /// The target shape for `state` on `metrics`, after the side and depth limits. The path builder applies
    /// the remaining clamps and pixel snapping.
    public static func target(_ state: NotchShapeState, metrics: NotchMetrics) -> NotchShape {
        let base = metrics.n / 2 + Island.overdraw
        let compact = { (wing: CGFloat, d: CGFloat) in
            NotchShape(w: base + wing, d: d, e: Island.ear, r: Island.wingRadius)
        }
        let expanded = { (wing: CGFloat, width: CGFloat, d: CGFloat) in
            NotchShape(
                w: max(base + wing, width / 2), d: d, e: Island.earOpen, r: Island.bodyRadiusOpen)
        }
        let shape: NotchShape
        switch state {
        case .rest:
            shape = NotchShape(w: base, d: metrics.h, e: Island.ear, r: Island.wingRadius)
        case .aware(let notice):
            shape =
                notice
                ? compact(Island.wingNotice, metrics.h)
                : compact(Island.aware, min(metrics.h + 2, max(metrics.m, metrics.h)))
        case .compactCapture(let hovered, let command):
            shape = compact(
                command ? Island.wingMeeting : Island.wingCapturing,
                hovered ? metrics.t + Island.hoverDeepenCapture : metrics.h)
        case .compactNotice(let hovered):
            shape =
                hovered
                ? compact(Island.wingNotice + Island.hoverLeanNotice, metrics.t)
                : compact(Island.wingNotice, metrics.h)
        case .notice(let width):
            shape = expanded(Island.wingNotice, width, metrics.t + Island.noticeBody)
        case .dial(let withText):
            shape = expanded(
                Island.aware, Island.expandedWidth,
                metrics.t + (withText ? Island.dialBody : Island.dialBodyShort))
        case .capturingDial:
            shape = expanded(Island.wingCapturing, Island.expandedWidth, metrics.t + Island.dialBodyShort)
        case .hub(let rows, let withText):
            let n = CGFloat(min(max(rows, 0), maxShelfRows))
            shape = expanded(
                Island.aware, Island.expandedWidth, metrics.t + hubBase(withText: withText) + Island.shelfRow * n)
        case .meeting:
            shape = compact(Island.wingMeeting, metrics.h)
        case .meetingSettled:
            shape = compact(Island.wingBadge, metrics.h)
        case .meetingCapture(let hovered):
            shape = compact(Island.wingMeeting, hovered ? metrics.t + Island.hoverDeepenCapture : metrics.h)
        }
        return limited(shape, metrics: metrics)
    }

    /// Notice width Wx = clamp(ceil(max(title, detail)) + 92, 320, 400), from measured text widths.
    public static func noticeWidth(title: CGFloat, detail: CGFloat) -> CGFloat {
        min(max(max(title, detail).rounded(.up) + 92, Island.expandedWidth), Island.expandedMaxWidth)
    }

    /// Shelf rows n = clamp(floor((dcap − T − 146) / 28), 0, 3); with 0, Recent opens Dictations instead.
    public static func shelfRows(metrics: NotchMetrics) -> Int {
        let rows = ((metrics.dcap - metrics.t - hubBase) / Island.shelfRow).rounded(.down)
        return Int(min(max(rows, 0), CGFloat(maxShelfRows)))
    }

    /// The side limit: w + e ≤ N/2 + min(Lw, Rw) − 8, so no ear comes within 8 pt of the narrower
    /// auxiliary area's end.
    public static func sideLimit(metrics: NotchMetrics) -> CGFloat {
        metrics.n / 2 + min(metrics.leftAuxWidth, metrics.rightAuxWidth) - 8
    }

    /// The extent past one housing edge, X = w + e − N/2 (0 at rest, where nothing is drawn).
    public static func extent(_ state: NotchShapeState, metrics: NotchMetrics) -> CGFloat {
        guard state != .rest else { return 0 }
        let shape = target(state, metrics: metrics)
        return shape.w + shape.e - metrics.n / 2
    }

    /// The menu bar a state covers on a side whose measured free gap is `gap` (unknown counts as 0):
    /// max(0, X − g).
    public static func coverage(_ state: NotchShapeState, gap: CGFloat, metrics: NotchMetrics) -> CGFloat {
        max(0, extent(state, metrics: metrics) - max(0, gap))
    }

    /// The click-through covered bands of a compact state or Aware, in shape-local coordinates: every point
    /// with |x| > N/2 + g on that side, from the screen edge down to T. Report 17 says "y ≤ M"; T equals M
    /// whenever the menu bar shows, and with an auto-hiding menu bar (M = 0) the bar slides in over the
    /// same band, so the band runs to T. Expanded states and rest have none (their coverage is accepted).
    public static func coveredBands(
        _ state: NotchShapeState, gapL: CGFloat, gapR: CGFloat, metrics: NotchMetrics
    ) -> [CGRect] {
        guard state != .rest, !state.isExpanded else { return [] }
        let shape = target(state, metrics: metrics)
        let outer = shape.w + shape.e
        var bands: [CGRect] = []
        let leftInner = metrics.n / 2 + max(0, gapL)
        if outer > leftInner {
            bands.append(CGRect(x: -outer, y: 0, width: outer - leftInner, height: metrics.t))
        }
        let rightInner = metrics.n / 2 + max(0, gapR)
        if outer > rightInner {
            bands.append(CGRect(x: rightInner, y: 0, width: outer - rightInner, height: metrics.t))
        }
        return bands
    }

    private static func limited(_ shape: NotchShape, metrics: NotchMetrics) -> NotchShape {
        var shape = shape
        shape.w = min(shape.w, sideLimit(metrics: metrics) - shape.e)
        shape.d = min(shape.d, metrics.dcap)
        return shape
    }
}
