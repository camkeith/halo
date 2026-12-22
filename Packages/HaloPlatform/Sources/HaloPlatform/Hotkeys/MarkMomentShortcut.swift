import Foundation

/// The Mark Moment chord (Option-Command-B by default), registered only while a meeting records and is not paused
/// (add-notch-meetings D14). Other apps use the same chord, so with no recording it stays theirs.
@MainActor public final class MarkMomentShortcut {
    /// The `KeyboardShortcuts` side as closures, so tests pass a probe.
    public struct Registration {
        /// Installs the chord's handler, which registers the recorded shortcut with macOS.
        public var register: @MainActor (_ onPress: @escaping @MainActor () -> Void) -> Void
        /// Removes the handler, which unregisters the shortcut.
        public var unregister: @MainActor () -> Void

        public init(
            register: @escaping @MainActor (_ onPress: @escaping @MainActor () -> Void) -> Void,
            unregister: @escaping @MainActor () -> Void
        ) {
            self.register = register
            self.unregister = unregister
        }
    }

    public private(set) var isRegistered = false
    private let registration: Registration
    private let onPress: @MainActor () -> Void

    public init(registration: Registration, onPress: @escaping @MainActor () -> Void) {
        self.registration = registration
        self.onPress = onPress
    }

    /// A meeting records now, or no longer does: it paused, stopped, or Halo is quitting.
    public func setRecording(_ recording: Bool) {
        guard recording != isRegistered else { return }
        isRegistered = recording
        if recording { registration.register(onPress) } else { registration.unregister() }
    }
}
