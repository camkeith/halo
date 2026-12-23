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

    /// "Hide Until Tomorrow" says tomorrow: opening Halo again the same day does not bring the part back.
    @Test func hidingSinceYesterdayOutlastsAQuit() {
        let defaults = LibraryTestStore.defaults()
        func launch(at date: Date) -> LibraryWindowModel {
            LibraryWindowModel(
                store: nil, defaults: defaults, calendar: LibraryFixtures.calendar, currentDate: { date },
                notificationCenter: NotificationCenter())
        }
        #expect(!launch(at: LibraryFixtures.now).state.hidesYesterday)
        launch(at: LibraryFixtures.now).hideHomeYesterday()
        #expect(launch(at: LibraryFixtures.now.addingTimeInterval(60)).state.hidesYesterday)
        #expect(!launch(at: LibraryFixtures.now.addingTimeInterval(86_400)).state.hidesYesterday)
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

    /// SwiftUI can show a new Overview before the old one leaves; the late disappearance never lets the calendar go.
    @Test func aReplacedOverviewLeavingLateKeepsTheCalendar() {
        let section = CalendarSectionHarness().section
        let old = UUID()
        let replacement = UUID()
        section.homeAppeared(old)
        section.homeAppeared(replacement)
        section.homeDisappeared(old)
        #expect(section.homeShown)
        section.homeDisappeared(replacement)
        #expect(!section.homeShown)
    }

    /// The now and next line can open Calendar for the first time: the event it names stays the place it scrolls to,
    /// not the time of day a first opening scrolls to.
    @Test func aJumpFromHomeSurvivesCalendarsFirstAppearance() async throws {
        let harness = CalendarSectionHarness(events: [
            CalendarModelHarness.event("late", title: "1:1 with Jon", day: 9, hour: 16)
        ])
        let section = harness.section
        section.setWindowVisible(true)
        section.setHomeShown(true)
        try #require(await eventually { HomeOverviewRoot.nowNext(section)?.next == CalendarModelHarness.key("late") })
        section.jump(to: CalendarModelHarness.key("late"))
        section.setHomeShown(false)
        section.setVisible(true)
        defer { section.setVisible(false) }
        #expect(section.scrollRequest.minute == 15 * 60 + 30)
        #expect(section.model.scrollAnchor.minute == 15 * 60 + 30)
    }

    /// "Nothing else today" is not something that is on, so it draws no line and no Now part.
    @Test func aDayWithNoEventLeftHasNoCalendarLine() async {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.setWindowVisible(true)
        section.setHomeShown(true)
        defer { section.setHomeShown(false) }
        #expect(await eventually { section.nowNext != nil })
        #expect(HomeOverviewRoot.nowNext(section) == nil)
    }
}
