#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI

    /// Fixed Always-on windows for `make snapshots` (add-always-on task 6.1). Fixed content only, never user data, and
    /// nothing live: no controller, no recorder and no store.
    @MainActor enum AlwaysOnFixtures {
        /// The consent sheet with the default windows and chord.
        static func consentWindow(_ detector: AlwaysOnConsentState.Detector) -> NSWindow {
            AlwaysOnConsentWindowController.makeWindow(
                model: AlwaysOnConsentModel(
                    text: AlwaysOnConsentText(),
                    .init(detector: { detector }, download: { false }, accepted: {}, close: {})))
        }

        static let off = AlwaysOnSettingsViewState(spaceUsed: "1.2 GB", canDeleteAll: true)

        static let recording = AlwaysOnSettingsViewState(
            isOn: true, stateLine: AlwaysOnSettingsViewState.recordingLine, spaceUsed: "1.2 GB", canDeleteAll: true)

        static let paused = AlwaysOnSettingsViewState(
            isOn: true, stateLine: PauseReason.restartNeedsResume.words, offer: .resume, spaceUsed: "1.2 GB",
            canDeleteAll: true)

        static let shorterWindow = AlwaysOnSettingsViewState(
            isOn: true, stateLine: PauseReason.meeting.words, offer: .waits, spaceUsed: "1.2 GB",
            confirmation: AlwaysOnSettingsViewState.shortenText(count: 12, window: "30 days"), canDeleteAll: true)
    }
#endif
