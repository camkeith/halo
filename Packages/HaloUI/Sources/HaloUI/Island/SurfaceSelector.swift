import Foundation

/// Where capture UI appears (design.md §10, D15). Pure; fixture-tested.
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
    /// Notched MacBook Pro / Air model ids from Apple's identification pages.
    /// Unknown and hardware-Dynamic-Island models stay off this list (floating bar).
    public static let notchedModelAllowlist: Set<String> = [
        // MBP 14/16 2021: https://support.apple.com/en-us/108052
        "Mac14,5", "Mac14,6", "Mac14,7", "Mac14,9", "Mac14,10",
        // MBP 14/16 2023: https://support.apple.com/en-us/118852
        "Mac15,3", "Mac15,6", "Mac15,7", "Mac15,8", "Mac15,9", "Mac15,10", "Mac15,11",
        // MBP 14/16 2024: https://support.apple.com/en-us/120500 ; this Mac Mac16,5 is [H]
        "Mac16,1", "Mac16,5", "Mac16,6", "Mac16,7", "Mac16,8",
        // MBA 13/15 with notch: https://support.apple.com/en-us/108054
        "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13",
    ]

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

    /// Whether this Mac can show the island at all: a known notched model whose built-in display allows it. Settings
    /// shows its Notch section only then.
    public static func islandAvailable(modelIdentifier: String, builtInGeometry: NotchGeometry?) -> Bool {
        notchedModelAllowlist.contains(modelIdentifier) && builtInGeometry?.allowsIsland == true
    }

    public func surface(
        pointerGeometry: NotchGeometry?, builtInGeometry: NotchGeometry?,
        pointerIsBuiltIn: Bool, clamshell: Bool
    ) -> HaloSurface {
        if longRunningCaptureActive { return .floatingBar }
        if preference == .floatingBar { return .floatingBar }
        if clamshell { return .floatingBar }
        guard Self.notchedModelAllowlist.contains(modelIdentifier) else {
            return .floatingBar
        }

        let notchPreferred = preference == .notch
        if notchPreferred {
            guard let builtIn = builtInGeometry, builtIn.allowsIsland else {
                return .floatingBar
            }
            return .island
        }

        // Automatic: island only when the pointer's display is a notched built-in that allows it.
        guard pointerIsBuiltIn, let geometry = pointerGeometry, geometry.allowsIsland else {
            return .floatingBar
        }
        return .island
    }
}
