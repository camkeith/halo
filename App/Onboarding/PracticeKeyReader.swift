import AppKit
import Carbon.HIToolbox
import HaloPlatform

/// One key event of the onboarding window, read for the Shortcuts step's practice (add-onboarding-shortcuts D3): the
/// dictation keys physically down, by the same `DictationKey.isDown(in:)` test the hotkey uses, and for a key-down
/// the chord pressed as a Carbon key code and modifiers, as Carbon would deliver it. It decodes no key bit itself.
/// Keys stay in memory and never reach a log.
struct PracticeKeyReader: Equatable {
    enum Kind: Equatable { case flagsChanged, keyDown, keyUp }

    let kind: Kind
    let keyCode: CGKeyCode
    let flags: CGEventFlags
    let isRepeat: Bool
    /// The dictation keys down after this event, in `DictationKey.allCases` order.
    let keysDown: [DictationKey]
    /// The chord pressed, for a key-down; nil otherwise.
    let pressed: SessionHotkey?
    /// The Carbon modifiers held, for matching a chord's modifiers as they are released.
    let carbonModifiers: UInt32

    /// Nil for an event type the practice does not read.
    init?(
        type: NSEvent.EventType, keyCode: UInt16, flags: UInt64, carbonModifiers: UInt32, isRepeat: Bool = false
    ) {
        switch type {
        case .flagsChanged: kind = .flagsChanged
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        default: return nil
        }
        self.keyCode = CGKeyCode(keyCode)
        self.flags = CGEventFlags(rawValue: flags)
        self.isRepeat = isRepeat
        self.carbonModifiers = carbonModifiers
        let cgFlags = self.flags
        keysDown = DictationKey.allCases.filter { $0.isDown(in: cgFlags) }
        pressed = kind == .keyDown ? SessionHotkey(keyCode: UInt32(keyCode), carbonModifiers: carbonModifiers) : nil
    }

    /// Reads a live event: its device-dependent flags from `cgEvent` (which carry the right-side bits) and its
    /// modifiers in Carbon form. Nil for an event type the practice does not read.
    init?(_ event: NSEvent) {
        guard let flags = event.cgEvent?.flags else { return nil }
        let isKey = event.type == .keyDown || event.type == .keyUp
        self.init(
            type: event.type, keyCode: event.keyCode, flags: flags.rawValue,
            carbonModifiers: Self.carbonModifiers(event.modifierFlags), isRepeat: isKey && event.isARepeat)
    }

    /// `NSEvent` modifier flags as Carbon modifiers, Fn included (`kEventKeyModifierFnMask`), so Fn + Space reads
    /// as `SessionHotkey.fnSpace`.
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers = 0
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.function) { modifiers |= Int(kEventKeyModifierFnMask) }
        return UInt32(modifiers)
    }

    /// The event for `KeyMapper`; the practice times inputs on its own clock, so the mach time is unused.
    var keyEvent: KeyEvent {
        switch kind {
        case .flagsChanged: .flags(keyCode: keyCode, flags: flags, machTime: 0)
        case .keyDown: .keyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat, machTime: 0)
        case .keyUp: .keyUp(keyCode: keyCode, machTime: 0)
        }
    }
}
