import AppKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPopoverActionTests {
    @Test(arguments: [CalendarViewKind.week, .day])
    func openInCalendarLaunchesTheCalendarAppOnceWithoutEditing(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: true)
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: view)
        let button = try #require(await openButton(in: surface), "Expected Open in Calendar in \(view) details.")
        #expect(button.toolTip == "Opens the Calendar app")
        #expect(fixture.workspace.launched.isEmpty)
        let before = fixture.harness.model.occurrences

        button.performClick(nil)

        try #require(await eventually { !fixture.workspace.launched.isEmpty })
        await fixture.harness.refetchAndSettle()
        #expect(fixture.workspace.launched == [FakeCalendarWorkspace.calendarApp])
        #expect(fixture.workspace.opened.isEmpty)
        #expect(fixture.harness.model.occurrences == before)
        #expect(fixture.harness.model.selection == .event(fixture.key))
    }

    @Test(arguments: [CalendarViewKind.week, .day])
    func openInCalendarIsOmittedWhenNoCalendarAppIsAvailable(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: false)
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: view)
        surface.layoutSubtreeIfNeeded()
        #expect(findOpenButton(in: surface) == nil)
        #expect(fixture.workspace.launched.isEmpty)
    }

    /// add-small-requests D1: Join stays the main button while the call is on, then the event's meeting is. Its notes
    /// open from their titles.
    @Test(arguments: [CalendarViewKind.week, .day], [false, true])
    func recordedEventOpensItsMeetingAndNotes(_ view: CalendarViewKind, _ ended: Bool) async throws {
        let links = CalendarEventLinks(
            meetings: [.init(id: "m1", startedAt: FakeCalendar.date(9, 11), state: .done, durationMs: 42 * 60_000)],
            notes: [.init(id: "n1", title: "Review follow-ups")])
        for (title, destination, path) in [
            ("Open Meeting", LibrarySection.meetings, LibraryRoute.item(.meeting, "m1")),
            ("Review follow-ups", .notes, .item(.note, "n1")),
        ] {
            let fixture = try Fixture(
                hasCalendarApp: true, link: Fixture.callLink, now: FakeCalendar.date(9, ended ? 12 : 11, 5))
            defer { fixture.closeDetails() }
            fixture.harness.model.readEventLinks = { _ in links }
            let surface = try await fixture.openDetails(in: view)
            let button = try #require(await openButton(in: surface, title: title), "Expected \(title) in \(view).")
            #expect((button.keyEquivalent == "\r") == (ended && title == "Open Meeting"))
            #expect(findOpenButton(in: surface, title: "Join")?.keyEquivalent == (ended ? nil : "\r"))
            button.performClick(nil)
            try #require(await eventually { fixture.library.state.path == [path] })
            #expect(fixture.library.state.destination == .section(destination))
        }
    }

    /// Open in Calendar, Open Meeting, Join and Close are wider together than the popover.
    @Test func aRecordedCallsButtonsStayInsideThePopover() async throws {
        let fixture = try Fixture(hasCalendarApp: true, link: Fixture.callLink)
        defer { fixture.closeDetails() }
        fixture.harness.model.readEventLinks = { _ in
            CalendarEventLinks(
                meetings: [.init(id: "m1", startedAt: FakeCalendar.date(9, 11), state: .recording, durationMs: nil)])
        }
        let surface = try await fixture.openDetails(in: .week)
        _ = try #require(await openButton(in: surface, title: "Open Meeting"))
        surface.layoutSubtreeIfNeeded()
        for title in ["Open in Calendar", "Open Meeting", "Join", "Close"] {
            let button = try #require(findOpenButton(in: surface, title: title), "\(title)")
            let frame = button.convert(button.bounds, to: surface)
            #expect(frame.minX >= 12 && frame.maxX <= surface.bounds.maxX - 12, "\(title) \(frame) \(surface.bounds)")
        }
    }

    @Test func eventWithNothingInHaloOffersNoMeeting() async throws {
        let fixture = try Fixture(hasCalendarApp: true)
        defer { fixture.closeDetails() }
        var reads = 0
        fixture.harness.model.readEventLinks = { @MainActor _ in
            reads += 1
            return CalendarEventLinks()
        }
        let surface = try await fixture.openDetails(in: .week)
        try #require(await eventually { reads > 0 })
        _ = try #require(await openButton(in: surface))
        #expect(findOpenButton(in: surface, title: "Open Meeting") == nil)
    }

    @Test func recordedLineNamesTheLengthOrThatItIsRecording() {
        func line(_ state: MeetingState, _ ms: Int?) -> String {
            CalendarEventLinks.Meeting(id: "m", startedAt: .now, state: state, durationMs: ms).recordedLine
        }
        #expect(line(.done, 42 * 60_000).hasPrefix("Recorded in Halo · 42"))
        #expect(line(.done, 5_000).hasPrefix("Recorded in Halo · 1"))
        #expect(line(.interrupted, nil) == "Recorded in Halo")
        #expect(line(.recording, nil) == "Halo is recording this event")
    }

    @Test(arguments: [CalendarViewKind.week, .day])
    func joinLaunchesTheExactCallLinkFromDetails(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: true, link: Fixture.callLink)
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: view)
        func primaryJoin(in view: NSView) -> NSButton? {
            guard !view.isHidden else { return nil }
            if let button = view as? NSButton, button.title == "Join", button.isEnabled, button.keyEquivalent == "\r" {
                return button
            }
            return view.subviews.lazy.compactMap { primaryJoin(in: $0) }.first
        }
        try #require(
            await eventually {
                surface.layoutSubtreeIfNeeded()
                return primaryJoin(in: surface) != nil
            }, "Expected a visible primary Join button in \(view) details.")
        let join = try #require(primaryJoin(in: surface))
        #expect(join.toolTip == "Opens the call in your browser")
        #expect(join.keyEquivalent == "\r")
        #expect(fixture.workspace.opened.isEmpty)
        let before = fixture.harness.model.occurrences

        join.performClick(nil)

        try #require(await eventually { fixture.workspace.opened == [Fixture.callLink] })
        #expect(fixture.harness.model.occurrences == before)
        #expect(fixture.workspace.launched.isEmpty)
    }

    @Test func joinBecomesPrimaryTenMinutesBeforeStartAndLeavesAtEnd() async throws {
        let fixture = try Fixture(hasCalendarApp: true, link: Fixture.callLink, now: FakeCalendar.date(9, 10, 49))
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: .week)
        let join = try #require(await openButton(in: surface, title: "Join"))
        #expect(join.keyEquivalent.isEmpty)
        #expect(!join.isBordered)

        fixture.clock.tick(to: FakeCalendar.date(9, 10, 50))
        try #require(
            await eventually {
                surface.layoutSubtreeIfNeeded()
                return findOpenButton(in: surface, title: "Join")?.keyEquivalent == "\r"
            })
        #expect(findOpenButton(in: surface, title: "Join")?.isBordered == true)

        fixture.clock.tick(to: FakeCalendar.date(9, 12))
        try #require(
            await eventually {
                surface.layoutSubtreeIfNeeded()
                return findOpenButton(in: surface, title: "Join") == nil
            })
        #expect(fixture.workspace.opened.isEmpty)
    }

    @Test(arguments: [CalendarViewKind.week, .day])
    func copyLinkWritesOneItemAndConfirmsInPlace(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: true, link: Fixture.callLink)
        defer { fixture.closeDetails() }
        fixture.workspace.handlers = [:]
        fixture.pasteboard.clearContents()
        fixture.pasteboard.setString("earlier", forType: .rtf)
        let surface = try await fixture.openDetails(in: view)
        let copy = try #require(await openButton(in: surface, title: "Copy Link"))
        #expect(copy.toolTip == "Copies the link")
        #expect(copy.keyEquivalent.isEmpty)
        #expect(fixture.pasteboard.string(forType: .rtf) == "earlier")

        copy.performClick(nil)

        _ = try #require(await openButton(in: surface, title: "Copied"))
        let items = try #require(fixture.pasteboard.pasteboardItems)
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(Set(item.types) == [.URL, .string])
        #expect(item.string(forType: .URL) == Fixture.callLink.absoluteString)
        #expect(item.string(forType: .string) == Fixture.callLink.absoluteString)
        #expect(fixture.workspace.opened.isEmpty)
        #expect(fixture.workspace.launched.isEmpty)

        fixture.clock.tick(to: FakeCalendar.date(9, 12))
        try #require(
            await eventually {
                surface.layoutSubtreeIfNeeded()
                return findOpenButton(in: surface, title: "Copied") == nil
                    && findOpenButton(in: surface, title: "Copy Link") == nil
            })
    }

    @Test(arguments: [CalendarViewKind.week, .day])
    func webLinksFromEventFieldsOpenOnlyOnClickInTheBrowser(_ view: CalendarViewKind) async throws {
        let url = try #require(URL(string: "https://example.com/agenda"))
        let location = try #require(URL(string: "https://example.com/venue"))
        let reference = try #require(URL(string: "https://example.net/reference?part=1"))
        let fixture = try Fixture(
            hasCalendarApp: true, link: url, location: location.absoluteString,
            notes: "Read (\(reference.absoluteString)). Email team@example.net for questions.")
        defer { fixture.closeDetails() }
        fixture.workspace.webHandlers[url] = URL(fileURLWithPath: "/Applications/Example Document Handler.app")
        let surface = try await fixture.openDetails(in: view)
        let before = fixture.harness.model.occurrences

        for (index, destination) in [url, location, reference].enumerated() {
            let button = try #require(await openButton(in: surface, title: destination.absoluteString))
            #expect(
                button.toolTip?.hasSuffix("\nOpens in your browser") == true, "The whole link, then where it opens.")
            #expect(fixture.workspace.opened.isEmpty)
            #expect(fixture.workspace.browserOpens.count == index)
            button.performClick(nil)
            try #require(await eventually { fixture.workspace.browserOpens.count == index + 1 })
            #expect(fixture.workspace.browserOpens[index].url == destination)
            #expect(fixture.workspace.browserOpens[index].application == FakeCalendarWorkspace.browser)
        }
        #expect(findOpenButton(in: surface, title: "team@example.net") == nil)
        #expect(fixture.harness.model.occurrences == before)
        #expect(fixture.workspace.launched.isEmpty)
    }

    @Test(arguments: [CalendarViewKind.week, .day])
    func callLocationAndUnsafeEventURLAreNotBrowserControls(_ view: CalendarViewKind) async throws {
        let unsafe = try #require(URL(string: "example-app://open/agenda"))
        let fixture = try Fixture(hasCalendarApp: true, link: unsafe, location: Fixture.callLink.absoluteString)
        defer { fixture.closeDetails() }
        fixture.workspace.handlers["example-app"] = FakeCalendarWorkspace.browser
        let surface = try await fixture.openDetails(in: view)
        _ = try #require(await openButton(in: surface, title: "Join"), "Call location must still serve Join.")
        #expect(findOpenButton(in: surface, title: Fixture.callLink.absoluteString) == nil)
        #expect(findOpenButton(in: surface, title: unsafe.absoluteString) == nil)
        #expect(fixture.workspace.opened.isEmpty)
        #expect(fixture.workspace.browserOpens.isEmpty)
    }

    @Test(arguments: ["no handler", "canceled", "all day", "embedded credentials", "wrong host", "wrong scheme"])
    func weekDoesNotOfferUnavailableJoin(_ reason: String) async throws {
        let link: String =
            switch reason {
            case "embedded credentials": "https://alice:secret@zoom.us/j/123"
            case "wrong host": "https://notzoom.us/j/123"
            case "wrong scheme": "zoommtg://zoom.us/join?confno=1"
            default: Fixture.callLink.absoluteString
            }
        let fixture = try Fixture(
            hasCalendarApp: true, link: URL(string: link)!,
            canceled: reason == "canceled", allDay: reason == "all day")
        defer { fixture.closeDetails() }
        if reason == "no handler" { fixture.workspace.handlers = [:] }
        fixture.workspace.handlers["zoommtg"] = FakeCalendarWorkspace.browser
        let surface = try await fixture.openDetails(in: .week)
        _ = try #require(await openButton(in: surface), "The details footer must be mounted before checking omission.")
        #expect(findOpenButton(in: surface, title: "Join") == nil)
        #expect(fixture.workspace.opened.isEmpty)
    }

    private func openButton(in surface: NSView, title: String = "Open in Calendar") async -> NSButton? {
        _ = await eventually {
            surface.layoutSubtreeIfNeeded()
            return findOpenButton(in: surface, title: title) != nil
        }
        return findOpenButton(in: surface, title: title)
    }

    private func findOpenButton(in view: NSView, title: String = "Open in Calendar") -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { findOpenButton(in: $0, title: title) }.first
    }

    @MainActor private final class Fixture {
        static let callLink = URL(string: "https://zoom.us/j/123")!
        let harness: CalendarModelHarness
        let clock: FakeCalendarClock
        let key = CalendarModelHarness.key("review")
        let workspace = FakeCalendarWorkspace()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("CalendarPopoverActionTests.\(UUID())"))
        let section: CalendarSection
        let library: LibraryWindowModel
        let window: NSWindow
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))

        init(
            hasCalendarApp: Bool, link: URL? = nil, now: Date = FakeCalendar.date(9, 11),
            canceled: Bool = false, allDay: Bool = false, location: String? = nil, notes: String? = nil
        ) throws {
            _ = NSApplication.shared
            let start = allDay ? FakeCalendar.date(9) : FakeCalendar.date(9, 11)
            let end = allDay ? FakeCalendar.date(10) : FakeCalendar.date(9, 12)
            var fields = FakeCalendar.fields(
                "review", start: start, end: end, allDay: allDay, location: location, url: link, hasNotes: notes != nil)
            if canceled { fields.status = .canceled }
            harness = CalendarModelHarness(events: [FakeCalendar.event(fields, notes: notes)])
            clock = FakeCalendarClock(now: now)
            if !hasCalendarApp { workspace.apps = [:] }
            let defaults = try #require(UserDefaults(suiteName: "CalendarPopoverActionTests.\(UUID())"))
            library = LibraryWindowModel(store: nil, defaults: defaults)
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: clock,
                router: CalendarDefaultRouter(
                    workspace: workspace, pasteboard: pasteboard, library: library),
                datePicker: SystemCalendarDatePickerProvider())
            window = NSWindow(
                contentRect: NSRect(x: 240, y: 240, width: 480, height: 360), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            harness.setAccessibility(reduceMotion: true)
        }

        func openDetails(in view: CalendarViewKind) async throws -> NSView {
            try #require(await harness.drawn(["review"]))
            let event = try #require(harness.model.occurrences[key])
            if view == .day {
                section.setVisible(true)
                section.setWindowVisible(true)
                section.openDay(event.start)
                harness.model.selection = .event(key)
                try #require(harness.model.dayLedgerEvent?.key == key)
                let host = NSHostingView(rootView: CalendarSectionView(section: section))
                host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
                host.layoutSubtreeIfNeeded()
                return host
            }
            try #require(window.contentView).addSubview(anchor)
            window.orderFront(nil)
            try #require(await eventually { window.isVisible })
            harness.model.selection = .event(key)
            section.popovers.openWeekEvent(event, in: harness.model, calendar: section.calendar, at: anchor)
            return try #require(window.childWindows?.first(where: \.isVisible)?.contentView)
        }

        func closeDetails() {
            section.setVisible(false)
            section.popovers.dismissEvent(at: anchor)
            window.close()
            pasteboard.releaseGlobally()
        }
    }
}
