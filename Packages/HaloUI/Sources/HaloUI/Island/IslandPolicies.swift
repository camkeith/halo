import CoreGraphics
import Foundation

// MARK: - Settings

/// The island's settings (improve-notch-island D20): Settings › Dictation › Notch and Settings › General ›
/// Notices. The App persists them under `dictation.notch.*` and `notices.*`.
public struct IslandSettings: Sendable, Equatable {
    public var showHaloIn: HaloSurfacePreference
    public var showLatency: Bool
    public var showLastDictation: Bool
    /// "Open the notch: On click" (else On hover, the default).
    public var openOnClick: Bool
    /// "Trackpad feedback when the notch opens" (O12).
    public var trackpadFeedback: Bool
    /// "Show recent dictations in the notch" (O8: off).
    public var showRecentDictations: Bool
    /// "Keep notices on screen".
    public var keepNotices: NoticeQueue.KeepOnScreen
    /// "Show when Halo needs attention" (the P2 switch).
    public var attentionNotices: Bool
    /// "Show background notices" (the P3 switch).
    public var backgroundNotices: Bool

    public init(
        showHaloIn: HaloSurfacePreference = .automatic, showLatency: Bool = true, showLastDictation: Bool = true,
        openOnClick: Bool = false, trackpadFeedback: Bool = true, showRecentDictations: Bool = false,
        keepNotices: NoticeQueue.KeepOnScreen = .standard, attentionNotices: Bool = true,
        backgroundNotices: Bool = true
    ) {
        self.showHaloIn = showHaloIn
        self.showLatency = showLatency
        self.showLastDictation = showLastDictation
        self.openOnClick = openOnClick
        self.trackpadFeedback = trackpadFeedback
        self.showRecentDictations = showRecentDictations
        self.keepNotices = keepNotices
        self.attentionNotices = attentionNotices
        self.backgroundNotices = backgroundNotices
    }

    public static var defaults: IslandSettings { IslandSettings() }

    /// Writes the notice settings into the queue's conditions.
    public func apply(to conditions: inout NoticeQueue.Conditions) {
        conditions.keepOnScreen = keepNotices
        conditions.attentionNotices = attentionNotices
        conditions.backgroundNotices = backgroundNotices
    }
}

/// Applies interaction and privacy edits immediately, holding only the surface preference until a state boundary.
public struct IslandSettingsApply: Sendable, Equatable {
    public var live: IslandSettings
    public var staged: IslandSettings
    public var capturing: Bool

    public init(live: IslandSettings = .defaults) {
        self.live = live
        staged = live
        capturing = false
    }

    public mutating func edit(_ next: IslandSettings) {
        let surface = live.showHaloIn
        staged = next
        live = next
        if capturing { live.showHaloIn = surface }
    }

    public mutating func stateBoundary() {
        capturing = false
        live = staged
    }
}

// MARK: - Full screen

public enum IslandFullScreenFact: Sendable, Equatable {
    case attributeTrue
    case attributeMissing(fullWidth: Bool)
    case normalWindow
    case timeout
}

public enum IslandFullScreen {
    /// Open is click-only while full screen, unknown, with an auto-hiding menu bar, or with "Open the notch:
    /// On click" (improve-notch-island D10). Aware still shows.
    public static func clickOnly(
        _ fact: IslandFullScreenFact, menuBarAutoHides: Bool, openOnClick: Bool = false
    ) -> Bool {
        if menuBarAutoHides || openOnClick { return true }
        switch fact {
        case .attributeTrue: return true
        case .attributeMissing(let fullWidth): return fullWidth
        case .normalWindow: return false
        case .timeout: return true
        }
    }
}

// MARK: - Panels and drag

/// The one notch panel and its sensor (improve-notch-island D5, D6). Pure numbers; the App's `NotchPanel`
/// applies them.
public struct IslandPanelSpec: Sendable, Equatable {
    /// `NSWindow.Level.mainMenu + 3`: above the menu bar (24) and status items (25), below pop-up menus (101).
    public static let level = 27
    public static let sensorAlpha: CGFloat = 0.01
    public static let canBecomeKey = false
    public static let canBecomeMain = false
    /// Room for the static popover shadow around the widest and deepest shape.
    public static let shadowMargin: CGFloat = 24

    /// Pw = 2 · (expandedMaxWidth / 2 + earOpen) + 2 · 24 = 458; Ph = min(dcap, T + 146 + 3 · 28) + 24 (288 on
    /// this Mac). Set once per metrics change.
    public static func panelSize(metrics: NotchMetrics) -> CGSize {
        let width = 2 * (HaloTokens.Island.expandedMaxWidth / 2 + HaloTokens.Island.earOpen) + 2 * shadowMargin
        let deepest = metrics.t + NotchLayout.hubBase + HaloTokens.Island.shelfRow * CGFloat(NotchLayout.maxShelfRows)
        return CGSize(width: width, height: min(metrics.dcap, deepest) + shadowMargin)
    }

    /// The panel's global frame: centred on the notch axis, hanging from the screen's top edge
    /// ((634.5, 829) here, so the origin lands on a device pixel).
    public static func panelFrame(metrics: NotchMetrics) -> CGRect {
        let size = panelSize(metrics: metrics)
        return CGRect(
            x: metrics.cx - size.width / 2, y: metrics.top - size.height, width: size.width, height: size.height)
    }

    /// The sensor at rest: exactly the housing, N × H, in global coordinates.
    public static func sensorRect(metrics: NotchMetrics) -> CGRect { metrics.housing }

    /// The approach window's fill alpha (add-notch-membrane M1). The spike measured that a `.clear` window loses
    /// most tracking events; task 1.2 measured that one 8-bit step (1/255) already tracks every move on both
    /// crossing lines, as 2/255 and 0.01 do, and darkens white by 1 level of 255. It is a window-server threshold,
    /// not a design value, so it stays a code constant beside `sensorAlpha`.
    public static let approachAlpha: CGFloat = 1 / 255

    /// The approach window (add-notch-membrane M2): the band's bounding box, the housing grown by B on the left,
    /// right and bottom, (cx − N/2 − B, top − H − B, N + 2B, H + B) in global coordinates, cut to the screen. Its two
    /// bottom corners lie outside the band: moves there still arrive and give closeness 0, so the idle-cost promise is
    /// stated for this window, not the band (review 3 F4).
    public static func approachRect(metrics: NotchMetrics) -> CGRect {
        let band = HaloTokens.Island.membraneBand
        let rect = CGRect(
            x: metrics.cx - metrics.n / 2 - band, y: metrics.top - metrics.h - band, width: metrics.n + 2 * band,
            height: metrics.h + band)
        return rect.intersection(metrics.frame)
    }
}

/// What the expanded body shows, for `BodyClickGate`: nothing, a notice or the dial.
public enum IslandReveal: Sendable, Equatable {
    case closed
    case open
    case notice
}

/// When an expanded body takes clicks (improve-notch-island D9): from 242 ms after an open starts (the
/// `unfold` spring's 95 percent time) and never sooner than 300 ms after a layout swap. Times are on the
/// caller's clock.
public struct BodyClickGate: Sendable, Equatable {
    /// `unfold`'s 95 percent time, in seconds.
    public static let openDelay: TimeInterval = 0.242
    /// The guard after a swap in place, in seconds.
    public static let swapDelay: TimeInterval = 0.3

    public var openStarted: TimeInterval?
    public var closeAt: TimeInterval?
    public var swappedAt: TimeInterval?
    public var perceptual: TimeInterval
    public var swapGuard: TimeInterval

    public init() {
        openStarted = nil
        closeAt = nil
        swappedAt = nil
        perceptual = Self.openDelay
        swapGuard = Self.swapDelay
    }

    public func accepts(at time: TimeInterval, reveal: IslandReveal) -> Bool {
        guard reveal == .open || reveal == .notice else { return false }
        if let closeAt, time >= closeAt { return false }
        // A nanosecond of slack, so a boundary instant is not lost to floating-point subtraction.
        if let swappedAt, time - swappedAt < swapGuard - 1e-9 { return false }
        if let openStarted, time - openStarted < perceptual - 1e-9 { return false }
        return true
    }
}

/// v1 registers no dragged types, so a drag never wakes the notch (design.md 9.3, F4 not in scope).
public enum IslandDragPolicy {
    public static var registeredTypes: [String] { [] }
    public static var dragWakesNotch: Bool { false }
}

// MARK: - Contrast

public enum IslandContrast {
    public static func channels(_ rgb: UInt32) -> (Double, Double, Double) {
        (
            Double((rgb >> 16) & 0xff) / 255, Double((rgb >> 8) & 0xff) / 255, Double(rgb & 0xff) / 255
        )
    }

    /// Source over black, quantized to 8-bit sRGB the way the token notes record the blend.
    public static func overBlack(_ rgb: UInt32, opacity: Double) -> (Double, Double, Double) {
        let c = channels(rgb)
        func quantize(_ channel: Double) -> Double { (channel * opacity * 255).rounded() / 255 }
        return (quantize(c.0), quantize(c.1), quantize(c.2))
    }

    public static func ratio(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        let l1 = luminance(a)
        let l2 = luminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    public static func ghost(mark: UInt32) -> (Double, Double, Double) {
        overBlack(mark, opacity: Double(HaloTokens.Island.ghostOpacity))
    }

    public static func black() -> (Double, Double, Double) { (0, 0, 0) }

    private static func luminance(_ c: (Double, Double, Double)) -> Double {
        func lin(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
    }
}

/// Shapes that stay distinct without color (capture states; notices carry their role badge, D16).
public enum IslandGlyph: String, Sendable, Equatable, CaseIterable {
    case ribbon
    case pauseBadge
    case micSlash
    case tray
    case ibeam
    case latencyFigure
    case determinate
    case writing
}

public enum IslandGlyphs {
    public static func glyph(capture: IslandCapture, destination: IslandDestination) -> IslandGlyph {
        switch capture {
        case .paused: return .pauseBadge
        case .writing: return .writing
        case .ready: return .latencyFigure
        case .warming: return .determinate
        case .listening:
            switch destination {
            case .noInput: return .micSlash
            case .tray: return .tray
            case .field: return .ibeam
            case .timer, .pending, .unknown, .figure, .empty: return .ribbon
            }
        case .rest, .hidden: return .ribbon
        }
    }
}
