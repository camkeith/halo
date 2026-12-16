import SwiftUI
import Testing

@testable import HaloUI

/// QA round 1 F6: the sidebar rows' hover. (F8's focus ring belonged to the library's Calendar mode, which
/// add-calendar-views replaced with the Calendar section.)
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
}
