import Carbon.HIToolbox
import CoreGraphics

/// A temporary key that Halo registers only while a session needs it (add-dictation D4), or while the notch dial is
/// pinned (improve-notch-island D17).
public enum SessionKey: Sendable, Hashable, CaseIterable {
    /// Space with the Fn modifier during a push-to-talk Fn hold: locks hands-free.
    case space
    /// Esc while a session is listening, paused or finalizing: cancels. While the dial is pinned: closes the dial.
    case escape
    /// The pause chord while a locked session is listening or paused.
    case pause
    /// The bare arrows and Return while the dial is pinned: move the focus ring and activate (D17).
    case dialLeft, dialRight, dialUp, dialDown, dialReturn

    /// The five keys only a pinned dial registers.
    public static let dialKeys: Set<SessionKey> = [.dialLeft, .dialRight, .dialUp, .dialDown, .dialReturn]
}

/// What a pinned dial does with a key (improve-notch-island D17).
public enum DialKey: Sendable, Equatable {
    case left, right, up, down
    /// Return: the focused control runs.
    case activate
    /// Esc, or any key that is not a pinned key: the dial closes.
    case close
}

/// Where a session key press goes (D17): the dictation machine, or the pinned dial.
public enum SessionKeyRoute: Sendable, Equatable {
    case lockHandsFree
    case cancel
    case pause
    case dial(DialKey)
}

public enum SessionKeys {
    /// The keys that must be registered for `snapshot`, a pure function of the machine state
    /// (D4 invariants): Space only while the key is Fn, Fn is held in a push-to-talk session
    /// it started, the chord is not held, it is no voice command and Fn+Space is on; Esc only while a session is
    /// listening, paused or finalizing; pause only while a locked session is listening or
    /// paused; nothing when no session exists.
    ///
    /// While the notch dial is pinned (`dialPinned`), the arrows, Return and Esc are added; Esc is one registration
    /// whichever needs it (improve-notch-island D17).
    public static func desired(
        for snapshot: MachineSnapshot, keySpace: Bool, key: DictationKey, chordHeld: Bool, dialPinned: Bool = false
    ) -> Set<SessionKey> {
        var keys = Set<SessionKey>()
        if !snapshot.isIdle { keys.insert(.escape) }
        if dialPinned { keys.formUnion(SessionKey.dialKeys.union([.escape])) }
        guard let active = snapshot.active else { return keys }
        if active.mode != .pushToTalk { keys.insert(.pause) }
        if key == .fn, keySpace, snapshot.keyHeld, !chordHeld, active.mode == .pushToTalk, !active.isPaused,
            !active.startedByChord, !active.isCommand
        {
            keys.insert(.space)
        }
        return keys
    }

    /// Where a press of `key` goes (D17): while the dial is pinned Esc closes the dial and never cancels; with the
    /// dial closed Esc cancels a dictation as before.
    public static func route(_ key: SessionKey, dialPinned: Bool) -> SessionKeyRoute {
        switch key {
        case .space: .lockHandsFree
        case .pause: .pause
        case .escape: dialPinned ? .dial(.close) : .cancel
        case .dialLeft: .dial(.left)
        case .dialRight: .dial(.right)
        case .dialUp: .dial(.up)
        case .dialDown: .dial(.down)
        case .dialReturn: .dial(.activate)
        }
    }

    /// Whether a key-down the listen-only key tap saw is one of a pinned dial's six keys (bare Esc, arrows or
    /// Return). Any other key-down unpins the dial (D17). Only the key code and the modifier bits are compared; no
    /// key text is read.
    public static func isPinnedDialKey(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        guard flags.intersection(modifiers).isEmpty else { return false }
        return pinnedKeyCodes.contains(Int(keyCode))
    }

    private static let pinnedKeyCodes: Set<Int> = [
        kVK_Escape, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Return,
    ]
}

/// The registration seam for session keys: the live `CarbonSessionHotkeys`, or a fake in
/// tests. Both calls take effect before they return.
@MainActor
public protocol HotkeyRegistering: AnyObject {
    /// Registers `key`; false when macOS refuses it.
    @discardableResult func register(_ key: SessionHotkey) -> Bool
    func unregister(_ key: SessionHotkey)
}

extension CarbonSessionHotkeys: HotkeyRegistering {}

/// Applies the difference between the registered session keys and the desired set after
/// every transition, synchronously through `HotkeyRegistering` (D4, K18).
@MainActor
public final class SessionKeyRegistrar {
    private let registering: any HotkeyRegistering
    /// The stored pause chord (the `pauseDictation` shortcut as a plain value); nil when none
    /// is recorded, and then `pause` is never registered. A change takes effect at the next
    /// `apply(_:)`.
    public var pauseChord: SessionHotkey?
    private var applied: [SessionKey: SessionHotkey] = [:]

    public init(_ registering: any HotkeyRegistering, pauseChord: SessionHotkey?) {
        self.registering = registering
        self.pauseChord = pauseChord
    }

    /// The session keys registered right now.
    public var registered: Set<SessionKey> { Set(applied.keys) }

    /// The chords registered right now, which a conflict probe skips
    /// (add-onboarding-shortcuts D7).
    public var registeredHotkeys: Set<SessionHotkey> { Set(applied.values) }

    /// Unregisters what is no longer desired (or whose chord changed), then registers what is
    /// missing. A refused registration is retried at the next call.
    public func apply(_ desired: Set<SessionKey>) {
        var target: [SessionKey: SessionHotkey] = [:]
        for key in desired {
            if let hotkey = hotkey(for: key) { target[key] = hotkey }
        }
        for (key, hotkey) in applied where target[key] != hotkey {
            registering.unregister(hotkey)
            applied[key] = nil
        }
        for (key, hotkey) in target where applied[key] == nil {
            if registering.register(hotkey) { applied[key] = hotkey }
        }
    }

    /// The session key a Carbon press belongs to, or nil.
    public func key(for hotkey: SessionHotkey) -> SessionKey? {
        applied.first { $0.value == hotkey }?.key
    }

    private func hotkey(for key: SessionKey) -> SessionHotkey? {
        switch key {
        case .space: .fnSpace
        case .escape: .escape
        case .pause: pauseChord
        case .dialLeft: .dialLeft
        case .dialRight: .dialRight
        case .dialUp: .dialUp
        case .dialDown: .dialDown
        case .dialReturn: .dialReturn
        }
    }
}
