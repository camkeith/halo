import Carbon.HIToolbox

/// A key and its exact Carbon modifiers (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`,
/// `kEventKeyModifierFnMask`),
/// registered only while a dictation session needs it (add-dictation design.md D4).
public struct SessionHotkey: Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32 = 0) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// Bare Esc: cancel while a session is listening, paused or finalizing.
    public static let escape = SessionHotkey(keyCode: UInt32(kVK_Escape))
    /// Fn+Space. Carbon matches the Fn bit of a key event, so a bare Space registration
    /// never fires for Fn+Space; this one fires only while Fn is held (spike S1).
    public static let fnSpace = SessionHotkey(
        keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(kEventKeyModifierFnMask))
    /// The bare arrows and Return, registered only while the notch dial is pinned (improve-notch-island D17).
    public static let dialLeft = SessionHotkey(keyCode: UInt32(kVK_LeftArrow))
    public static let dialRight = SessionHotkey(keyCode: UInt32(kVK_RightArrow))
    public static let dialUp = SessionHotkey(keyCode: UInt32(kVK_UpArrow))
    public static let dialDown = SessionHotkey(keyCode: UInt32(kVK_DownArrow))
    public static let dialReturn = SessionHotkey(keyCode: UInt32(kVK_Return))
}

/// Halo's own Carbon hotkey adapter for the session-only keys (D4). It registers and
/// unregisters synchronously, so a key is never left registered after `unregister(_:)`
/// returns (unlike KeyboardShortcuts' event stream for a shortcut, whose teardown runs in a
/// later main-actor task). Presses arrive on the main run loop through `onPress`.
@MainActor
public final class CarbonSessionHotkeys {
    /// "HALO": the signature of every hotkey this adapter registers, and the marker on
    /// events Halo posts.
    public static let signature: OSType = 0x4841_4C4F

    private let onPress: @MainActor (SessionHotkey) -> Void
    private var handler: EventHandlerRef?
    private var registrations: [SessionHotkey: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var nextID: UInt32 = 1

    public init(onPress: @escaping @MainActor (SessionHotkey) -> Void) {
        self.onPress = onPress
        installHandler()
    }

    isolated deinit {
        for registration in registrations.values { UnregisterEventHotKey(registration.ref) }
        if let handler { RemoveEventHandler(handler) }
    }

    /// The keys registered right now.
    public var registered: Set<SessionHotkey> { Set(registrations.keys) }

    /// Registers `key`; returns false when macOS refuses it. Registering twice is a no-op.
    @discardableResult
    public func register(_ key: SessionHotkey) -> Bool {
        if registrations[key] != nil { return true }
        let id = nextID
        nextID &+= 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            key.keyCode, key.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        registrations[key] = (id, ref)
        return true
    }

    /// Unregisters `key` before returning; a key that is not registered is ignored.
    public func unregister(_ key: SessionHotkey) {
        guard let registration = registrations.removeValue(forKey: key) else { return }
        UnregisterEventHotKey(registration.ref)
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetEventDispatcherTarget(), carbonHotkeyHandler, 1, &spec, userData, &handler)
    }

    /// Handles a press; false when the press is not one of this adapter's hotkeys.
    fileprivate func handle(_ hotKeyID: EventHotKeyID) -> Bool {
        guard hotKeyID.signature == Self.signature,
            let key = registrations.first(where: { $0.value.id == hotKeyID.id })?.key
        else { return false }
        onPress(key)
        return true
    }
}

/// The C handler: it runs on the main run loop, where the Carbon event dispatcher lives.
/// It returns `eventNotHandledErr` for any other signature, so KeyboardShortcuts' own
/// handler still sees its hotkeys.
private func carbonHotkeyHandler(
    _ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr else { return OSStatus(eventNotHandledErr) }
    let address = UInt(bitPattern: userData)
    let handled = MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
        return Unmanaged<CarbonSessionHotkeys>.fromOpaque(pointer).takeUnretainedValue().handle(hotKeyID)
    }
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
