#if DEBUG
    import AppKit
    @_spi(DatePickerSnapshots) import HaloUI
    import SwiftUI
    import Testing
    @testable import Halo

    @MainActor
    struct DatePickerSnapshotTests {
        @Test func galleryAndSinglePickerModesAreRegistered() throws {
            let names = [
                "date-picker-fields", "date-picker-date", "date-picker-date-time",
                "date-picker-date-time-24h", "date-picker-date-time-remove", "date-picker-empty-optional",
            ]
            for name in names {
                try checkRegistration(name)
            }
        }

        @Test(arguments: [
            "date-picker-typed", "date-picker-typed-pending", "date-picker-typed-unreadable",
            "date-picker-typed-rolled", "date-picker-typed-time-only", "date-picker-time-zone",
            "date-picker-time-error",
        ])
        func typedAndTimePickerFixturesAreRegistered(_ name: String) throws {
            try checkRegistration(name)
        }

        @Test(arguments: [
            ("date-picker-month-four-rows", "February 2026", 4, nil as Int?, nil as Int?),
            ("date-picker-month-six-rows", "August 2026", 6, nil, nil),
            ("date-picker-hover", "December 2026", 5, 12, nil),
            ("date-picker-focused-day", "December 2026", 5, 11, 10),
        ])
        func gridPickerFixturesAreRegistered(
            _ name: String, _ title: String, _ occupiedRows: Int, _ hoverDay: Int?, _ focusDay: Int?
        ) throws {
            let window = try makeRegisteredWindow(name)
            defer { window.close() }
            typealias Root = DatePickerFixtures.FixtureContent<DatePickerFixtures.SinglePicker>
            let host = try #require(window.contentView as? NSHostingView<Root>)
            let picker = host.rootView.content.picker
            let grid = picker.gridModel
            #expect(grid.title == title)
            #expect(grid.rows.count == 6)
            #expect(grid.rows.filter { $0.contains(where: \.isInPeriod) }.count == occupiedRows)
            #expect(picker.mode == .date)
            #expect(picker.showsFixtureGridFocus == (focusDay != nil))
            let shownDays = grid.grid.days.filter(\.isInPeriod)
            #expect(shownDays.filter { grid.position(of: $0.date) == .selected }.map(\.dayNumber) == [9])
            #expect(shownDays.filter { grid.isHovered($0.date) }.map(\.dayNumber) == hoverDay.map { [$0] } ?? [])
            #expect(shownDays.filter { grid.isFocused($0.date) }.map(\.dayNumber) == [focusDay ?? 9])
            #expect(picker.hoveredChip == (name == "date-picker-hover" ? .day(.tomorrow) : nil))
        }

        @Test(arguments: ["date-picker-flipped", "date-picker-edge-shifted", "date-picker-edge-left"])
        func edgePickerFixturesUseScreenPlacement(_ name: String) throws {
            let window = try makeRegisteredWindow(name)
            defer { window.close() }
            let screen = try #require(NSScreen.main)
            try #require(window is any SnapshotPlacement)
            SnapshotGeometry.place(window, on: screen)
            let visible = screen.visibleFrame
            #expect(visible.contains(window.frame))
            switch name {
            case "date-picker-flipped":
                #expect(window.frame.minY == visible.minY)
                #expect(window.frame.midX == visible.midX)
            case "date-picker-edge-shifted":
                #expect(window.frame.maxX == visible.maxX)
            default:
                #expect(window.frame.minX == visible.minX)
            }
        }

        @Test func nestedPickerFixtureHasAMeetingDetailsAnchor() throws {
            let window = try makeRegisteredWindow("date-picker-nested")
            defer { window.close() }
            let button = try #require(window.contentView?.subviews.compactMap { $0 as? NSButton }.first)
            #expect(button.title == "Meeting details")
            #expect(button.action != nil)
        }

        @Test(arguments: ["date-picker-contrast", "date-picker-range-contrast"])
        func contrastPickerFixturesAreDistinct(_ name: String) throws {
            let window = try makeRegisteredWindow(name)
            defer { window.close() }
            let dates = DatePickerFixtures.FixtureDates()
            if name == "date-picker-contrast" {
                typealias Root = DatePickerFixtures.FixtureContent<DatePickerFixtures.SinglePicker>
                let host = try #require(window.contentView as? NSHostingView<Root>)
                let fixture = host.rootView.content
                let picker = fixture.picker
                #expect(fixture.context.increaseContrast())
                #expect(picker.mode == .date)
                #expect(picker.gridModel.isToday(dates.date(7)))
                #expect(picker.gridModel.position(of: dates.date(9)) == .selected)
                #expect(picker.gridModel.isHovered(dates.date(12)))
                #expect(picker.hoveredChip == .day(.tomorrow))
            } else {
                typealias Root = DatePickerFixtures.FixtureContent<DatePickerFixtures.RangePicker>
                let host = try #require(window.contentView as? NSHostingView<Root>)
                let fixture = host.rootView.content
                let picker = fixture.picker
                #expect(fixture.context.increaseContrast())
                #expect(picker.mode == .range)
                #expect(picker.gridModel.position(of: dates.date(2)) == .start)
                #expect(picker.gridModel.position(of: dates.date(5)) == .end)
                #expect(picker.gridModel.position(of: dates.date(4)) == .inRange)
                #expect(picker.gridModel.isHovered(dates.date(4)))
                #expect(picker.hoveredChip == nil)
            }
        }

        private func checkRegistration(_ name: String) throws {
            let window = try makeRegisteredWindow(name)
            window.close()
        }

        private func makeRegisteredWindow(_ name: String) throws -> NSWindow {
            let entries = WindowSnapshot.windows.filter { $0.name == name }
            try #require(entries.count == 1, "Expected one snapshot registration for \(name)")
            let window = entries[0].make()
            #expect(window.title == "Date Picker")
            #expect(window.styleMask.contains(.titled))
            #expect(window.contentView != nil)
            #expect(!window.isVisible)
            return window
        }
    }
#endif
