import CoreGraphics

/// Why macOS disabled an event tap.
public enum TapDisabledReason: String, Sendable, Equatable {
    /// `kCGEventTapDisabledByTimeout`: a callback took too long.
    case timeout
    /// `kCGEventTapDisabledByUserInput`: Secure Input or a similar user action.
    case userInput
}

/// One event from the key listener (add-dictation design.md D3). `machTime` is the raw
/// `CGEvent.timestamp` in mach absolute time units; the tap never converts it. Key codes
/// stay inside Halo and never reach a log line.
public enum KeyEvent: Sendable, Equatable {
    /// A modifier change (`flagsChanged`): the modifier's key code and the flags after it.
    case flags(keyCode: CGKeyCode, flags: CGEventFlags, machTime: UInt64)
    /// A key press, seen only while the key tap exists (the dictation key or chord is held).
    case keyDown(keyCode: CGKeyCode, flags: CGEventFlags, isRepeat: Bool, machTime: UInt64)
    /// A key release, seen only while the key tap exists.
    case keyUp(keyCode: CGKeyCode, machTime: UInt64)
    /// macOS disabled a tap; it has already been enabled again.
    case tapDisabled(TapDisabledReason)

    /// The event's raw timestamp; nil for `tapDisabled`.
    public var machTime: UInt64? {
        switch self {
        case .flags(_, _, let machTime), .keyDown(_, _, _, let machTime), .keyUp(_, let machTime): machTime
        case .tapDisabled: nil
        }
    }
}

/// The key listener seam: the live `KeyEventTap`, or a fake in tests.
public protocol KeyEventSource: Sendable {
    /// Every event the listener sees, in order. One consumer.
    var events: AsyncStream<KeyEvent> { get }
    /// Creates the idle modifier tap; throws when macOS refuses it.
    func start() throws
    /// Removes every tap.
    func stop()
    /// Adds the listen-only key down and key up tap while the dictation key or chord is held.
    func startKeyTap()
    /// Removes the key tap.
    func stopKeyTap()
    /// `CGEventSource.flagsState(.combinedSessionState)`: the modifiers macOS believes are held.
    func currentFlags() -> CGEventFlags
}
