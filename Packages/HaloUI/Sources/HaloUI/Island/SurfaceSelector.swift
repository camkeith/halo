import Foundation

/// Where capture UI appears (improve-notch-island D3, report 17 §2.7). Pure; fixture-tested.
public enum HaloSurfacePreference: String, Sendable, Equatable {
    case automatic
    case notch
    case floatingBar
}

public enum HaloSurface: String, Sendable, Equatable {
    case island
    case floatingBar
}

public struct SurfaceSelector: Sendable, Equatable {
    /// Macs that draw their own island, where a second black shape is never right. Apple's "Identify your
    /// MacBook Pro model" (https://support.apple.com/en-us/108052, accessed 2026-12-07) lists these ids as the
    /// 2026 MacBook Pro; that they draw a system island is from MacRumors' launch report (2026-10-28). Halo
    /// detects every other notch at runtime from `NSScreen`, with no list of allowed models (D3).
    public static let systemIslandModels: Set<String> = ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"]

    public var preference: HaloSurfacePreference
    public var modelIdentifier: String
    /// True while a meeting or always-on capture is active (v1 interim: force floating bar, D17).
    public var longRunningCaptureActive: Bool

    public init(
        preference: HaloSurfacePreference = .automatic, modelIdentifier: String,
        longRunningCaptureActive: Bool = false
    ) {
        self.preference = preference
        self.modelIdentifier = modelIdentifier
        self.longRunningCaptureActive = longRunningCaptureActive
    }

    /// Whether this Mac can show the island at all, for Settings' Notch rows: a notched built-in screen that allows
    /// it (`builtInMetrics`, nil when there is none or it mirrors), on a Mac that draws no system island.
    public static func islandAvailable(modelIdentifier: String, builtInMetrics: NotchMetrics?) -> Bool {
        !systemIslandModels.contains(modelIdentifier) && builtInMetrics?.allowsIsland == true
    }

    /// Picks the surface. `pointerMetrics` is the notched built-in screen holding the pointer (nil when the
    /// pointer is on an external display, or the screen has no auxiliary areas, as when mirroring);
    /// `builtInMetrics` is the notched built-in screen wherever the pointer is.
    public func surface(pointerMetrics: NotchMetrics?, builtInMetrics: NotchMetrics?, clamshell: Bool) -> HaloSurface {
        if longRunningCaptureActive { return .floatingBar }
        if preference == .floatingBar { return .floatingBar }
        if clamshell { return .floatingBar }
        // The deny list wins over "Show Halo in: Notch".
        if Self.systemIslandModels.contains(modelIdentifier) { return .floatingBar }

        if preference == .notch {
            guard let builtIn = builtInMetrics, builtIn.allowsIsland else { return .floatingBar }
            return .island
        }
        // Automatic: the island only when the pointer is on a notched built-in screen that allows it.
        guard let pointer = pointerMetrics, pointer.allowsIsland else { return .floatingBar }
        return .island
    }
}
