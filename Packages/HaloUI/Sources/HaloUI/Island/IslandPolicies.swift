import CoreGraphics
import Foundation

// MARK: - Settings

/// v1 island settings. Meeting timer, trackpad feedback and drop actions belong to later follow-ups.
public struct IslandSettings: Sendable, Equatable {
    public var showHaloIn: HaloSurfacePreference
    public var showLatency: Bool
    public var showLastDictation: Bool

    public init(
        showHaloIn: HaloSurfacePreference = .automatic, showLatency: Bool = true, showLastDictation: Bool = true
    ) {
        self.showHaloIn = showHaloIn
        self.showLatency = showLatency
        self.showLastDictation = showLastDictation
    }

    public static var defaults: IslandSettings { IslandSettings() }
}

/// Applies a settings edit at the next state boundary, never mid-utterance.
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
        staged = next
        if !capturing { live = next }
    }

    public mutating func stateBoundary() {
        capturing = false
        live = staged
    }
}

/// Holds the surface a dictation started on until it ends, so moving the pointer to another display never moves
/// capture mid-utterance (spec "Surface switches wait for a state boundary").
public struct SurfaceLatch: Sendable, Equatable {
    public private(set) var latched: HaloSurface?

    public init() { latched = nil }

    /// The surface to draw: the one latched while `capturing`, otherwise `live`, which a new capture latches.
    public mutating func resolve(live: HaloSurface, capturing: Bool) -> HaloSurface {
        guard capturing else {
            latched = nil
            return live
        }
        if let latched { return latched }
        latched = live
        return live
    }
}

// MARK: - Energy

public enum IslandEnergyRow: String, Sendable, Equatable, CaseIterable {
    case rest
    case hidden
    case transition
    case peekStill
    case dialStill
    case noticeStill
    case listeningVoice
    case listeningSilence
    case processing
    case paused
}

public struct IslandEnergy: Sendable, Equatable {
    public var displayLink: Bool
    public var repeatingTimer: Bool
    public var perFrameWork: Bool
    public var monitors: Bool
    public var poll: Bool
    public var oneShotNotice: Bool
    public var meterHertz: Double

    public init(
        displayLink: Bool, repeatingTimer: Bool, perFrameWork: Bool, monitors: Bool, poll: Bool,
        oneShotNotice: Bool, meterHertz: Double
    ) {
        self.displayLink = displayLink
        self.repeatingTimer = repeatingTimer
        self.perFrameWork = perFrameWork
        self.monitors = monitors
        self.poll = poll
        self.oneShotNotice = oneShotNotice
        self.meterHertz = meterHertz
    }
}

public enum IslandEnergyPolicy {
    public static let lowPowerCap: Double = 60

    public static func resources(_ row: IslandEnergyRow, lowPower: Bool, refreshHz: Double) -> IslandEnergy {
        let cap = lowPower ? min(refreshHz, lowPowerCap) : refreshHz
        switch row {
        case .rest, .hidden:
            return IslandEnergy(
                displayLink: false, repeatingTimer: false, perFrameWork: false, monitors: false, poll: false,
                oneShotNotice: false, meterHertz: 0)
        case .transition:
            return IslandEnergy(
                displayLink: false, repeatingTimer: false, perFrameWork: false, monitors: false, poll: false,
                oneShotNotice: false, meterHertz: 0)
        case .peekStill, .dialStill:
            return IslandEnergy(
                displayLink: false, repeatingTimer: false, perFrameWork: false, monitors: true, poll: false,
                oneShotNotice: false, meterHertz: 0)
        case .noticeStill:
            return IslandEnergy(
                displayLink: false, repeatingTimer: false, perFrameWork: false, monitors: true, poll: false,
                oneShotNotice: true, meterHertz: 0)
        case .listeningVoice:
            return IslandEnergy(
                displayLink: true, repeatingTimer: false, perFrameWork: true, monitors: false, poll: false,
                oneShotNotice: false, meterHertz: cap)
        case .listeningSilence, .paused:
            return IslandEnergy(
                displayLink: false, repeatingTimer: false, perFrameWork: false, monitors: false, poll: false,
                oneShotNotice: false, meterHertz: 0)
        case .processing:
            return IslandEnergy(
                displayLink: false, repeatingTimer: false, perFrameWork: false, monitors: false, poll: false,
                oneShotNotice: false, meterHertz: 0)
        }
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
    /// Open is click-only while full screen, unknown, or the menu bar auto-hides. Peek still shows.
    public static func clickOnly(_ fact: IslandFullScreenFact, menuBarAutoHides: Bool) -> Bool {
        if menuBarAutoHides { return true }
        switch fact {
        case .attributeTrue: return true
        case .attributeMissing(let fullWidth): return fullWidth
        case .normalWindow: return false
        case .timeout: return true
        }
    }
}

// MARK: - Hover monitors

public struct HoverMonitors: Sendable, Equatable {
    public var global: Bool
    public var local: Bool
    public var key: Bool

    public static func installed(phase: HoverGate.Phase) -> HoverMonitors {
        switch phase {
        case .rest:
            return HoverMonitors(global: false, local: false, key: false)
        case .peek, .open:
            return HoverMonitors(global: true, local: true, key: false)
        }
    }
}

public enum MenuWindowGuard {
    /// A layer-101 pop-up menu blocks peek and hover-open (design.md 9.1).
    public static func blocksPeek(hasLayer101: Bool) -> Bool { hasLayer101 }
}

// MARK: - Panels and drag

public struct IslandPanelSpec: Sendable, Equatable {
    public static let level = 27
    public static let sensorAlpha: CGFloat = 0.01
    public static let canBecomeKey = false
    public static let canBecomeMain = false
    public static let canvasIgnoresMouse = true

    /// Housing at rest. Once peeking, height is min(H + 4, M*). Until F1, wings do not widen the sensor.
    public static func sensorRect(geometry: NotchGeometry, peeking: Bool, wingsOut: Bool) -> CGRect {
        let height = (peeking || wingsOut) ? min(geometry.h + 4, geometry.mStar) : geometry.h
        return CGRect(x: geometry.housing.minX, y: 0, width: geometry.housing.width, height: height)
    }
}

public struct BodyClickGate: Sendable, Equatable {
    public var openStarted: TimeInterval?
    public var closeAt: TimeInterval?
    public var swappedAt: TimeInterval?
    public var perceptual: TimeInterval
    public var swapGuard: TimeInterval

    public init() {
        openStarted = nil
        closeAt = nil
        swappedAt = nil
        perceptual = IslandSpring.settle.duration
        swapGuard = 0.3
    }

    public func accepts(at time: TimeInterval, reveal: IslandReveal) -> Bool {
        guard reveal == .open || reveal == .notice else { return false }
        if let closeAt, time >= closeAt { return false }
        if let swappedAt, time - swappedAt < swapGuard { return false }
        if let openStarted, time - openStarted < perceptual { return false }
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

    public static func processingLight() -> (Double, Double, Double) {
        overBlack(
            HaloTokens.Color.markLight.value(for: .darkAqua),
            opacity: Double(HaloTokens.Island.processingRibbonMarkLight))
    }

    public static func processingShadow() -> (Double, Double, Double) {
        overBlack(
            HaloTokens.Color.markShadow.value(for: .darkAqua),
            opacity: Double(HaloTokens.Island.processingRibbonMarkShadow))
    }

    public static func black() -> (Double, Double, Double) { (0, 0, 0) }

    public static func solidMarkLight() -> (Double, Double, Double) {
        channels(HaloTokens.Color.markLight.value(for: .darkAqua))
    }

    private static func luminance(_ c: (Double, Double, Double)) -> Double {
        func lin(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
    }
}

/// Increase Contrast keyline: border-hc below the menu bar only, never gold, never on the housing.
public struct IslandKeyline: Sendable, Equatable {
    public var rect: CGRect
    public var gold: Bool

    public static func body(m: CGFloat, bodyWidth: CGFloat, bodyHeight: CGFloat) -> IslandKeyline {
        let y = IslandLayout.bodyTop(m: m)
        let rect = CGRect(x: -bodyWidth / 2, y: y, width: bodyWidth, height: bodyHeight)
        return IslandKeyline(rect: rect, gold: false)
    }

    public func touchesHousing(h: CGFloat) -> Bool { rect.minY < h }

    public func touchesScreenEdge(screenWidth: CGFloat) -> Bool {
        rect.minX <= -screenWidth / 2 + 0.5 || rect.maxX >= screenWidth / 2 - 0.5
    }
}

/// Shapes that stay distinct without color (v1 states; meeting dot is F1).
public enum IslandGlyph: String, Sendable, Equatable, CaseIterable {
    case ribbon
    case pauseBadge
    case faultBadge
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
        case .fault: return .faultBadge
        case .processing: return .writing
        case .strike: return .latencyFigure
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
