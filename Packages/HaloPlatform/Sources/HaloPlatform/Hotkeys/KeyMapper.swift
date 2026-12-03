import Carbon.HIToolbox
import CoreGraphics

/// The key the user holds to dictate (add-dictation design.md D4).
public enum DictationKey: String, Sendable, Codable, CaseIterable {
    case fn
    case rightOption
    case rightCommand
}

/// What the key listener tells the mode state machine (D5). Times are raw mach ticks from
/// `KeyEvent.machTime`; the controller converts them once.
public enum MachineInput: Sendable, Equatable {
    /// The dictation key, or the Control and Option chord (`chord` true), went down.
    case keyDown(at: UInt64, chord: Bool)
    /// The dictation key or chord was released (or reconciled as released).
    case keyUp(at: UInt64)
    /// A non-modifier key went down while the key or chord was held.
    case otherKey(at: UInt64)
}

/// What one `KeyEvent` means for dictation.
public enum KeyMapping: Sendable, Equatable {
    case none
    case input(MachineInput)
    /// A tap was disabled: the controller compares the held keys with `currentFlags()`.
    case reconcile
}

/// Pure mapping from key events to machine inputs (D3, D4, D5). It tracks whether it
/// believes the dictation key and the chord are held; `reconcile(flags:at:)` releases what
/// macOS no longer reports held, so a lost key-up can never keep a session listening.
///
/// The key goes down only on a `flagsChanged` with its own key code, and goes up on any
/// `flagsChanged` that no longer carries it. Right Option and Right Command are read from
/// the device-dependent bits, so the left key never counts; `reconcile` reads the
/// device-independent bits, which `flagsState` always reports, so it may keep a key while
/// the other side is held but never releases a key that is still down.
public struct KeyMapper: Sendable {
    public var key: DictationKey
    /// The Control and Option fallback chord is on.
    public var controlOption: Bool
    /// VoiceOver runs: Control and Option are its modifier, so the chord is ignored.
    public var voiceOverRunning: Bool

    public private(set) var keyHeld = false
    public private(set) var chordHeld = false

    /// The dictation key or the chord is believed held.
    public var isHeld: Bool { keyHeld || chordHeld }

    public init(key: DictationKey = .fn, controlOption: Bool = false, voiceOverRunning: Bool = false) {
        self.key = key
        self.controlOption = controlOption
        self.voiceOverRunning = voiceOverRunning
    }

    /// `NX_DEVICERALTKEYMASK` and `NX_DEVICERCMDKEYMASK` (IOKit `IOLLEvent.h`).
    static let rightOptionBit: UInt64 = 0x40
    static let rightCommandBit: UInt64 = 0x10

    public mutating func map(_ event: KeyEvent) -> KeyMapping {
        switch event {
        case .flags(let keyCode, let flags, let machTime):
            let wasHeld = isHeld
            if keyCode == Self.keyCode(for: key) {
                keyHeld = Self.isDown(key, flags)
            } else if keyHeld && !Self.isDown(key, flags) {
                keyHeld = false
            }
            chordHeld = chordAllowed && flags.contains(.maskControl) && flags.contains(.maskAlternate)
            switch (wasHeld, isHeld) {
            case (false, true): return .input(.keyDown(at: machTime, chord: !keyHeld))
            case (true, false): return .input(.keyUp(at: machTime))
            default: return .none
            }
        case .keyDown(let keyCode, _, let isRepeat, let machTime):
            guard isHeld, !isRepeat else { return .none }
            if keyHeld, key == .fn, keyCode == CGKeyCode(kVK_Space) { return .none }
            return .input(.otherKey(at: machTime))
        case .keyUp:
            return .none
        case .tapDisabled:
            return .reconcile
        }
    }

    /// Releases the key and chord that `flags` (from `currentFlags()`) no longer carries.
    /// Call it on every event before `map(_:)`, with that event's `machTime`: inside the tap
    /// callback the combined session state does not yet include the current event (task 3.4),
    /// so a reconcile after mapping could release the key the event just pressed. Also call it
    /// for `.reconcile` and on the controller's 250 ms check, with the current time.
    public mutating func reconcile(flags: CGEventFlags, at machTime: UInt64) -> [MachineInput] {
        guard isHeld else { return [] }
        if keyHeld && !flags.contains(Self.independentFlag(for: key)) { keyHeld = false }
        if chordHeld && !(flags.contains(.maskControl) && flags.contains(.maskAlternate)) { chordHeld = false }
        return isHeld ? [] : [.keyUp(at: machTime)]
    }

    private var chordAllowed: Bool { controlOption && !voiceOverRunning }

    static func keyCode(for key: DictationKey) -> CGKeyCode {
        switch key {
        case .fn: CGKeyCode(kVK_Function)
        case .rightOption: CGKeyCode(kVK_RightOption)
        case .rightCommand: CGKeyCode(kVK_RightCommand)
        }
    }

    static func isDown(_ key: DictationKey, _ flags: CGEventFlags) -> Bool {
        switch key {
        case .fn: flags.contains(.maskSecondaryFn)
        case .rightOption: flags.rawValue & rightOptionBit != 0
        case .rightCommand: flags.rawValue & rightCommandBit != 0
        }
    }

    static func independentFlag(for key: DictationKey) -> CGEventFlags {
        switch key {
        case .fn: .maskSecondaryFn
        case .rightOption: .maskAlternate
        case .rightCommand: .maskCommand
        }
    }
}
