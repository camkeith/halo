import HaloPlatform
import HaloUI

/// Which surface draws dictation (add-ask D13). A session into Halo's own field, the Ask composer, is drawn by the
/// composer's live capsule, so neither the floating bar nor the island shows it.
enum DictationSurfaces {
    /// The island shows dictation: it is the chosen surface, not hidden by the owner or the locked screen, and the
    /// session is the system's.
    static func islandShows(
        surface: HaloSurface, hideState: CaptureHideState, locked: Bool, presenter: DictationPresenter
    ) -> Bool {
        presenter == .system && surface == .island && hideState == .shown && !locked
    }

    /// The floating bar shows dictation: the island does not, and the session is the system's.
    static func barShows(yieldsToIsland: Bool, presenter: DictationPresenter) -> Bool {
        presenter == .system && !yieldsToIsland
    }
}
