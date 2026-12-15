import Foundation
import Observation

/// Whether the owner has seen the row "Ask from any app with ⌃⌘K" (the Ask landing's one-time row or Settings › Ask)
/// and kept it checked (add-ask D12). Halo registers the Quick Ask chord only after both.
@MainActor @Observable public final class QuickAskChordState {
    public enum Key {
        public static let seen = "ask.quickAskChordSeen"
        public static let checked = "ask.quickAskChordChecked"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// The owner has seen the row. Default false.
    public var seen: Bool {
        didSet { defaults.set(seen, forKey: Key.seen) }
    }

    /// The row's checkbox. Default true, as the row first shows it.
    public var checked: Bool {
        didSet { defaults.set(checked, forKey: Key.checked) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        seen = defaults.bool(forKey: Key.seen)
        checked = defaults.object(forKey: Key.checked) as? Bool ?? true
    }
}

/// The `KeyboardShortcuts` side of the Quick Ask chord as closures, so tests pass a probe (D12).
public struct QuickAskRegistration {
    /// Installs the chord's handler, which registers the recorded shortcut with macOS.
    public var register: @MainActor (_ onPress: @escaping @MainActor () -> Void) -> Void
    /// Removes the handler, which unregisters the shortcut.
    public var unregister: @MainActor () -> Void
    /// True when a shortcut is recorded for Quick Ask.
    public var hasShortcut: @MainActor () -> Bool
    /// True when the shortcut is registered and will fire (`KeyboardShortcuts.isEnabled(for:)`).
    public var isEnabled: @MainActor () -> Bool

    public init(
        register: @escaping @MainActor (_ onPress: @escaping @MainActor () -> Void) -> Void,
        unregister: @escaping @MainActor () -> Void,
        hasShortcut: @escaping @MainActor () -> Bool,
        isEnabled: @escaping @MainActor () -> Bool
    ) {
        self.register = register
        self.unregister = unregister
        self.hasShortcut = hasShortcut
        self.isEnabled = isEnabled
    }
}

/// The Quick Ask chord (⌃⌘K by default): registered only once the owner has seen and kept checked its row, and
/// refused when macOS did not accept it (D12).
@MainActor @Observable public final class QuickAskShortcut {
    public let state: QuickAskChordState
    /// The chord is registered and fires; the status item and the dial name it only then.
    public private(set) var isRegistered = false
    /// Registering left the shortcut disabled: Settings › Ask says "macOS didn't accept ⌃⌘K. Record another
    /// shortcut." with the recorder open.
    public private(set) var quickAskChordRefused = false

    @ObservationIgnored private let registration: QuickAskRegistration
    @ObservationIgnored private let onPress: @MainActor () -> Void

    public init(
        state: QuickAskChordState, registration: QuickAskRegistration,
        onPress: @escaping @MainActor () -> Void
    ) {
        self.state = state
        self.registration = registration
        self.onPress = onPress
    }

    /// The owner saw the row and left it checked or unchecked it.
    public func rowSeen(checked: Bool) {
        state.seen = true
        state.checked = checked
        apply()
    }

    /// Registers or unregisters the chord from the stored state; call at launch and after the recorder changes it.
    public func apply() {
        guard state.seen, state.checked else {
            registration.unregister()
            isRegistered = false
            quickAskChordRefused = false
            return
        }
        registration.register(onPress)
        isRegistered = registration.isEnabled()
        quickAskChordRefused = !isRegistered && registration.hasShortcut()
    }
}
