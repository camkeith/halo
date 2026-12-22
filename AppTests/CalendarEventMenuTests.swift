import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarEventMenuTests {
    /// The Event menu without the items that change events, which only a build that may change calendars has
    /// (add-calendar-editing). `ShortcutCollisionTests` checks those.
    private func titles(of menu: NSMenu) -> [String] {
        let changes = ["New Event", "Duplicate"] + LibraryShortcuts.eventNudges.map { "Move \($0.1)" }
        return menu.items.map(\.title).filter { !CalendarEditing.isAvailable || !changes.contains($0) }
    }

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

    @Test func eventAndContextMenusCopyTheRightLinkAndOpenCalendar() async throws {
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

        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(titles(of: menu) == ["Get Info", "Join Call", "Copy Link", "Open in Calendar"])
        try invoke("Copy Link", help: "Copies the link", in: menu)
        try #require(
            await eventually { fixture.pasteboard.string(forType: .string) == Fixture.openLink.absoluteString })
        try invoke("Open in Calendar", help: "Opens the Calendar app", in: menu)
        try #require(await eventually { fixture.workspace.launched == [FakeCalendarWorkspace.calendarApp] })

        let view = try #require(await fixture.mountedSelectionBlock())
        let context = try #require(try fixture.contextMenu(for: view))
        #expect(context.items.map(\.title) == ["Join Call", "Copy Link", "Open in Calendar"])
        try invoke("Copy Link", help: "Copies the link", in: context)
        try #require(
            await eventually { fixture.pasteboard.string(forType: .string) == Fixture.selectedLink.absoluteString })
        let copied = try #require(fixture.pasteboard.pasteboardItems)
        #expect(copied.count == 1)
        #expect(copied.first?.string(forType: .URL) == Fixture.selectedLink.absoluteString)
        try invoke("Open in Calendar", help: "Opens the Calendar app", in: context)
        try #require(await eventually { fixture.workspace.launched.count == 2 })
    }

    @Test func endedCallCannotBeCopiedAndMissingCalendarAppIsOmitted() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let menu = try await fixture.show()
        fixture.harness.model.selection = .event(CalendarModelHarness.key("selected"))
        let view = try #require(await fixture.mountedSelectionBlock())
        // Copy remains available without a registered call handler.
        fixture.workspace.handlers = [:]
        fixture.workspace.apps = [:]
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(titles(of: menu) == ["Get Info", "Copy Link"])
        #expect(try fixture.contextMenu(for: view)?.items.map(\.title) == ["Copy Link"])

        let end = FakeCalendar.date(9, 12)
        fixture.clock.tick(to: end)
        try #require(await eventually { fixture.section.now == end })
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(titles(of: menu) == ["Get Info"])
        #expect(try fixture.contextMenu(for: view) == nil)
    }

    @Test func eventMenuCopiesAndOpensThePresentedDictationWithoutCalendarAccess() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let id = try await temporary.store.insertDictation(
            rawText: "Raw words", cleanedText: "Clean words", bundleID: nil, createdAt: FakeCalendar.date(9, 10, 30))
        let other = try await temporary.store.insertDictation(
            rawText: "Other words", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 11, 30))
        let fixture = Fixture(temporary: temporary)
        defer { fixture.close() }
        fixture.harness.database.setAuthorization(.denied)
        let menu = try await fixture.show(eventIDs: [])
        let model = fixture.harness.model
        try #require(await eventually { model.service.access == .denied && model.haloItems.count == 2 })
        let anchor = try #require(await fixture.mountedBlock(id: "calendar-dictation-context-\(id)"))
        let context = try #require(try fixture.contextMenu(for: anchor))
        try invoke("Get Info", in: context)
        try #require(model.openPopover == .halo(.dictation, id))
        try invoke("Get Info", in: menu)
        #expect(model.openPopover == nil)
        try invoke("Get Info", in: menu)
        try #require(model.openPopover == .halo(.dictation, id))
        model.selection = .halo(.dictation, other)

        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(titles(of: menu) == ["Get Info", "Open in Dictations", "Copy"])
        try invoke("Copy", in: menu)
        try #require(await eventually { fixture.pasteboard.string(forType: .string) == "Clean words" })
        try invoke("Open in Dictations", help: "Opens in Dictations", in: menu)
        try #require(await eventually { fixture.controller.model.state.destination == .section(.dictations) })
        #expect(fixture.controller.model.state.path == [.item(.dictation, id)])
    }

    @Test func dictationContextMenuUsesTheClickedTickInsteadOfTheOpenEvent() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let id = try await temporary.store.insertDictation(
            rawText: "Clicked words", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 10, 30))
        let fixture = Fixture(temporary: temporary)
        defer { fixture.close() }
        _ = try await fixture.show()
        let model = fixture.harness.model
        let event = CalendarModelHarness.key("open")
        model.selection = .event(event)
        try #require(await eventually { fixture.section.canGetWeekEventInfo })
        fixture.section.getWeekEventInfo()
        try #require(model.openPopover == .event(event))

        let anchor = try #require(await fixture.mountedBlock(id: "calendar-dictation-context-\(id)"))
        let context = try #require(try fixture.contextMenu(for: anchor))
        #expect(context.items.map(\.title) == ["Get Info", "Open in Dictations", "Copy"])
        #expect(model.selection == .halo(.dictation, id))
        #expect(model.openPopover == nil)
        try invoke("Copy", in: context)
        try #require(await eventually { fixture.pasteboard.string(forType: .string) == "Clicked words" })
        try invoke("Open in Dictations", help: "Opens in Dictations", in: context)
        try #require(await eventually { fixture.controller.model.state.destination == .section(.dictations) })
        #expect(fixture.controller.model.state.path == [.item(.dictation, id)])
    }

    @Test(arguments: [false, true])
    func emptyGridMenuOffersOnlyCalendarNavigation(controlClick: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        _ = try await fixture.show()
        let model = fixture.harness.model
        model.selection = .event(CalendarModelHarness.key("open"))
        try #require(await eventually { fixture.section.canGetWeekEventInfo })
        fixture.section.getWeekEventInfo()
        try #require(model.openPopover != nil)

        let strip = try #require(fixture.section.popovers.weekGrid)
        let document = try #require(strip.documentView)
        let x = TimeGutterView.width + 3.5 * strip.configuration.columnWidth
        let y = 11.5 * fixture.section.settings.hourHeight
        let inDocument = NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y)
        try #require(document.visibleRect.contains(inDocument))
        let point = document.convert(inDocument, to: nil)
        let window = fixture.controller.window
        let hit = window.contentView?.hitTest(point)
        let target = try #require(hit as? CalendarEmptySlotTarget.SlotView)
        let event = try #require(
            NSEvent.mouseEvent(
                with: controlClick ? .leftMouseDown : .rightMouseDown, location: point,
                modifierFlags: controlClick ? [.control] : [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try #require(target.menu(for: event))
        #expect(titles(of: menu) == ["Go to Today", "Go to Date…"])
        #expect(model.selection == nil)
        #expect(model.openPopover == nil)
        #expect(model.slotCursor == FakeCalendar.date(10, 11, 30))

        let scrollRequest = fixture.section.scrollRequest
        try invoke("Go to Today", in: menu)
        #expect(fixture.section.scrollRequest.id != scrollRequest.id)
        try invoke("Go to Date…", in: menu)
        #expect(fixture.section.datePicker.isGoToDateShown)
        #expect(fixture.workspace.opened.isEmpty)
    }

    private func invoke(_ title: String, help: String? = nil, in menu: NSMenu) throws {
        let item = try #require(menu.item(withTitle: title))
        if let help { #expect(item.toolTip == help) }
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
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
        let pasteboard = NSPasteboard.withUniqueName()
        let clock = FakeCalendarClock(now: FakeCalendar.date(9, 10))
        let harness: CalendarModelHarness
        let section: CalendarSection
        let controller: MainWindowController

        init(canceled: Bool = false, temporary: TemporaryStore? = nil) {
            let defaults = LibraryTestStore.defaults()
            let library = LibraryWindowModel(store: temporary?.store, defaults: defaults, pasteboard: pasteboard)
            let first = FakeCalendar.fields("open", start: FakeCalendar.date(9, 10), url: Self.openLink)
            var second = FakeCalendar.fields("selected", start: FakeCalendar.date(9, 11), url: Self.selectedLink)
            if canceled { second.status = .canceled }
            let sources = temporary.map { [DictationCalendarSource(store: $0.store, history: nil)] } ?? []
            harness = CalendarModelHarness(
                events: [FakeCalendar.event(first), FakeCalendar.event(second)], haloSources: sources)
            harness.setAccessibility(reduceMotion: true)
            section = CalendarSection(
                model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults), clock: clock,
                router: CalendarDefaultRouter(workspace: workspace, pasteboard: pasteboard, library: library),
                datePicker: SystemCalendarDatePickerProvider())
            controller = MainWindowController(model: library, calendar: section)
            controller.window.setFrameAutosaveName("")
        }

        func show(eventIDs: Set<String> = ["open", "selected"]) async throws -> NSMenu {
            controller.model.state.select(.section(.calendar))
            controller.window.orderFront(nil)
            section.setVisible(true)
            section.setWindowVisible(true)
            try #require(await harness.drawn(eventIDs))
            // Use the real submenu with an explicit owner when the desktop cannot give the window focus.
            return MainMenu.calendarEventMenu { [weak controller] in controller }
        }

        func mountedSelectionBlock() async -> NSView? {
            await mountedBlock(id: "calendar-event-context-selected")
        }

        func mountedBlock(id: String) async -> NSView? {
            func find(in view: NSView?) -> NSView? {
                if view?.identifier?.rawValue == id { return view }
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
            pasteboard.releaseGlobally()
        }
    }
}
