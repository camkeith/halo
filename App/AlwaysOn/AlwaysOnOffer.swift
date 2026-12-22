import HaloCore

/// Whether this build offers Always-on at all (add-always-on D4, D16).
///
/// The controls are built before some of the parts they need, so a build offers Always-on only when nothing in
/// `missing` is left. Until then no controller is made, no chord is registered and no pane shows: the feature is
/// absent, not broken. Each change that brings a part removes its line here.
nonisolated enum AlwaysOnOffer {
    /// What Always-on needs before a person may turn it on.
    enum Requirement: String, CaseIterable, Sendable {
        /// The heard store (tasks 2.1 to 2.7), which `AlwaysOnLibraryStore.swift` then maps onto.
        case store
        /// The speech service's flags-only `alwaysOn` session (task 4.1). Before it, the session keeps the samples
        /// and transcribes them as a dictation.
        case speechSession
        /// The menu bar's items and dot, and the floating bar's state (tasks 5.4, 5.5): recording is always visible.
        case visibleState
        /// The Always-on list and page (tasks 5.8, 5.9), where a conversation is read and deleted.
        case libraryPage
        /// An independent comparison of the consent text, the Privacy Policy and the Terms with the code (task 6.2).
        case auditedLegalText
    }

    static let missing: Set<Requirement> = [
        .store, .speechSession, .visibleState, .libraryPage, .auditedLegalText,
    ]

    /// Always-on is offered: this edition allows it (`AlwaysOnState.isOffered()`) and nothing it needs is missing.
    static var isEnabled: Bool { AlwaysOnState.isOffered() && missing.isEmpty }
}
