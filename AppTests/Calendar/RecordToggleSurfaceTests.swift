import AppKit
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// add-calendar-views D8, D19 and the Decisions entry that moves the Record toggle to add-calendar-links: on this
/// change's default router nothing about recording appears on any surface (the router, the Event menu, the popover
/// state and its actions), and an upcoming call keeps Join as its only Halo row.
@MainActor @Suite(.serialized) struct RecordToggleSurfaceTests {
    private let key = OccurrenceKey(itemID: "call", instance: .single)

    @Test func defaultRouterHidesEveryRecordAction() {
        let router = CalendarDefaultRouter(
            workspace: FakeCalendarWorkspace(),
            library: LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults()))
        for action: CalendarAction in [
            .recordIntent(key), .setRecordIntent(key, true), .setRecordIntent(key, false), .forgetRecordIntent(key),
            .openMeeting("m"), .openRecording("r"),
        ] {
            #expect(router.availability(action) == .hidden, "\(action)")
        }
        #expect(!router.isRecordIntentOn(key))
    }

    @Test func eventMenuOffersNothingAboutRecording() async throws {
        let harness = CalendarModelHarness(events: [
            FakeCalendar.event(
                FakeCalendar.fields(
                    "call", start: FakeCalendar.date(9, 11, 30), url: URL(string: "https://zoom.us/j/1")))
        ])
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let router = CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), library: library)
        _ = await harness.drawn(["call"])
        let occurrence = try #require(harness.model.occurrences[key])
        let items = CalendarEventActions.items(for: occurrence, now: FakeCalendar.date(9, 11), router: router)
        #expect(items.map(\.command.title) == ["Join Call", "Copy Link", "Open in Calendar"])
        #expect(!items.contains { $0.command.title.localizedCaseInsensitiveContains("record") })
    }

    @Test func popoverStateOfAnUpcomingCallKeepsJoinAsItsOnlyHaloRow() {
        var input = EventPopoverState.Input(start: FakeCalendar.date(9, 11, 30), end: FakeCalendar.date(9, 12, 30))
        input.callProvider = "Zoom"
        let state = EventPopoverState(input, now: FakeCalendar.date(9, 11))
        #expect(state.actions.contains(.join))
        #expect(!state.actions.contains { "\($0)".localizedCaseInsensitiveContains("record") })
        #expect(!state.rows.contains { "\($0)".localizedCaseInsensitiveContains("record") })
    }
}
