import CoreGraphics

/// The pure part of the tap callback (add-dictation design.md D3): Halo's own posted events
/// are dropped, and the two disable events are told apart from key events.
public enum TapFilter {
    /// "HALO" in `eventSourceUserData` on every event Halo posts, and the Carbon hotkey
    /// signature (`CarbonSessionHotkeys.signature`).
    public static let marker: Int64 = 0x4841_4C4F

    public enum Classification: Sendable, Equatable {
        /// A key event from the user or another app.
        case event
        /// An event Halo posted itself (its Cmd+V, typed text).
        case ignoredOwn
        /// macOS disabled the tap.
        case disabled(TapDisabledReason)
    }

    public static func classify(type: CGEventType, userData: Int64) -> Classification {
        switch type {
        case .tapDisabledByTimeout: return .disabled(.timeout)
        case .tapDisabledByUserInput: return .disabled(.userInput)
        default: return userData == marker ? .ignoredOwn : .event
        }
    }
}
