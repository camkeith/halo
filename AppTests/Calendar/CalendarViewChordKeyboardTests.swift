import AppKit
import Foundation
import HaloUI
import Testing

@testable import Halo

/// add-calendar-views D20, task 12.3: the period and day steps are disabled while a text view is first responder
/// (the arrows belong to the text), and every Calendar View chord is a built menu item with the table's chord.
extension CalendarKeyboardTests {
    @Test func periodAndDayStepsWaitWhileTextIsBeingEdited() throws {
        let fixture = CalendarZoomTests.Fixture()
        defer { fixture.close() }
        fixture.controller.perform(.view(2))
        #expect(fixture.controller.canPerform(.period(1)))
        #expect(fixture.controller.canPerform(.day(1)))
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        try #require(fixture.controller.window.contentView).addSubview(field)
        #expect(fixture.controller.window.makeFirstResponder(field))
        let period = fixture.section.model.period
        #expect(!fixture.controller.canPerform(.period(1)))
        #expect(!fixture.controller.canPerform(.period(-1)))
        #expect(!fixture.controller.canPerform(.day(1)))
        fixture.controller.perform(.period(1))
        #expect(fixture.section.model.period == period)
        // Views and zoom are not text keys.
        #expect(fixture.controller.canPerform(.view(3)))
        #expect(fixture.controller.canPerform(.zoom(1)))
        field.removeFromSuperview()
    }

    @Test func viewMenuCarriesEveryCalendarChord() {
        let menu = MainMenu.viewMenu(registry: .shipping) { nil }
        func item(_ chord: KeyChord) -> NSMenuItem? {
            menu.items.first { item in
                var modifiers: KeyChord.Modifiers = []
                if item.keyEquivalentModifierMask.contains(.control) { modifiers.insert(.control) }
                if item.keyEquivalentModifierMask.contains(.option) { modifiers.insert(.option) }
                if item.keyEquivalentModifierMask.contains(.shift) { modifiers.insert(.shift) }
                if item.keyEquivalentModifierMask.contains(.command) { modifiers.insert(.command) }
                return KeyChord(item.keyEquivalent, modifiers) == chord
            }
        }
        let expected: [(KeyChord, String)] = [
            (LibraryShortcuts.calendarView(index: 1), "Day"), (LibraryShortcuts.calendarView(index: 2), "Week"),
            (LibraryShortcuts.calendarView(index: 3), "Month"), (LibraryShortcuts.calendarView(index: 4), "Year"),
            (LibraryShortcuts.previousPeriod, "Previous Period"), (LibraryShortcuts.nextPeriod, "Next Period"),
            (LibraryShortcuts.previousDay, "Previous Day"), (LibraryShortcuts.nextDay, "Next Day"),
            (LibraryShortcuts.zoomIn, "Zoom In"), (LibraryShortcuts.zoomInUnshifted, "Zoom In"),
            (LibraryShortcuts.zoomOut, "Zoom Out"), (LibraryShortcuts.goToDate, "Go to Date…"),
        ]
        for (chord, title) in expected {
            let found = item(chord)
            #expect(found?.title == title, "\(chord)")
            #expect(found?.allowsKeyEquivalentWhenHidden == true || found?.isHidden == false, "\(chord)")
        }
        // Without a Calendar window, every Calendar command validates false.
        for found in expected.compactMap({ item($0.0) }) where found.title != "Go to Date…" {
            #expect((menu as? NSMenuItemValidation)?.validateMenuItem(found) == false, "\(found.title)")
        }
    }
}
