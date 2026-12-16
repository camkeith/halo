import Foundation

/// Focused-field facts taken at the hotkey (add-notch-island D3 input 4).
public struct HotkeyFocusSnapshot: Sendable, Equatable {
    public var hasTextField: Bool
    public var appName: String?
    public var isSecure: Bool

    public init(hasTextField: Bool, appName: String?, isSecure: Bool) {
        self.hasTextField = hasTextField
        self.appName = appName
        self.isSecure = isSecure
    }
}

/// Insertion timing the island Strike path reads (add-notch-island D3 input 5; AX read-back is F2).
public struct InsertionTiming: Sendable, Equatable {
    /// Mach ticks at key release, when known.
    public var keyReleaseHostTime: UInt64?
    /// Mach ticks at paste dispatch, when known.
    public var pasteDispatchHostTime: UInt64?
    /// The text that was inserted or copied; empty when nothing was typed.
    public var insertedText: String

    public init(
        keyReleaseHostTime: UInt64? = nil, pasteDispatchHostTime: UInt64? = nil, insertedText: String = ""
    ) {
        self.keyReleaseHostTime = keyReleaseHostTime
        self.pasteDispatchHostTime = pasteDispatchHostTime
        self.insertedText = insertedText
    }
}

/// Measured real-time factor times audio length, in seconds (add-notch-island D3 input 6).
public struct ProcessingEstimate: Sendable, Equatable {
    public var seconds: Double

    public init(seconds: Double) {
        self.seconds = seconds
    }

    /// `audioSeconds * realtimeFactor`, floored at 0.
    public static func make(audioSeconds: Double, realtimeFactor: Double) -> ProcessingEstimate {
        ProcessingEstimate(seconds: max(0, audioSeconds * max(0, realtimeFactor)))
    }
}

/// Hide and presenting choices the island and the floating bar share (add-notch-island D3 input 7).
public enum CaptureHideState: String, Sendable, Equatable {
    case shown
    case hiddenUntilNextLaunch
    case hiddenForOneHour
    case hiddenWhilePresenting
}

/// What the menu bar capture dot shows (add-notch-island D3 input 7).
public enum CaptureDotKind: String, Sendable, Equatable {
    case idle
    case listening
    case recording
    case attention
}

/// Warming progress for the speech engine, 0...1 (add-notch-island D3 input 1).
public struct WarmingFraction: Sendable, Equatable {
    public var value: Double

    public init(_ value: Double) {
        self.value = min(1, max(0, value))
    }
}
