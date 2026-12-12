/// A temporary key that Halo registers only while a session needs it (add-dictation D4).
public enum SessionKey: Sendable, Hashable, CaseIterable {
    /// Space with the Fn modifier during a push-to-talk Fn hold: locks hands-free.
    case space
    /// Esc while a session is listening, paused or finalizing: cancels.
    case escape
    /// The pause chord while a locked session is listening or paused.
    case pause
}

public enum SessionKeys {
    /// The keys that must be registered for `snapshot`, a pure function of the machine state
    /// (D4 invariants): Space only while the key is Fn, Fn is held in a push-to-talk session
    /// it started, the chord is not held and Fn+Space is on; Esc only while a session is
    /// listening, paused or finalizing; pause only while a locked session is listening or
    /// paused; nothing when no session exists.
    public static func desired(
        for snapshot: MachineSnapshot, keySpace: Bool, key: DictationKey, chordHeld: Bool
    ) -> Set<SessionKey> {
        var keys = Set<SessionKey>()
        if !snapshot.isIdle { keys.insert(.escape) }
        guard let active = snapshot.active else { return keys }
        if active.mode != .pushToTalk { keys.insert(.pause) }
        if key == .fn, keySpace, snapshot.keyHeld, !chordHeld, active.mode == .pushToTalk, !active.isPaused,
            !active.startedByChord
        {
            keys.insert(.space)
        }
        return keys
    }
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
        }
    }
}
