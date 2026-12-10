import AppKit
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPopoverSizingTests {
    @Test func anEventWithNoExtraDetailOpensOnceAtItsFittingHeight() async throws {
        let location = Array(repeating: "The conference room past the north entrance.", count: 6).joined(
            separator: "\n")
        let start = FakeCalendar.date(9, 11)
        let harness = CalendarModelHarness(events: [
            FakeCalendar.event(FakeCalendar.fields("short", start: start)),
            FakeCalendar.event(FakeCalendar.fields("tall", start: start, location: location)),
        ])
        try #require(await harness.drawn(["short", "tall"]))
        let model = harness.model
        harness.setAccessibility(reduceMotion: true)
        let presenter = CalendarPopoverCoordinator(router: CalendarFixtureRouter())
        let (window, anchor) = try makeAnchor()
        defer {
            presenter.dismissGridPopovers()
            window.close()
        }

        func show(_ id: String) async throws -> CGFloat {
            let key = CalendarModelHarness.key(id)
            let event = try #require(model.occurrences[key])
            model.selection = .event(key)
            presenter.openWeekEvent(event, in: model, calendar: .current, at: anchor)
            let visibleChild = window.childWindows?.first(where: \.isVisible)
            let child = try #require(visibleChild)
            let frameAtShow = child.frame
            let content = try #require(child.contentView)
            let heightAtShow = content.bounds.height
            try #require(await eventually { model.presentedEventDetail?.key == key })
            #expect(window.childWindows?.filter(\.isVisible) == [child])
            #expect(child.frame == frameAtShow, "Fast detail must not resize the visible child.")
            #expect(heightAtShow < 350, "A short event should not open in a 360 pt popover.")
            let screenAnchor = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let gap = min(
                abs(child.frame.minX - screenAnchor.maxX), abs(child.frame.maxX - screenAnchor.minX))
            #expect(gap < 35, "The native child's leading or trailing edge must meet the event anchor.")
            presenter.dismissEventImmediately()
            return heightAtShow
        }

        let short = try await show("short")
        let tall = try await show("tall")
        #expect(short > 70, "The initial fit must include the title, time and actions.")
        #expect(tall > short + 40, "More visible text must increase the initial height at the same width.")
    }

    @Test func inviteeNamesAreNotReadUntilThePopoverIsPresented() async throws {
        let fixture = FakeCalendar.event(
            FakeCalendar.fields("guests", start: FakeCalendar.date(9, 11), hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("Fixture guest", email: "guest@example.com")]))
        let harness = CalendarModelHarness(events: [fixture])
        try #require(await harness.drawn(["guests"]))
        let model = harness.model
        let key = CalendarModelHarness.key("guests")
        let event = try #require(model.occurrences[key])
        model.selection = .event(key)
        let presenter = CalendarPopoverCoordinator()
        let (window, anchor) = try makeAnchor()
        defer {
            presenter.dismissGridPopovers()
            window.close()
        }
        #expect(harness.backend.counters.withLock { $0.attendeeReads } == 0)
        presenter.openWeekEvent(event, in: model, calendar: .current, at: anchor)
        try #require(window.childWindows?.contains(where: \.isVisible) == true)
        #expect(harness.backend.counters.withLock { $0.attendeeReads } == 0)
        try #require(await eventually { model.presentedEventDetail?.invitees.map(\.displayName) == ["Fixture guest"] })
        #expect(harness.backend.counters.withLock { $0.attendeeReads } == 1)
    }

    private func makeAnchor() throws -> (NSWindow, NSView) {
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 420, height: 340), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 100, y: 140, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        return (window, anchor)
    }
}
