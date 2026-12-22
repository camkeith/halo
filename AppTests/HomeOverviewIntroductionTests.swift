import Foundation
import HaloUI
import Testing

@testable import Halo

/// Everyone lands on Home's Overview once, and a choice made afterwards is kept (add-home-dashboard D2).
@Suite @MainActor struct HomeOverviewIntroductionTests {
    @Test func aStoredListModeGivesOverviewOnce() {
        let defaults = LibraryTestStore.defaults()
        defaults.set("list", forKey: "library.mode.home")
        #expect(LibraryWindowModel(store: nil, defaults: defaults).state.mode(for: .home) == .overview)

        let first = LibraryWindowModel(store: nil, defaults: defaults)
        first.state.setMode(.timeline)
        #expect(defaults.string(forKey: "library.mode.home") == "timeline")
        #expect(LibraryWindowModel(store: nil, defaults: defaults).state.mode(for: .home) == .timeline)
    }

    @Test func aFreshDomainGivesOverviewAndWritesNoMode() {
        let defaults = LibraryTestStore.defaults()
        #expect(LibraryWindowModel(store: nil, defaults: defaults).state.mode(for: .home) == .overview)
        #expect(defaults.string(forKey: "library.mode.home") == nil)
        #expect(defaults.bool(forKey: HomeOverviewIntroduction.doneKey))
    }
}
