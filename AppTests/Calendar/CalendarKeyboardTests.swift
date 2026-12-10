import AppKit
import HaloUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarKeyboardTests {
    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        arguments: ["\r", " "]
    )
    func weekGridKeyOpensTheSelectedEvent(character: String) async throws {
        let (controller, calendar) = makeWindow()
        let window = controller.window
        defer { close(controller, calendar) }
        let strip = try await showWeek(controller, calendar)
        let model = calendar.model.model
        let key = CalendarModelHarness.key("review")
        model.selection = .event(key)
        try #require(await eventually { calendar.section.canGetWeekEventInfo }, "The selected block must be visible.")
        let code: UInt16 = character == "\r" ? 36 : 49
        let editor = NSTextView(frame: NSRect(x: 10, y: 10, width: 80, height: 40))
        strip.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        window.sendEvent(try keyEvent(character, code: code, in: window))
        #expect(editor.string == (character == "\r" ? "\n" : character))
        #expect(model.openPopover == nil)
        editor.removeFromSuperview()

        #expect(window.makeFirstResponder(strip), "The mounted grid must accept keyboard focus.")
        try #require(window.firstResponder === strip, "The strip itself must be first responder.")
        window.sendEvent(try keyEvent(character, code: code, in: window))
        try #require(await eventually { model.openPopover == .event(key) }, "The grid key must open the selection.")
        #expect(window.childWindows?.filter(\.isVisible).count == 1)
    }

    @Test func weekEventDetailsOwnTheClosingKeysAndKeepTheGridSelection() async throws {
        let (controller, calendar) = makeWindow()
        let window = controller.window
        defer { close(controller, calendar) }
        let strip = try await showWeek(controller, calendar, requireKeyWindow: false)
        let model = calendar.model.model
        let key = CalendarModelHarness.key("review")
        model.selection = .event(key)
        try #require(await eventually { calendar.section.canGetWeekEventInfo })

        let closeKeys: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("\r", 36, []), (" ", 49, []), ("\u{1b}", 53, []), ("w", 13, .command),
        ]
        for (character, code, modifiers) in closeKeys {
            try #require(window.makeFirstResponder(strip))
            strip.keyDown(with: try keyEvent("\r", code: 36, in: window))
            try #require(await eventually { model.openPopover == .event(key) })
            let visibleChild = window.childWindows?.first(where: \.isVisible)
            let child = try #require(visibleChild)
            #expect(child.firstResponder is NSView, "Details should focus their content rather than the child window.")
            NSApp.sendEvent(try keyEvent(character, code: code, modifiers: modifiers, in: child))
            try #require(
                await eventually { !child.isVisible && model.openPopover == nil }, "Details must close for key \(code)."
            )
            #expect(window.isVisible)
            #expect(window.firstResponder === strip)
            #expect(model.selection == .event(key))
        }
    }

    @Test func returnInWeekEventDetailsInvokesThePrimaryJoinButton() async throws {
        let link = try #require(URL(string: "https://zoom.us/j/123"))
        let (controller, calendar) = makeWindow(callLink: link)
        let window = controller.window
        defer { close(controller, calendar) }
        let strip = try await showWeek(controller, calendar, requireKeyWindow: false)
        let model = calendar.model.model
        let key = CalendarModelHarness.key("review")
        model.selection = .event(key)
        try #require(await eventually { calendar.section.canGetWeekEventInfo })
        try #require(window.makeFirstResponder(strip))
        strip.keyDown(with: try keyEvent("\r", code: 36, in: window))
        try #require(await eventually { model.openPopover == .event(key) })
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        func hasPrimaryJoin(in view: NSView?) -> Bool {
            if let button = view as? NSButton, button.title == "Join", button.keyEquivalent == "\r" { return true }
            return view?.subviews.contains { hasPrimaryJoin(in: $0) } == true
        }
        try #require(await eventually { hasPrimaryJoin(in: child.contentView) })
        NSApp.sendEvent(try keyEvent("\r", code: 36, in: child))
        #expect(await eventually { calendar.router.performed == [.join(link)] })
        #expect(child.isVisible)
        #expect(model.openPopover == .event(key))
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func getInfoIsCalendarScopedAndTogglesTheSelectedWeekEvent() async throws {
        let (controller, calendar) = makeWindow()
        let window = controller.window
        defer { close(controller, calendar) }
        let menu = try #require(NSApp.mainMenu)
        NSApp.activate()
        controller.show()
        try #require(await eventually { window.isKeyWindow })
        #expect(menu.item(withTitle: "Event") == nil)
        let strip = try await showWeek(controller, calendar)
        try #require(await eventually { menu.item(withTitle: "Event") != nil }, "Calendar must show the Event menu.")
        let eventMenu = try #require(menu.item(withTitle: "Event")?.submenu)
        let info = try #require(eventMenu.item(withTitle: "Get Info"))
        #expect(menu.indexOfItem(withTitle: "Event") == menu.indexOfItem(withTitle: "View") + 1)
        #expect(menu.indexOfItem(withTitle: "Window") == menu.indexOfItem(withTitle: "Event") + 1)
        #expect(ShortcutCollisions.chord(info) == KeyChord("i", .command))

        let model = calendar.model.model
        let key = CalendarModelHarness.key("review")
        let editor = NSTextView(frame: NSRect(x: 10, y: 10, width: 80, height: 40))
        strip.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        model.selection = .event(key)
        try #require(await eventually { calendar.section.canGetWeekEventInfo }, "The selected block must be visible.")
        let chord = try keyEvent("i", code: 34, modifiers: .command, in: window)
        #expect((info.target as? NSMenuItemValidation)?.validateMenuItem(info) == false)
        _ = menu.performKeyEquivalent(with: chord)
        #expect(model.openPopover == nil)
        editor.removeFromSuperview()

        try #require(window.makeFirstResponder(strip))
        #expect(menu.performKeyEquivalent(with: chord))
        try #require(await eventually { model.openPopover == .event(key) })
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        child.makeKey()
        try #require(await eventually { child.isKeyWindow })
        let back = try #require(menu.item(withTitle: "View")?.submenu?.item(withTitle: "Back"))
        let path: [LibraryRoute] = [.item(.dictation, "under-calendar-popover")]
        controller.model.state.path = path
        #expect(!controller.validateMenuItem(back))
        controller.libraryBack(back)
        #expect(controller.model.state.path == path)
        controller.model.state.path = []
        #expect(menu.performKeyEquivalent(with: try keyEvent("i", code: 34, modifiers: .command, in: child)))
        try #require(await eventually { !child.isVisible && model.openPopover == nil })
        #expect(model.selection == .event(key))

        controller.show()
        controller.model.state.select(.section(.home))
        #expect(await eventually { menu.item(withTitle: "Event") == nil })
        _ = menu.performKeyEquivalent(with: chord)
        #expect(model.openPopover == nil)
    }

    @Test func viewMenuContainsAnUnboundGoToTodayItem() throws {
        let menu = try #require(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        let item = try #require(menu.item(withTitle: "Go to Today"))
        #expect(item.keyEquivalent.isEmpty)
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func goToTodayMenuReturnsADisplacedWeekToTheCurrentHours() async throws {
        let (controller, calendar) = makeWindow()
        defer { close(controller, calendar) }
        NSApp.activate()
        controller.show()
        try #require(await eventually { controller.window.isKeyWindow })
        let menu = try #require(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.item(withTitle: "Go to Today")?.isHidden != false)

        let strip = try await showWeek(controller, calendar)
        calendar.section.show(.week, containing: calendar.section.now.addingTimeInterval(14 * 86_400))
        menu.delegate?.menuNeedsUpdate?(menu)
        let item = try #require(menu.item(withTitle: "Go to Today"))
        #expect(!item.isHidden)
        #expect(item.keyEquivalent.isEmpty)
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
        try await expectCurrentHours(calendar, in: strip)
    }

    @Test func todayKeyReturnsToCurrentHoursButRemainsTextInAnEditor() async throws {
        let (controller, calendar) = makeWindow()
        let window = controller.window
        defer { close(controller, calendar) }
        let strip = try await showWeek(controller, calendar, requireKeyWindow: false)
        calendar.section.show(.week, containing: calendar.section.now.addingTimeInterval(14 * 86_400))
        let displaced = calendar.model.model.period
        let editor = NSTextView(frame: NSRect(x: 10, y: 10, width: 80, height: 40))
        strip.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        let t = try keyEvent("t", code: 17, in: window)
        window.firstResponder?.keyDown(with: t)
        #expect(editor.string == "t")
        #expect(calendar.model.model.period == displaced)
        editor.removeFromSuperview()

        try #require(window.makeFirstResponder(strip))
        window.firstResponder?.keyDown(with: t)
        try await expectCurrentHours(calendar, in: strip)
    }

    private func expectCurrentHours(_ calendar: CalendarSectionHarness, in strip: DayStripScrollView) async throws {
        #expect(calendar.model.model.period.interval.contains(calendar.section.now))
        #expect(calendar.section.scrollRequest.minute == 600)
        let y = 10 * calendar.section.settings.hourHeight
        try #require(await eventually { abs(strip.contentView.bounds.minY - y) < 1 })
    }

    private func makeWindow(callLink: URL? = nil) -> (MainWindowController, CalendarSectionHarness) {
        let calendar = CalendarSectionHarness(events: [
            CalendarModelHarness.event("decoy", day: 9, hour: 10),
            FakeCalendar.event(
                FakeCalendar.fields(
                    "review", start: FakeCalendar.date(9, 11), end: FakeCalendar.date(9, 12), url: callLink)),
        ])
        calendar.model.setAccessibility(reduceMotion: true)
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: calendar.section)
        controller.window.setFrameAutosaveName("")
        return (controller, calendar)
    }

    private func showWeek(
        _ controller: MainWindowController, _ calendar: CalendarSectionHarness, requireKeyWindow: Bool = true
    ) async throws -> DayStripScrollView {
        controller.model.state.select(.section(.calendar))
        NSApp.activate()
        controller.show()
        if requireKeyWindow {
            try #require(await eventually { controller.window.isKeyWindow }, "The library window was not key.")
        } else {
            calendar.section.setWindowVisible(true)
        }
        try #require(await calendar.model.drawn(["decoy", "review"]))
        func mountedStrip(in view: NSView?) -> DayStripScrollView? {
            if let strip = view as? DayStripScrollView { return strip }
            return view?.subviews.lazy.compactMap { mountedStrip(in: $0) }.first
        }
        try #require(
            await eventually {
                guard let strip = mountedStrip(in: controller.window.contentView) else { return false }
                return strip.contentView.bounds.height > 100 && strip.documentView?.bounds.height ?? 0 > 0
            })
        let strip = try #require(mountedStrip(in: controller.window.contentView))
        let top = 9 * calendar.section.settings.hourHeight
        strip.contentView.scroll(to: NSPoint(x: 0, y: top))
        strip.reflectScrolledClipView(strip.contentView)
        return strip
    }

    private func close(_ controller: MainWindowController, _ calendar: CalendarSectionHarness) {
        calendar.section.popovers.dismissEventImmediately()
        controller.window.close()
    }

    private func keyEvent(
        _ character: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }
}
