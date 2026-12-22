import Carbon.HIToolbox
import CoreGraphics
import Dispatch

/// Posts Halo's key events to one process (add-dictation design.md D8, paste steps 4 and 5,
/// and "Typing"; one Delete for a voice command's Undo). An actor on its own serial queue (D2): the 4 ms gaps and the 5 ms modifier
/// polls block that queue, never the cooperative pool or the main thread. Events come from a
/// `.privateState` source, carry explicit flags and Halo's marker (`TapFilter.marker`), and go
/// to the target with `CGEventPostToPid`, never to the HID or session tap (but see `livePost`).
public actor KeyPoster {
    /// The modifiers that must be up before the chord: Command, Option, Control, Shift, Fn.
    public static let heldMask: CGEventFlags = [
        .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn,
    ]
    /// `CGEventPostToPid`. The store edition posts to the session instead, the only call with evidence of working in
    /// App Sandbox (add-macos-testflight D3); its paste gate has just checked that the target is frontmost.
    public static let livePost: @Sendable (CGEvent, pid_t) -> Void = { event, pid in
        #if HALO_APP_STORE
            event.post(tap: .cgSessionEventTap)
        #else
            event.postToPid(pid)
        #endif
    }
    static let gapMicroseconds: UInt32 = 4_000
    static let pollMicroseconds: UInt32 = 5_000

    private let queue = DispatchSerialQueue(label: "io.github.camkeith.halo.keyposter")
    private let flags: @Sendable () -> CGEventFlags
    private let post: @Sendable (CGEvent, pid_t) -> Void

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// - Parameters:
    ///   - flags: the physical modifier state; live is the combined session state.
    ///   - post: delivers one event to a pid; live is `livePost`. Tests record instead.
    public init(
        flags: @escaping @Sendable () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) },
        post: @escaping @Sendable (CGEvent, pid_t) -> Void = KeyPoster.livePost
    ) {
        self.flags = flags
        self.post = post
    }

    /// Polls every 5 ms until none of `heldMask` is down, at most `timeout`; false when it
    /// timed out (the caller posts anyway, with explicit flags). Returns as soon as `proceed`
    /// is false, so a cancel during the wait does not sit out the rest of the timeout.
    public func waitForModifierRelease(
        timeout: Duration = .seconds(1), proceed: @escaping @Sendable () -> Bool = { true }
    ) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !flags().intersection(Self.heldMask).isEmpty {
            if !proceed() { return false }
            if ContinuousClock.now >= deadline { return false }
            usleep(Self.pollMicroseconds)
        }
        return true
    }

    /// Command down, V down, V up, Command up, 4 ms apart, to `pid`. False, and nothing is
    /// posted, when `proceed` is false at the start of this call (the chord is already awaited).
    public func postPaste(
        keyCode: CGKeyCode, to pid: pid_t, proceed: @escaping @Sendable () -> Bool = { true }
    ) -> Bool {
        guard proceed() else { return false }
        for (index, event) in Self.pasteEvents(keyCode: keyCode).enumerated() {
            if index > 0 { usleep(Self.gapMicroseconds) }
            post(event, pid)
        }
        return true
    }

    /// One press of the Delete key, 4 ms long, to `pid`: it deletes what is selected there. False, and nothing is
    /// posted, when `proceed` is false at the start of this call.
    public func pressDelete(to pid: pid_t, proceed: @escaping @Sendable () -> Bool = { true }) -> Bool {
        guard proceed() else { return false }
        for (index, event) in Self.deleteEvents().enumerated() {
            if index > 0 { usleep(Self.gapMicroseconds) }
            post(event, pid)
        }
        return true
    }

    /// The text as Unicode key events in `UnicodeTyper` chunks, 4 ms apart, to `pid`. False,
    /// and nothing is posted, when `proceed` is false at the start of this call.
    public func type(_ text: String, to pid: pid_t, proceed: @escaping @Sendable () -> Bool = { true }) -> Bool {
        guard proceed() else { return false }
        for (index, chunk) in UnicodeTyper.chunks(text).enumerated() {
            if index > 0 { usleep(Self.gapMicroseconds) }
            for event in Self.unicodeEvents(chunk) { post(event, pid) }
        }
        return true
    }

    /// Pure: the four chord events. Only Command down, V down and V up carry a flag, Command.
    public static func pasteEvents(keyCode: CGKeyCode) -> [CGEvent] {
        let command = CGKeyCode(kVK_Command)
        let steps: [(CGKeyCode, Bool, CGEventFlags)] = [
            (command, true, .maskCommand), (keyCode, true, .maskCommand),
            (keyCode, false, .maskCommand), (command, false, []),
        ]
        let source = makeSource()
        return steps.compactMap { key, down, flags in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return nil }
            return marked(event, flags: flags)
        }
    }

    /// Pure: Delete down and up, with no flags.
    public static func deleteEvents() -> [CGEvent] {
        let source = makeSource()
        return [true, false].compactMap { down in
            CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: down)
                .map { marked($0, flags: []) }
        }
    }

    /// Pure: a key down and key up carrying one chunk's Unicode string, with no flags.
    public static func unicodeEvents(_ chunk: [UInt16]) -> [CGEvent] {
        let source = makeSource()
        return [true, false].compactMap { down in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return nil }
            event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            return marked(event, flags: [])
        }
    }

    private static func makeSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .privateState)
        source?.userData = TapFilter.marker
        return source
    }

    private static func marked(_ event: CGEvent, flags: CGEventFlags) -> CGEvent {
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: TapFilter.marker)
        return event
    }
}
