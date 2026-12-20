import CoreGraphics
import Foundation
import HaloCore
import Synchronization

public enum KeyEventTapError: Error, Sendable, Equatable {
    /// `CGEvent.tapCreate` returned nil: listening is not allowed or macOS refused the tap.
    case tapUnavailable
}

/// Why the listener recreated its tap.
public enum TapRecreateReason: String, Sendable {
    case wake
    case session
}

/// The live key listener (add-dictation design.md D3). At idle it holds one listen-only
/// session tap that sees modifier changes (`flagsChanged`) only, so it never receives a
/// letter the user types; `startKeyTap()` adds a second listen-only tap for key down and
/// key up while the dictation key or chord is held. Both are `.listenOnly` (never an active
/// tap), so the listener can never swallow a key, and both run on the thread "halo.hotkeys"
/// with `CFRunLoopRun()`.
///
/// The run loop, the taps and the first-delivery flag live in one `Mutex`; taps are created
/// under it and torn down outside it, because the callback takes the lock to re-enable a tap.
public final class KeyEventTap: KeyEventSource {
    private struct Tap {
        var port: CFMachPort
        var source: CFRunLoopSource
    }

    private struct State {
        var runLoop: CFRunLoop?
        var modifierTap: Tap?
        var keyTap: Tap?
        var delivered = false
    }

    private static let modifierMask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
    private static let keyMask =
        CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)

    public let workAdmission: DictationWorkAdmission?
    public let events: AsyncStream<KeyEvent>
    private let continuation: AsyncStream<KeyEvent>.Continuation
    private let state = Mutex(State())

    public init(workAdmission: DictationWorkAdmission? = nil) {
        self.workAdmission = workAdmission
        (events, continuation) = AsyncStream.makeStream(of: KeyEvent.self)
    }

    deinit {
        continuation.finish()
    }

    /// Creates the modifier tap and the listener thread. Starting twice is a no-op.
    public func start() throws {
        let created = state.withLock { state -> Bool? in
            if state.modifierTap != nil { return nil }
            guard let tap = makeTap(Self.modifierMask) else { return false }
            state.modifierTap = tap
            state.delivered = false
            return true
        }
        switch created {
        case nil:
            return
        case false?:
            HaloLog.app.error("hotkey tap=unavailable")
            throw KeyEventTapError.tapUnavailable
        case true?:
            startThread()
            HaloLog.app.notice("hotkey tap=created")
        }
    }

    /// Removes both taps and ends the listener thread. The event stream stays open.
    public func stop() {
        let (runLoop, modifierTap, keyTap) = state.withLock { state in
            defer {
                state.runLoop = nil
                state.modifierTap = nil
                state.keyTap = nil
            }
            return (state.runLoop, state.modifierTap, state.keyTap)
        }
        for tap in [keyTap, modifierTap].compactMap({ $0 }) { remove(tap, from: runLoop) }
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    /// Recreates the modifier tap (taps can die across sleep and session switches). The new
    /// tap is added before the old one is removed, so the run loop never runs out of sources.
    public func recreate(reason: TapRecreateReason) {
        let (runLoop, old, created) = state.withLock { state -> (CFRunLoop?, Tap?, Bool) in
            guard let runLoop = state.runLoop else { return (nil, nil, true) }
            guard let tap = makeTap(Self.modifierMask) else { return (nil, nil, false) }
            CFRunLoopAddSource(runLoop, tap.source, .commonModes)
            CFRunLoopWakeUp(runLoop)
            defer {
                state.modifierTap = tap
                state.delivered = false
            }
            return (runLoop, state.modifierTap, true)
        }
        guard created else {
            HaloLog.app.error("hotkey tap=unavailable")
            return
        }
        guard let runLoop else { return }
        if let old { remove(old, from: runLoop) }
        HaloLog.app.notice("hotkey tap=recreated reason=\(reason.rawValue, privacy: .public)")
    }

    /// Adds the key down and key up tap. Without the listener thread, or with a key tap
    /// already present, it does nothing; a refused tap is logged and the session simply has
    /// no other-key cancel.
    public func startKeyTap() {
        let created = state.withLock { state -> Bool in
            guard let runLoop = state.runLoop, state.keyTap == nil else { return true }
            guard let tap = makeTap(Self.keyMask) else { return false }
            CFRunLoopAddSource(runLoop, tap.source, .commonModes)
            CFRunLoopWakeUp(runLoop)
            state.keyTap = tap
            return true
        }
        if !created { HaloLog.app.error("hotkey keytap=unavailable") }
    }

    /// Removes the key tap, if any.
    public func stopKeyTap() {
        let (runLoop, keyTap) = state.withLock { state in
            defer { state.keyTap = nil }
            return (state.runLoop, state.keyTap)
        }
        if let keyTap { remove(keyTap, from: runLoop) }
    }

    public func currentFlags() -> CGEventFlags {
        CGEventSource.flagsState(.combinedSessionState)
    }

    // MARK: - Taps and thread

    private func makeTap(_ mask: CGEventMask) -> Tap? {
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: mask, callback: keyEventTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        else { return nil }
        return Tap(port: port, source: source)
    }

    private func remove(_ tap: Tap, from runLoop: CFRunLoop?) {
        CGEvent.tapEnable(tap: tap.port, enable: false)
        if let runLoop { CFRunLoopRemoveSource(runLoop, tap.source, .commonModes) }
        CFMachPortInvalidate(tap.port)
    }

    /// Starts "halo.hotkeys", which adds the modifier tap to its own run loop before running
    /// it (`CFRunLoopRun()` returns at once with no source), and waits until the run loop is
    /// published so `startKeyTap()` can use it.
    private func startThread() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            state.withLock { state in
                let runLoop = CFRunLoopGetCurrent()
                state.runLoop = runLoop
                if let tap = state.modifierTap { CFRunLoopAddSource(runLoop, tap.source, .commonModes) }
            }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "halo.hotkeys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    // MARK: - Callback

    /// Runs on "halo.hotkeys": reads the event and yields a value, nothing else.
    fileprivate func handle(type: CGEventType, event: CGEvent) {
        switch TapFilter.classify(type: type, userData: event.getIntegerValueField(.eventSourceUserData)) {
        case .ignoredOwn:
            return
        case .disabled(let reason):
            state.withLock { state in
                for tap in [state.modifierTap, state.keyTap].compactMap({ $0 }) {
                    CGEvent.tapEnable(tap: tap.port, enable: true)
                }
            }
            HaloLog.app.notice("hotkey tap=reenabled reason=\(reason.rawValue, privacy: .public)")
            continuation.yield(.tapDisabled(reason))
        case .event:
            let first = state.withLock { state in
                defer { state.delivered = true }
                return !state.delivered
            }
            if first { HaloLog.app.notice("hotkey delivered=first") }
            let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let machTime = event.timestamp
            switch type {
            case .flagsChanged:
                let flags = event.flags
                workAdmission?.willDeliverModifier(flags)
                let input = KeyEvent.flags(keyCode: keyCode, flags: flags, machTime: machTime)
                if case .terminated = continuation.yield(input) { workAdmission?.finishHandling(input) }
            case .keyDown:
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                continuation.yield(
                    .keyDown(keyCode: keyCode, flags: event.flags, isRepeat: isRepeat, machTime: machTime))
            case .keyUp:
                continuation.yield(.keyUp(keyCode: keyCode, machTime: machTime))
            default:
                return
            }
        }
    }
}

/// The C callback for both taps. A listen-only tap's return value is ignored; the event is
/// passed back unchanged.
private func keyEventTapCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let userInfo {
        Unmanaged<KeyEventTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
