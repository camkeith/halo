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
        #expect(menu.performKeyEquivalent(with: try keyEvent("i", code: 34, modifiers: .command, in: child)))
        try #require(await eventually { !child.isVisible && model.openPopover == nil })
        #expect(model.selection == .event(key))

        controller.show()
        controller.model.state.select(.section(.home))
        #expect(await eventually { menu.item(withTitle: "Event") == nil })
        _ = menu.performKeyEquivalent(with: chord)
        #expect(model.openPopover == nil)
    }

    private func makeWindow() -> (MainWindowController, CalendarSectionHarness) {
        let calendar = CalendarSectionHarness(events: [
            CalendarModelHarness.event("decoy", day: 9, hour: 10),
            CalendarModelHarness.event("review", day: 9, hour: 11),
        ])
        calendar.model.setAccessibility(reduceMotion: true)
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: calendar.section)
        controller.window.setFrameAutosaveName("")
        return (controller, calendar)
    }

    private func showWeek(_ controller: MainWindowController, _ calendar: CalendarSectionHarness) async throws
        -> DayStripScrollView
    {
        controller.model.state.select(.section(.calendar))
        NSApp.activate()
        controller.show()
        try #require(await eventually { controller.window.isKeyWindow }, "The library window was not key.")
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
