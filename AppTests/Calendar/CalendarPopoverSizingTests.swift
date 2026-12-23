import AppKit
import HaloUI
import SwiftUI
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

    @Test func eventDetailsDiscloseLongNotesAndInviteeListsInPlace() async throws {
        let start = FakeCalendar.date(9, 11)
        let names = (1...12).map { "Synthetic guest \($0)" }
        let guests = names.enumerated().map { index, name in
            FakeCalendar.person(name, email: "guest\(index)@example.invalid")
        }
        let longLink = try #require(URL(string: "https://example.invalid/long"))
        let shortLink = try #require(URL(string: "https://example.invalid/short"))
        let sentence = "Synthetic calendar notes wrap throughout the narrow detail. "
        let longNotes = String(repeating: sentence, count: 12) + longLink.absoluteString
        let shortNotes = "Short note " + shortLink.absoluteString
        let long = FakeCalendar.event(
            FakeCalendar.fields("long", start: start, hasNotes: true, hasAttendees: true),
            participants: .init(organizer: nil, attendees: guests), notes: longNotes)
        let short = FakeCalendar.event(
            FakeCalendar.fields("short", start: start, hasNotes: true, hasAttendees: true),
            participants: .init(organizer: nil, attendees: Array(guests.prefix(1))), notes: shortNotes)
        let harness = CalendarModelHarness(events: [long, short])
        try #require(await harness.drawn(["long", "short"]))
        let model = harness.model
        let calendar = Calendar.current
        let interval = try #require(calendar.dateInterval(of: .day, for: start))
        model.show(CalendarPeriod(view: .day, interval: interval))
        model.setDayLedgerDisplay(calendar: calendar, showDeclined: false)
        harness.setAccessibility(reduceMotion: true)

        let router = CalendarFixtureRouter()
        let host = NSHostingView(
            rootView: CalendarDayLedgerView(
                model: model, settings: CalendarSettings(), calendar: calendar, router: router))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 860), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func button(_ label: String) -> NSButton? {
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == label, !button.isHiddenOrHasHiddenAncestor {
                    return button
                }
                return view.subviews.lazy.compactMap(find).first
            }
            host.layoutSubtreeIfNeeded()
            return find(host)
        }

        func elements() -> [AXItem] { AXItem.tree(host, includeNativeSubviews: true) }
        func text() -> [String] { elements().flatMap { [$0.label, $0.value] } }

        let key = CalendarModelHarness.key("long")
        model.selection = .event(key)
        try #require(
            await eventually {
                model.presentedEventDetail?.key == key && button("and 7 more") != nil && button("Show More") != nil
            })
        let collapsed = text()
        #expect(names.prefix(5).allSatisfy(collapsed.contains))
        #expect(!names.dropFirst(5).contains(where: collapsed.contains))
        let excerpt = try #require(
            elements().first { element in
                [element.label, element.value].contains { $0.hasPrefix(sentence) && $0.hasSuffix("…") }
            })
        #expect(abs(excerpt.frame.height - 8 * HaloTokens.Typography.callout.lineHeight) <= 2)
        #expect(button(longLink.absoluteString) == nil)

        try #require(button("and 7 more")).performClick(nil)
        try #require(await eventually { button("Show Fewer") != nil && names.allSatisfy(text().contains) })
        try #require(button("Show More")).performClick(nil)
        try #require(await eventually { button("Show Less") != nil && button(longLink.absoluteString) != nil })
        // VoiceOver must read the full notes after Show More. On the Xcode 27 canary the same Text kept the excerpt
        // as its value until CalendarEventNotes gave each state its own view; polled like the invitee names above.
        #expect(await eventually { text().contains(longNotes) }, "\(text().filter { $0.hasPrefix(sentence) })")
        try #require(button(longLink.absoluteString)).performClick(nil)
        try #require(await eventually { router.performed == [.openURL(longLink)] })
        #expect(model.selection == .event(key))

        model.selection = .event(CalendarModelHarness.key("short"))
        try #require(await eventually { button(shortLink.absoluteString) != nil })
        #expect(button("Show More") == nil && button("Show Less") == nil)
        #expect(button("and 7 more") == nil && button("Show Fewer") == nil)
        #expect(button(longLink.absoluteString) == nil)

        model.selection = .event(key)
        try #require(await eventually { button("and 7 more") != nil && button("Show More") != nil })
        #expect(button(longLink.absoluteString) == nil)
        #expect(!window.isVisible)
    }

    /// "From Jon." names the organizer, so the names below are the other invitees.
    @Test func anInvitationNamesItsOrganizerOnce() async throws {
        let start = FakeCalendar.date(9, 11)
        let jon = FakeCalendar.person("Jon", email: "jon@example.invalid")
        let guest = FakeCalendar.person("Synthetic guest", email: "guest@example.invalid")
        let me = FakeCalendar.person("Cameron", email: "cameron@example.invalid", me: true)
        let harness = CalendarModelHarness(events: [
            FakeCalendar.event(
                FakeCalendar.fields("invitation", start: start, hasAttendees: true),
                participants: .init(organizer: jon, attendees: [jon, guest, me]), currentUserStatus: .accepted)
        ])
        try #require(await harness.drawn(["invitation"]))
        let model = harness.model
        let interval = try #require(Calendar.current.dateInterval(of: .day, for: start))
        model.show(CalendarPeriod(view: .day, interval: interval))
        model.setDayLedgerDisplay(calendar: .current, showDeclined: false)
        let host = NSHostingView(
            rootView: CalendarDayLedgerView(
                model: model, settings: CalendarSettings(), calendar: .current, router: CalendarFixtureRouter()))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func text() -> [String] {
            host.layoutSubtreeIfNeeded()
            return AXItem.tree(host, includeNativeSubviews: true).flatMap { [$0.label, $0.value] }
        }
        model.selection = .event(CalendarModelHarness.key("invitation"))
        try #require(await eventually { text().contains("Synthetic guest") }, "\(text())")
        // The details fill in one after the other.
        #expect(await eventually { text().contains { $0.contains("From Jon. You accepted.") } }, "\(text())")
        #expect(!text().contains("Jon"), "\(text())")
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
