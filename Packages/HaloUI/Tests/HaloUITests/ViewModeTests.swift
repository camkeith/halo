import Foundation
import Testing

@testable import HaloUI

@Suite struct ViewModeTests {
    @Test func applicabilityTable() {
        // Home's and Meetings' Calendar mode retired with the Calendar section (add-calendar-views D2).
        #expect(LibraryViewMode.modes(for: .home) == [.timeline, .list])
        #expect(LibraryViewMode.modes(for: .notes) == [.timeline, .list])
        #expect(LibraryViewMode.modes(for: .meetings) == [.timeline, .list])
        #expect(LibraryViewMode.modes(for: .calendar).isEmpty)
        #expect(LibraryViewMode.modes(for: .dictations) == [.timeline, .list])
        for section in [LibrarySection.folders, .tags, .trash] {
            #expect(LibraryViewMode.modes(for: section) == [.list])
        }
        for section in LibrarySection.allCases {
            let modes = LibraryViewMode.modes(for: section)
            #expect(!modes.contains(.board) && !modes.contains(.graph))
        }
        #expect(LibraryViewMode.allCases.map(\.menuDigit) == [1, 2, 3, 4, 5])
    }

    @Test func calendarModeIsNotOfferedAnywhere() {
        for section in LibrarySection.allCases {
            #expect(!LibraryViewMode.modes(for: section).contains(.calendar))
        }
        let defaults = LibraryTestSupport.defaults()
        let memory = ViewModeMemory(defaults: defaults)
        memory.set(.calendar, for: .dictations)
        #expect(memory.mode(for: .dictations) == .timeline)
        // A stored Calendar mode from before the section falls back to Home's default.
        defaults.set("calendar", forKey: "library.mode.home")
        #expect(memory.mode(for: .home) == .timeline)
    }

    @Test func trashHasASingleMode() {
        #expect(LibraryViewMode.modes(for: .trash).count == 1)
        #expect(LibraryViewMode.defaultMode(for: .trash) == .list)
    }

    @Test func defaultsAreTimelineWhereItApplies() {
        let memory = ViewModeMemory(defaults: LibraryTestSupport.defaults())
        #expect(memory.mode(for: .home) == .timeline)
        #expect(memory.mode(for: .dictations) == .timeline)
        #expect(memory.mode(for: .notes) == .timeline)
        #expect(memory.mode(for: .folders) == .list)
        #expect(memory.mode(for: .trash) == .list)
    }

    @Test func modeIsRememberedPerSection() {
        let defaults = LibraryTestSupport.defaults()
        let memory = ViewModeMemory(defaults: defaults)
        memory.set(.list, for: .home)
        memory.set(.list, for: .dictations)
        #expect(memory.mode(for: .home) == .list)
        #expect(memory.mode(for: .dictations) == .list)
        #expect(defaults.string(forKey: "library.mode.home") == "list")
        #expect(defaults.string(forKey: "library.mode.dictations") == "list")
        // A new memory over the same defaults reads the same modes.
        #expect(ViewModeMemory(defaults: defaults).mode(for: .home) == .list)
    }

    @Test func aStoredModeThatNoLongerAppliesFallsBack() {
        let defaults = LibraryTestSupport.defaults()
        defaults.set("board", forKey: "library.mode.home")
        defaults.set("nonsense", forKey: "library.mode.dictations")
        let memory = ViewModeMemory(defaults: defaults)
        #expect(memory.mode(for: .home) == .timeline)
        #expect(memory.mode(for: .dictations) == .timeline)
    }
}
