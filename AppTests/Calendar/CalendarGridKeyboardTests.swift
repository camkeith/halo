import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// The Week grid's Tab, arrow, Return and Esc keys (add-calendar-views D20, "Grid keyboard").
@MainActor @Suite(.serialized) struct CalendarGridKeyboardTests {
    private static func event(_ id: String, _ day: Int, _ hour: Int, _ minute: Int = 0, minutes: Int = 60)
        -> FakeCalendarDatabase.Event
    {
        FakeCalendar.event(
            FakeCalendar.fields(id, title: id, start: FakeCalendar.date(day, hour, minute), minutes: minutes))
    }

    @Test func tabVisitsTheWeekInTimeOrderAndReturnOpensAMoreBlock() async throws {
        let offsite = FakeCalendar.event(
            FakeCalendar.fields("offsite", start: FakeCalendar.date(8), end: FakeCalendar.date(9), allDay: true))
        let rig = try CalendarGridRig(
            events: [Self.event("monday", 7, 9), offsite, Self.event("friday", 11, 8)]
                + ["a", "b", "c", "d"].map { Self.event($0, 9, 10) })
        defer { rig.close() }
        _ = try await rig.ready(["monday", "offsite", "friday", "a", "b", "c", "d"])
        let model = rig.model

        func stop() -> String? {
            if let first = model.focusedMore { return "more, \(first.itemID)" }
            if case .event(let key)? = model.selection { return key.itemID }
            return nil
        }
        var order: [String] = []
        for _ in 0..<12 {
            try rig.pressTab()
            guard let now = stop(), now != order.last else { break }
            order.append(now)
        }
        #expect(order.prefix(2) == ["monday", "offsite"])
        #expect(order.last == "friday", "Tab past the last event leaves the grid with the selection kept: \(order)")
        let more = order.filter { $0.hasPrefix("more") }
        #expect(more.count == 1, "The cluster has one \"+N more\" stop: \(order)")

        // Shift-Tab goes back; Return on "+N more" opens the cluster's list.
        try #require(rig.window.makeFirstResponder(rig.section.popovers.weekGrid))
        try rig.pressTab(.shift)
        #expect(stop() == more.first)
        #expect(model.selection == nil)
        try rig.pressReturn()
        try #require(await eventually { rig.child != nil })
        #expect(model.openPopover == nil, "The list opens, not one event.")
        rig.section.popovers.dismissOverflow()
    }

    @Test func arrowsMoveTheSlotCursorAndTheStripAtTheEdge() async throws {
        let rig = try CalendarGridRig(events: [Self.event("thursday", 10, 13)])
        defer { rig.close() }
        _ = try await rig.ready(["thursday"])
        let model = rig.model

        // The first arrow places the cursor at the current half hour; then 30 minutes and a day per press.
        try rig.press(.down)
        #expect(model.slotCursor == FakeCalendar.date(9, 11))
        try rig.press(.down)
        #expect(model.slotCursor == FakeCalendar.date(9, 11, 30))
        try rig.press(.right)
        #expect(model.slotCursor == FakeCalendar.date(10, 11, 30))
        #expect(model.selection == nil)

        // Tab selects the next event after the cursor; Esc puts the cursor back at the event's start.
        try rig.pressTab()
        #expect(model.selection == .event(CalendarGridRig.key("thursday")))
        try rig.pressEscape()
        #expect(model.selection == nil)
        #expect(model.slotCursor == FakeCalendar.date(10, 13))

        for _ in 0..<3 { try rig.press(.right) }
        #expect(model.slotCursor == FakeCalendar.date(13, 13))
        #expect(model.period.interval.start == FakeCalendar.date(7))
        try rig.press(.right)
        #expect(model.slotCursor == FakeCalendar.date(14, 13))
        #expect(await eventually { model.period.interval.start == FakeCalendar.date(8) })
    }

    @Test func arrowsSelectTheNearestEvent() async throws {
        let rig = try CalendarGridRig(events: [
            Self.event("early", 9, 9), Self.event("late", 9, 14), Self.event("friday", 11, 13, 30),
        ])
        defer { rig.close() }
        _ = try await rig.ready(["early", "late", "friday"])
        let model = rig.model
        model.selection = .event(CalendarGridRig.key("early"))
        try rig.press(.down)
        #expect(model.selection == .event(CalendarGridRig.key("late")))
        try rig.press(.down)
        #expect(model.selection == .event(CalendarGridRig.key("late")), "Nothing is below.")
        // Thursday is empty, so the arrow lands on Friday.
        try rig.press(.right)
        #expect(model.selection == .event(CalendarGridRig.key("friday")))
        try rig.press(.left)
        #expect(model.selection == .event(CalendarGridRig.key("late")))
        #expect(model.openPopover == nil)
    }

    @Test func returnBringsBackASelectionScrolledOutOfSight() async throws {
        let rig = try CalendarGridRig(events: [Self.event("evening", 9, 21)])
        defer { rig.close() }
        let strip = try await rig.ready(["evening"])
        rig.model.selection = .event(CalendarGridRig.key("evening"))
        #expect(strip.contentView.bounds.maxY < 21 * rig.section.settings.hourHeight)
        #expect(rig.section.canGetWeekEventInfo)
        try rig.pressReturn()
        #expect(rig.model.openPopover == .event(CalendarGridRig.key("evening")))
        #expect(strip.contentView.bounds.maxY > 21 * rig.section.settings.hourHeight)
        #expect(await eventually { rig.child != nil })
    }

    @Test func getInfoBringsBackADictationScrolledOutOfSight() async throws {
        let start = FakeCalendar.date(9, 21)
        let item = CalendarHaloItem(id: "late", kind: .dictation, start: start, end: start, title: "Lock the door.")
        let rig = try CalendarGridRig(
            events: [Self.event("early", 9, 9)],
            haloSources: [CalendarFixtureSource(kind: .dictation, items: [item])])
        defer { rig.close() }
        let strip = try await rig.ready(["early"])
        try #require(await eventually { rig.model.haloItems.count == 1 })
        rig.model.selection = .halo(.dictation, "late")
        try #require(await eventually { rig.section.canGetEventInfo })
        rig.section.getEventInfo()
        #expect(strip.contentView.bounds.maxY > 21 * rig.section.settings.hourHeight)
        #expect(rig.model.openPopover == .halo(.dictation, "late"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.child != nil, "It stays open after the scroll settles.")
    }

    @Test func dictationMarksAreStopsThatOpenWithReturn() async throws {
        let start = FakeCalendar.date(9, 12)
        let item = CalendarHaloItem(id: "spoken", kind: .dictation, start: start, end: start, title: "Book the room.")
        let rig = try CalendarGridRig(
            events: [Self.event("early", 9, 9)],
            haloSources: [CalendarFixtureSource(kind: .dictation, items: [item])])
        defer { rig.close() }
        _ = try await rig.ready(["early"])
        try #require(await eventually { rig.model.haloItems.count == 1 })
        rig.model.selection = .event(CalendarGridRig.key("early"))
        try rig.pressTab()
        #expect(rig.model.selection == .halo(.dictation, "spoken"))
        try rig.pressReturn()
        try #require(await eventually { rig.model.openPopover == .halo(.dictation, "spoken") })
        let child = try #require(rig.child)
        // An arrow steps from the dictation to the nearest event's own popover.
        try rig.press(.up, in: child)
        #expect(await eventually { rig.model.openPopover == .event(CalendarGridRig.key("early")) })
    }
}
