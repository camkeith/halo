import Foundation
import HaloUI
import Testing

@testable import Halo

/// What the window model and the calendar keep for Home's Overview (add-home-dashboard D4 to D6).
@Suite @MainActor struct HomeOverviewModelTests {
    @MainActor private final class WallClock {
        var now = LibraryFixtures.now
    }

    @Test func attentionReachesTheWindowState() {
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        model.setAttention([.microphone, .typing])
        #expect(model.state.attention == [AttentionItem.microphone.row, AttentionItem.typing.row])
        model.setAttention([])
        #expect(model.state.attention.isEmpty)
    }

    @Test func hidingSinceYesterdayLastsUntilTheDayChanges() async throws {
        let wall = WallClock()
        let center = NotificationCenter()
        let model = LibraryWindowModel(
            store: nil, defaults: LibraryTestStore.defaults(), calendar: LibraryFixtures.calendar,
            currentDate: { wall.now }, notificationCenter: center)
        model.hideHomeYesterday()
        #expect(model.state.hidesYesterday)

        wall.now = LibraryFixtures.now.addingTimeInterval(86_400)
        center.post(name: .NSCalendarDayChanged, object: nil)
        for _ in 0..<200 where model.state.hidesYesterday { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.state.hidesYesterday)
    }

    /// Home keeps today's events live like the Calendar section, and lets them go like it too.
    @Test func homeAloneMakesTheCalendarVisible() {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.setWindowVisible(true)
        #expect(!section.model.service.isVisible)
        section.setHomeShown(true)
        #expect(section.model.service.isVisible)
        #expect(!section.sectionShown)
        section.setHomeShown(false)
        #expect(!section.model.service.isVisible)
    }
}
