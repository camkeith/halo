import AppKit
import HaloCore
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

    @Test(arguments: [CalendarViewKind.week, .day])
    func joinLaunchesTheExactCallLinkFromDetails(_ view: CalendarViewKind) async throws {
        let fixture = try Fixture(hasCalendarApp: true, link: Fixture.callLink)
        defer { fixture.closeDetails() }
        let surface = try await fixture.openDetails(in: view)
        let join = try #require(await openButton(in: surface, title: "Join"))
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
        let window: NSWindow
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))

        init(
            hasCalendarApp: Bool, link: URL? = nil, now: Date = FakeCalendar.date(9, 11),
            canceled: Bool = false, allDay: Bool = false
        ) throws {
            _ = NSApplication.shared
            let start = allDay ? FakeCalendar.date(9) : FakeCalendar.date(9, 11)
            let end = allDay ? FakeCalendar.date(10) : FakeCalendar.date(9, 12)
            var fields = FakeCalendar.fields("review", start: start, end: end, allDay: allDay, url: link)
            if canceled { fields.status = .canceled }
            harness = CalendarModelHarness(events: [FakeCalendar.event(fields)])
            clock = FakeCalendarClock(now: now)
            if !hasCalendarApp { workspace.apps = [:] }
            let defaults = try #require(UserDefaults(suiteName: "CalendarPopoverActionTests.\(UUID())"))
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
                clock: clock,
                router: CalendarDefaultRouter(
                    workspace: workspace, pasteboard: pasteboard,
                    library: LibraryWindowModel(store: nil, defaults: defaults)),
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
