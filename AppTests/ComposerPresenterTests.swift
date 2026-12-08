import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// A dictation into the Ask composer shows neither the floating bar nor the island, whichever surface Show Halo in
/// chose; a system dictation still shows on the chosen one (add-ask D13). `FloatingBarController.sync()` and
/// `IslandHost`'s `refresh()` and `commitListeningFrame()` decide through these rules.
@Suite @MainActor struct ComposerPresenterTests {
    /// What each surface draws for one session: the island first, then the bar, which yields to a shown island.
    private func shown(_ surface: HaloSurface, _ presenter: DictationPresenter) -> (island: Bool, bar: Bool) {
        let island = DictationSurfaces.islandShows(
            surface: surface, hideState: .shown, locked: false, presenter: presenter)
        return (island, DictationSurfaces.barShows(yieldsToIsland: island, presenter: presenter))
    }

    @Test(arguments: [HaloSurface.island, .floatingBar])
    func composerSessionShowsNoBarOrIsland(surface: HaloSurface) {
        let shown = shown(surface, .composer)
        #expect(!shown.island)
        #expect(!shown.bar)
    }

    @Test func systemSessionShowsTheChosenSurface() {
        let island = shown(.island, .system)
        #expect(island.island)
        #expect(!island.bar)
        let bar = shown(.floatingBar, .system)
        #expect(!bar.island)
        #expect(bar.bar)
    }

    @Test func hiddenOrLockedKeepsTheIslandHidden() {
        for hideState in [CaptureHideState.hiddenUntilNextLaunch, .hiddenForOneHour, .hiddenWhilePresenting] {
            let shows = DictationSurfaces.islandShows(
                surface: .island, hideState: hideState, locked: false, presenter: .system)
            #expect(!shows)
        }
        #expect(!DictationSurfaces.islandShows(surface: .island, hideState: .shown, locked: true, presenter: .system))
    }
}
