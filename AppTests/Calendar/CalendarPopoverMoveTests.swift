import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// The Week popover over the mounted grid: the arrows that move it, its Tab stops, its one late height change, where
/// focus goes when it closes, and what closes or keeps it (add-calendar-views D12, D14, D32).
@MainActor @Suite(.serialized) struct CalendarPopoverMoveTests {
    private static func event(_ id: String, _ day: Int, _ hour: Int, _ minute: Int = 0) -> FakeCalendarDatabase.Event {
        FakeCalendar.event(FakeCalendar.fields(id, title: id, start: FakeCalendar.date(day, hour, minute)))
    }

    private static let three = [event("review", 9, 10), event("lunch", 9, 12), event("friday", 11, 10, 30)]
    private static let threeIDs: Set<String> = ["review", "lunch", "friday"]

    private func text(in child: NSWindow) -> [String] {
        guard let content = child.contentView else { return [] }
        return AXItem.tree(content, includeNativeSubviews: true).flatMap { [$0.label, $0.value] }
    }

    // MARK: Arrows

    @Test func arrowsMoveTheSamePopoverToTheNearestEvent() async throws {
        let rig = try CalendarGridRig(events: Self.three)
        defer { rig.close() }
        let strip = try await rig.ready(Self.threeIDs)
        let child = try await rig.open("review")
        let first = child.frame

        try rig.press(.right, in: child)
        #expect(rig.model.openPopover == .event(CalendarGridRig.key("friday")))
        #expect(rig.model.selection == .event(CalendarGridRig.key("friday")))
        #expect(rig.child === child, "The popover moves; a second one never opens.")
        #expect(child.frame.minX != first.minX, "The arrow points at Friday's block.")
        #expect(await eventually { text(in: child).contains("friday") })
        #expect(rig.spoken.last?.text.hasPrefix("friday, ") == true)

        // Friday is the last day with an event, so the arrow stops and the period stays.
        let period = rig.model.period
        try rig.press(.right, in: child)
        #expect(rig.model.openPopover == .event(CalendarGridRig.key("friday")))
        #expect(rig.model.period == period)
        try rig.press(.left, in: child)
        #expect(rig.model.openPopover == .event(CalendarGridRig.key("review")))
        try rig.press(.down, in: child)
        #expect(rig.model.openPopover == .event(CalendarGridRig.key("lunch")))

        try rig.pressEscape(in: child)
        #expect(await eventually { !child.isVisible && rig.model.openPopover == nil })
        #expect(rig.model.selection == .event(CalendarGridRig.key("lunch")), "The block it moved to stays selected.")
        #expect(rig.window.firstResponder === strip)
    }

    @Test func aViewKeyClosesThePopoverAndActs() async throws {
        let rig = try CalendarGridRig(events: Self.three)
        defer { rig.close() }
        _ = try await rig.ready(Self.threeIDs)
        let child = try await rig.open("review")
        try rig.send(46, "m", to: child)
        #expect(
            await eventually {
                rig.model.period.view == .month && rig.model.openPopover == nil && !child.isVisible
            })
    }

    // MARK: Focus on close

    @Test func theSlotCursorTakesADeletedEventsPlace() async throws {
        let rig = try CalendarGridRig(events: Self.three)
        defer { rig.close() }
        let strip = try await rig.ready(Self.threeIDs)
        let child = try await rig.open("review")
        // Only an event whose details were read can be confirmed as deleted rather than missing.
        try #require(await eventually { rig.model.presentedEventDetail != nil })
        rig.fixture.model.database.remove(itemID: "review")
        rig.fixture.model.refetch()
        try #require(await eventually { rig.model.deletedWeekEvent == CalendarGridRig.key("review") })
        #expect(
            await eventually { rig.spoken.contains { $0.text == "This event was deleted." && $0.priority == .high } })
        #expect(child.isVisible)

        try rig.pressReturn(in: child)
        #expect(await eventually { !child.isVisible && rig.model.openPopover == nil })
        #expect(rig.model.selection == nil)
        #expect(rig.model.slotCursor == FakeCalendar.date(9, 10))
        #expect(rig.window.firstResponder === strip)
    }

    // MARK: The live line

    @Test func aChangeElsewhereShowsOneLineThatLeaves() async throws {
        let rig = try CalendarGridRig(events: Self.three)
        defer { rig.close() }
        _ = try await rig.ready(Self.threeIDs)
        let child = try await rig.open("review")
        try #require(await eventually { rig.model.presentedEventDetail != nil })
        // A sync that changes nothing drawn, then a minute tick, say nothing.
        await rig.fixture.model.refetchAndSettle()
        rig.fixture.clock.tick(to: FakeCalendar.date(9, 11, 1))
        try #require(await eventually { rig.section.now == FakeCalendar.date(9, 11, 1) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.spoken.isEmpty)
        let settled = child.frame.height

        rig.fixture.model.database.update(itemID: "review") { $0.fields.title = "Design crit" }
        rig.fixture.model.refetch()
        try #require(await eventually { rig.spoken.map(\.text) == ["Updated just now"] })
        #expect(rig.spoken.first?.priority == .medium)
        #expect(await eventually { child.frame.height > settled }, "The line takes its own row.")
        try await Task.sleep(for: .seconds(2))
        #expect(await eventually { child.frame.height == settled }, "The line leaves after 4 s.")
        #expect(rig.spoken.count == 1)
        #expect(rig.child === child)
    }

    // MARK: Triggers (D32)

    @Test(arguments: [
        "next period", "month", "next day", "days per week", "first weekday", "time zone", "search", "window",
    ])
    func closes(on trigger: String) async throws {
        let rig = try CalendarGridRig(events: Self.three)
        defer { rig.close() }
        _ = try await rig.ready(Self.threeIDs)
        let child = try await rig.open("review")
        let section = rig.section
        switch trigger {
        case "next period": section.perform(.nextPeriod)
        case "month": section.perform(.calendarView(3))
        case "next day": section.stepDay(1)
        case "days per week": section.update { $0.daysPerWeek = 5 }
        case "first weekday": section.update { $0.firstWeekday = 1 }
        case "time zone":
            section.update {
                $0.timeZoneSupport = true
                $0.displayZoneID = "Pacific/Kiritimati"
            }
        case "search": section.beginSearch()
        default: section.setWindowVisible(false)
        }
        #expect(await eventually { !child.isVisible && rig.model.openPopover == nil }, "\(trigger) must close it.")
    }

    @Test(arguments: ["zoom", "day start", "week numbers", "declined", "resize", "another window", "inactive"])
    func staysOpen(on trigger: String) async throws {
        let rig = try CalendarGridRig(events: Self.three)
        defer { rig.close() }
        let strip = try await rig.ready(Self.threeIDs)
        let child = try await rig.open("review")
        let before = child.frame
        let other = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 120, height: 80), styleMask: [.titled], backing: .buffered,
            defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        switch trigger {
        case "zoom": rig.section.zoom(1)
        case "day start": rig.section.update { $0.dayStart = 6 * 60 }
        case "week numbers": rig.section.update { $0.showWeekNumbers = true }
        case "declined": rig.section.update { $0.showDeclined = true }
        case "resize": rig.window.setContentSize(NSSize(width: 1_000, height: 540))
        case "another window":
            other.orderFront(nil)
            let down = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                    windowNumber: other.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            NSApp.sendEvent(down)
        default:
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        }
        strip.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(child.isVisible && rig.child === child, "\(trigger) must keep it open.")
        #expect(rig.model.openPopover == .event(CalendarGridRig.key("review")))
        if trigger == "resize" { #expect(child.frame != before, "It follows the block to its new place.") }
    }

    // MARK: Tab stops and height

    private func richEvent() throws -> FakeCalendarDatabase.Event {
        let agenda = try #require(URL(string: "https://example.invalid/agenda"))
        let guests = (1...7).map { FakeCalendar.person("Guest \($0)", email: "guest\($0)@example.invalid") }
        return FakeCalendar.event(
            FakeCalendar.fields(
                "rich", title: "Planning", start: FakeCalendar.date(10, 11),
                url: agenda, hasNotes: true, hasAttendees: true,
                hasAlarms: true),
            participants: .init(organizer: nil, attendees: guests),
            notes: String(repeating: "Bring the launch numbers and the open questions. ", count: 14),
            alarms: [.relative(-600)])
    }

    /// An anchor in an ordered window and a coordinator with an explicit Keyboard navigation setting (D12).
    private func openRich(keyboardNavigation: Bool, popover: NSPopover = NSPopover()) async throws -> (
        harness: CalendarModelHarness, coordinator: CalendarPopoverCoordinator, window: NSWindow
    ) {
        let harness = CalendarModelHarness(events: [try richEvent()])
        try #require(await harness.drawn(["rich"]))
        harness.setAccessibility(reduceMotion: true)
        let coordinator = CalendarPopoverCoordinator(
            router: CalendarFixtureRouter(), keyboardNavigation: { keyboardNavigation }, popover: popover)
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 420, height: 340), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 100, y: 140, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        let key = CalendarModelHarness.key("rich")
        harness.model.selection = .event(key)
        coordinator.openWeekEvent(
            try #require(harness.model.occurrences[key]), in: harness.model, calendar: .current, at: anchor)
        try #require(harness.model.openPopover == .event(key))
        return (harness, coordinator, window)
    }

    @Test(arguments: [true, false])
    func tabStaysInsideAndFollowsTheKeyboardNavigationSetting(on: Bool) async throws {
        let (harness, coordinator, window) = try await openRich(keyboardNavigation: on)
        defer {
            coordinator.dismissEventImmediately()
            window.close()
        }
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        try #require(await eventually { harness.model.presentedEventDetail?.invitees.count == 7 })
        let root = try #require(child.contentViewController?.view ?? child.contentView)
        try #require(
            await eventually {
                let titles = CalendarPopoverController.buttons(in: root).map(\.title)
                return titles.contains("and 2 more") && titles.contains("Show More")
            })
        func stops(_ count: Int, backward: Bool = false) throws -> [String] {
            try (0..<count).map { _ in
                NSApp.sendEvent(try CalendarGridRig.event(48, "\t", backward ? .shift : [], in: child))
                return (child.firstResponder as? NSButton)?.title ?? "none"
            }
        }
        let order =
            on
            ? [
                "and 2 more", "Invite in Calendar", "https://example.invalid/agenda", "Show More", "Open in Calendar",
                "Close",
            ]
            : ["and 2 more", "Show More"]
        let visited = try stops(order.count + 1)
        #expect(visited == order + [order[0]], "Tab visits each stop once and wraps.")
        #expect(try stops(1, backward: true) == [order[order.count - 1]])

        // Space activates the focused disclosure, and the popover stays open.
        while (child.firstResponder as? NSButton)?.title != "Show More" { _ = try stops(1) }
        NSApp.sendEvent(try CalendarGridRig.event(49, " ", in: child))
        #expect(
            await eventually { CalendarPopoverController.buttons(in: root).contains { $0.title == "Show Less" } })
        #expect(child.isVisible)
    }

    @Test func aLateDetailChangesTheHeightOnce() async throws {
        let popover = NSPopover()
        var heights: [CGFloat] = []
        let observation = popover.observe(\.contentSize, options: [.new]) { _, change in
            let height = change.newValue?.height ?? 0
            MainActor.assumeIsolated { if heights.last != height { heights.append(height) } }
        }
        defer { observation.invalidate() }
        let (harness, coordinator, window) = try await openRich(keyboardNavigation: false, popover: popover)
        defer {
            coordinator.dismissEventImmediately()
            window.close()
        }
        #expect(window.childWindows?.contains { $0.isVisible } == true)
        let opening = try #require(heights.last)
        #expect(harness.model.presentedEventDetail == nil, "The names are read once the popover shows.")
        let before = heights.count
        try #require(await eventually { harness.model.presentedEventDetail?.alerts.count == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(opening > 200, "The rows still being read hold their place: \(heights)")
        #expect(heights.count == before + 1, "One height change for the detail: \(heights)")
        #expect(try #require(heights.last) <= PopoverStyle.maximumHeight(visibleHeight: 2_000))
    }
}
