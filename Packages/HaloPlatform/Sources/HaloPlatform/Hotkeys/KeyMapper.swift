import Carbon.HIToolbox
import CoreGraphics

/// The key the user holds to dictate (add-dictation design.md D4).
public enum DictationKey: String, Sendable, Codable, CaseIterable {
    case fn
    case rightOption
    case rightCommand
    /// Control and Option held together (add-onboarding-shortcuts D2): no key code of its own, so
    /// it reaches the machine only through the chord path.
    case controlOption

    /// The key as Diagnostics, Settings and onboarding name it ("<Key>" in add-dictation design.md D14).
    public var displayName: String {
        switch self {
        case .fn: "Fn"
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        case .controlOption: "Control and Option"
        }
    }

    /// Whether this key is down in `flags`, the one key test shared by the dictation hotkey and the
    /// onboarding key caps (add-onboarding-shortcuts D2): Fn by the function flag, Right Option and
    /// Right Command by their device bits (the left keys never count), Control and Option when both
    /// device-independent flags are set.
    public func isDown(in flags: CGEventFlags) -> Bool {
        switch self {
        case .fn: flags.contains(.maskSecondaryFn)
        case .rightOption: flags.rawValue & KeyMapper.rightOptionBit != 0
        case .rightCommand: flags.rawValue & KeyMapper.rightCommandBit != 0
        case .controlOption: flags.contains(.maskControl) && flags.contains(.maskAlternate)
        }
    }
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
    /// Voice commands are on (add-voice-commands D13).
    public var commandsEnabled = false

    public private(set) var keyHeld = false
    public private(set) var chordHeld = false
    /// Control and Option went down as part of a wider chord (⌘ or ⇧ already down) and have not both been released
    /// since.
    private var chordSpent = false
    /// ⌘ or ⇧ was down at the last flags event.
    private var wasWidened = false
    /// The command key joined this hold (add-voice-commands D1): Control, or Command when the chord started the hold.
    /// It stays true until the hold ends, so letting the command key go first changes nothing.
    public private(set) var commandHeld = false
    /// The chord started this hold, so Control is already down.
    private var chordStarted = false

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
                keyHeld = key.isDown(in: flags)
            } else if keyHeld && !key.isDown(in: flags) {
                keyHeld = false
            }
            let wasChord = chordHeld
            let controlOption = flags.contains(.maskControl) && flags.contains(.maskAlternate)
            // While voice commands are on, ⌘ with the chord is their key (add-voice-commands D1).
            let widened = !flags.isDisjoint(with: commandsEnabled ? .maskShift : Self.chordWideners)
            let joined = widened && !wasWidened
            wasWidened = widened
            // Control and Option that go down with ⌘ or ⇧ already down are a menu chord (⌃⌥⌘1), never the
            // dictation chord, until one of them goes up, so letting go of ⌘ first does not start a session.
            chordSpent = controlOption && (chordSpent || (widened && !wasChord))
            chordHeld = chordAllowed && controlOption && !chordSpent
            if !wasHeld { chordStarted = !keyHeld }
            let hadCommand = commandHeld
            commandHeld =
                isHeld && (commandHeld || commandAllowed && flags.contains(chordStarted ? .maskCommand : .maskControl))
            switch (wasHeld, isHeld) {
            case (true, true) where wasChord && chordHeld && joined:
                // ⌘ or ⇧ joined a held chord: the machine discards the session this press started if it is still
                // within the minimum hold, and otherwise nothing changes (add-notes-live-editing D15).
                return .input(.chordWidened(at: machTime))
            // With `commandHeld` already true the controller feeds `commandJoined` right after the key-down.
            case (false, true): return .input(.keyDown(at: machTime, chord: !keyHeld))
            case (true, false): return .input(.keyUp(at: machTime))
            default: return commandHeld && !hadCommand ? .input(.commandJoined(at: machTime)) : .none
            }
        case .keyDown(let keyCode, _, let isRepeat, let machTime):
            guard isHeld, !isRepeat else { return .none }
            if keyHeld, key == .fn, keyCode == CGKeyCode(kVK_Space), !commandHeld { return .none }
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
        guard !isHeld else { return [] }
        commandHeld = false
        return [.keyUp(at: machTime)]
    }

    /// Modifiers that make Control and Option part of another chord (⌃⌥⌘1 is Heading 1 in a note): Control and
    /// Option pressed while either is down are not the chord, and either joining a held chord maps to
    /// `chordWidened` (add-notes-live-editing D15).
    public static let chordWideners: CGEventFlags = [.maskCommand, .maskShift]

    /// The chord counts when the fallback is on or Control and Option is the key itself, and
    /// never while VoiceOver runs.
    private var chordAllowed: Bool { (controlOption || key == .controlOption) && !voiceOverRunning }

    /// Right Option and Control together are VoiceOver's modifier too, so that pair stays VoiceOver's.
    private var commandAllowed: Bool {
        commandsEnabled && !(voiceOverRunning && key == .rightOption && !chordStarted)
    }

    /// The key's own key code; nil for Control and Option, so `keyHeld` never becomes true for it.
    static func keyCode(for key: DictationKey) -> CGKeyCode? {
        switch key {
        case .fn: CGKeyCode(kVK_Function)
        case .rightOption: CGKeyCode(kVK_RightOption)
        case .rightCommand: CGKeyCode(kVK_RightCommand)
        case .controlOption: nil
        }
    }

    static func independentFlag(for key: DictationKey) -> CGEventFlags {
        switch key {
        case .fn: .maskSecondaryFn
        case .rightOption: .maskAlternate
        case .rightCommand: .maskCommand
        case .controlOption: []
        }
    }
}
