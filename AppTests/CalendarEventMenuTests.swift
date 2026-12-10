import AppKit
import HaloCore
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarEventMenuTests {
    @Test func eventMenuJoinsTheOpenEventBeforeTheSelection() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let menu = try await fixture.show()
        let model = fixture.harness.model
        let open = CalendarModelHarness.key("open")
        let selected = CalendarModelHarness.key("selected")
        model.selection = .event(open)
        try #require(await eventually { fixture.section.canGetWeekEventInfo })
        fixture.section.getWeekEventInfo()
        try #require(model.openPopover == .event(open))
        model.selection = .event(selected)

        try invokeJoin(in: menu)
        try #require(await eventually { fixture.workspace.opened == [Fixture.openLink] })
        fixture.section.popovers.dismissEventImmediately()
        try invokeJoin(in: menu)
        try #require(await eventually { fixture.workspace.opened == [Fixture.openLink, Fixture.selectedLink] })
    }

    @Test func contextMenuActsOnTheClickedTimedBlock() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        _ = try await fixture.show()
        let model = fixture.harness.model
        let open = CalendarModelHarness.key("open")
        let selected = CalendarModelHarness.key("selected")
        model.selection = .event(open)
        try #require(await eventually { fixture.section.canGetWeekEventInfo })
        fixture.section.getWeekEventInfo()
        try #require(model.openPopover == .event(open))

        let view = try #require(await fixture.mountedSelectionBlock())
        let context = try fixture.contextMenu(for: view)
        let menu = try #require(context)
        #expect(model.selection == .event(selected))
        #expect(model.openPopover == nil)
        try invokeJoin(in: menu)
        try #require(await eventually { fixture.workspace.opened == [Fixture.selectedLink] })
    }

    @Test(arguments: ["ended", "canceled", "no handler"])
    func unavailableJoinIsAbsentFromBothMenus(reason: String) async throws {
        let fixture = Fixture(canceled: reason == "canceled")
        defer { fixture.close() }
        let menu = try await fixture.show()
        let key = CalendarModelHarness.key("selected")
        fixture.harness.model.selection = .event(key)
        try #require(await eventually { fixture.section.canGetWeekEventInfo })
        if reason == "no handler" { fixture.workspace.handlers = [:] }
        if reason == "ended" {
            let end = FakeCalendar.date(9, 12)
            fixture.clock.tick(to: end)
            try #require(await eventually { fixture.section.now == end })
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        try #require(menu.item(withTitle: "Get Info") != nil)
        #expect(menu.item(withTitle: "Join Call") == nil)
        let view = try #require(await fixture.mountedSelectionBlock())
        let context = try fixture.contextMenu(for: view)
        #expect(context?.item(withTitle: "Join Call") == nil)
        #expect(fixture.workspace.opened.isEmpty)
    }

    private func invokeJoin(in menu: NSMenu) throws {
        menu.delegate?.menuNeedsUpdate?(menu)
        let item = try #require(menu.item(withTitle: "Join Call"))
        #expect(item.toolTip == "Opens the call in your browser")
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
    }

    @MainActor private final class Fixture {
        static let openLink = URL(string: "https://zoom.us/j/111")!
        static let selectedLink = URL(string: "https://zoom.us/j/222")!
        let workspace = FakeCalendarWorkspace()
        let clock = FakeCalendarClock(now: FakeCalendar.date(9, 10))
        let harness: CalendarModelHarness
        let section: CalendarSection
        let controller: MainWindowController

        init(canceled: Bool = false) {
            let defaults = LibraryTestStore.defaults()
            let library = LibraryWindowModel(store: nil, defaults: defaults)
            let first = FakeCalendar.fields("open", start: FakeCalendar.date(9, 10), url: Self.openLink)
            var second = FakeCalendar.fields("selected", start: FakeCalendar.date(9, 11), url: Self.selectedLink)
            if canceled { second.status = .canceled }
            harness = CalendarModelHarness(events: [FakeCalendar.event(first), FakeCalendar.event(second)])
            harness.setAccessibility(reduceMotion: true)
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults), clock: clock,
                router: CalendarDefaultRouter(workspace: workspace, library: library),
                datePicker: SystemCalendarDatePickerProvider())
            controller = MainWindowController(model: library, calendar: section)
            controller.window.setFrameAutosaveName("")
        }

        func show() async throws -> NSMenu {
            controller.model.state.select(.section(.calendar))
            controller.window.orderFront(nil)
            section.setVisible(true)
            section.setWindowVisible(true)
            try #require(await harness.drawn(["open", "selected"]))
            // Use the real submenu with an explicit owner when the desktop cannot give the window focus.
            return MainMenu.calendarEventMenu { [weak controller] in controller }
        }

        func mountedSelectionBlock() async -> NSView? {
            func find(in view: NSView?) -> NSView? {
                if view?.identifier?.rawValue == "calendar-event-context-selected" { return view }
                return view?.subviews.lazy.compactMap { find(in: $0) }.first
            }
            let window = controller.window
            // The timed block must be mounted and visible before checking its native menu.
            _ = await eventually { find(in: window.contentView)?.visibleRect.isEmpty == false }
            return find(in: window.contentView).flatMap { $0.visibleRect.isEmpty ? nil : $0 }
        }

        func contextMenu(for view: NSView) throws -> NSMenu? {
            let rect = view.visibleRect
            let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: controller.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: 1))
            return view.menu(for: event)
        }

        func close() {
            section.popovers.dismissEventImmediately()
            controller.window.close()
        }
    }
}
