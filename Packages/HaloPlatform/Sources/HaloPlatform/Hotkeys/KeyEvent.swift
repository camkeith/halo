import CoreGraphics
import Synchronization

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
    /// Shared with the background worker for the lifetime of this stream's single consumer.
    var workAdmission: DictationWorkAdmission? { get }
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

extension KeyEventSource {
    public var workAdmission: DictationWorkAdmission? { nil }
}

/// Bridge the interval between receiving a possible modifier press and mapping it on the main actor.
/// Neither the tap nor the worker holds the lock across delivery or work.
public final class DictationWorkAdmission: Sendable {
    private struct State {
        var pending = 0
        var sessionHeld = false
        var listening = true
    }

    private let state = Mutex(State())

    public init() {}

    public var allowsWork: Bool {
        state.withLock { !$0.sessionHeld && $0.pending == 0 }
    }

    /// A modifier press waits behind `event`, the one being handled now; with none, any press that is not handled yet.
    func hasPending(behind event: KeyEvent? = nil) -> Bool {
        var own = 0
        if case .flags(_, let flags, _) = event, Self.possiblePress(flags) { own = 1 }
        return state.withLock { $0.pending > own }
    }

    /// Sample admission while serialized with key delivery. The caller does the work after unlocking.
    public func admitExchange() -> ContinuousClock.Instant? {
        state.withLock { !$0.sessionHeld && $0.pending == 0 ? .now : nil }
    }

    public func setSessionHeld(_ held: Bool) {
        state.withLock { $0.sessionHeld = held }
    }

    private static func possiblePress(_ flags: CGEventFlags) -> Bool {
        DictationKey.fn.isDown(in: flags) || DictationKey.rightOption.isDown(in: flags)
            || DictationKey.rightCommand.isDown(in: flags) || DictationKey.controlOption.isDown(in: flags)
    }

    public func willDeliverModifier(_ flags: CGEventFlags) {
        guard Self.possiblePress(flags) else { return }
        state.withLock { if $0.listening { $0.pending += 1 } }
    }

    /// True only for the last pending modifier. The session guard may still be held.
    @discardableResult public func finishHandling(_ event: KeyEvent) -> Bool {
        guard case .flags(_, let flags, _) = event, Self.possiblePress(flags) else { return false }
        return state.withLock {
            guard $0.pending > 0 else { return false }
            $0.pending -= 1
            return $0.pending == 0
        }
    }

    /// Only permanent consumer teardown abandons queued input. A tap stop keeps the stream alive.
    func finishListening() -> Bool {
        state.withLock {
            $0.listening = false
            let drained = $0.pending > 0
            $0.pending = 0
            return drained
        }
    }
}
