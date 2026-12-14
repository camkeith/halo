import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// QA round 1 F6 and F8: the sidebar rows' hover and the calendar's focus ring.
@Suite struct LibraryHoverAndFocusTests {
    @Test func sidebarHoverFillsOnlyAnUnselectedHoveredRow() {
        #expect(SidebarHover.fillVisible(hovering: true, selected: false))
        #expect(!SidebarHover.fillVisible(hovering: true, selected: true))
        #expect(!SidebarHover.fillVisible(hovering: false, selected: false))
    }

    @Test func sidebarHoverFadesUnlessReduceMotion() {
        #expect(SidebarHover.animation(entering: true, reduceMotion: false) != nil)
        #expect(SidebarHover.animation(entering: false, reduceMotion: false) != nil)
        #expect(SidebarHover.animation(entering: true, reduceMotion: true) == nil)
        #expect(SidebarHover.animation(entering: false, reduceMotion: true) == nil)
    }

    @Test func calendarFocusRingShowsOnlyAfterAKeyPress() {
        #expect(CalendarFocusRing.shows(after: .keyDown))
        #expect(!CalendarFocusRing.shows(after: nil))
        #expect(!CalendarFocusRing.shows(after: .leftMouseDown))
        #expect(!CalendarFocusRing.shows(after: .leftMouseUp))
    }
}
