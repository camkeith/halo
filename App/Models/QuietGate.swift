import Foundation

/// Whether background model work must wait (add-model-self-test D7), shaped like the app's dictation guard: `isHeld`
/// reads it now and `heldChanges` reports each change. One consumer reads `heldChanges`. The app builds it from
/// `ResourceCoordinator.isGuardHeld` and `guardChanges()` (add-llm-service D9).
struct QuietGate {
    var isHeld: @MainActor () -> Bool
    var heldChanges: AsyncStream<Bool>

    /// A gate that is never held (the Debug probe, and Try it before onboarding binds it).
    static func alwaysOpen() -> QuietGate {
        QuietGate(isHeld: { false }, heldChanges: AsyncStream { $0.finish() })
    }
}
