#if DEBUG
    import AppKit
    @_spi(DatePickerSnapshots) import HaloUI
    import SwiftUI
    import Testing
    @testable import Halo

    @MainActor
    struct DatePickerSnapshotTests {
        @Test func snapshotOutputRequiresAFreshDirectory() throws {
            let files = FileManager.default
            let scratch = files.temporaryDirectory.appending(path: "HaloSnapshotTests-\(UUID())")
            try files.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: scratch) }

            let existing = scratch.appending(path: "existing", directoryHint: .isDirectory)
            try files.createDirectory(at: existing, withIntermediateDirectories: false)
            let fileName = "date-picker-date-light.png"
            let canary = existing.appending(path: fileName)
            let marker = Data("preserve me".utf8)
            try marker.write(to: canary)
            let link = scratch.appending(path: "link")
            try files.createSymbolicLink(at: link, withDestinationURL: existing)
            let missing = scratch.appending(path: "missing")
            let dangling = scratch.appending(path: "dangling")
            try files.createSymbolicLink(at: dangling, withDestinationURL: missing)

            for destination in [existing, link, dangling] {
                #expect(throws: (any Error).self) {
                    try WindowSnapshot.prepareOutputDirectory(destination.path + "/")
                }
            }
            #expect(try Data(contentsOf: canary) == marker)
            #expect(try files.contentsOfDirectory(atPath: existing.path) == [fileName])
            #expect(!files.fileExists(atPath: missing.path))

            let fresh = scratch.appending(path: "fresh")
            let output = try WindowSnapshot.prepareOutputDirectory(fresh.path)
            #expect(output.path == fresh.path)
            #expect(try files.contentsOfDirectory(atPath: output.path).isEmpty)
        }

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

        @Test func pendingSnapshotDoesNotSettleWhileWaitingForCapture() throws {
            let window = try makeRegisteredWindow("date-picker-typed-pending")
            defer { window.close() }
            typealias Root = DatePickerFixtures.FixtureContent<DatePickerFixtures.SinglePicker>
            let host = try #require(window.contentView as? NSHostingView<Root>)
            var picker = host.rootView.content.picker
            let pending = DatePickerState.Preview.pending(lastResolved: "Tomorrow, Tue, Dec 8")
            #expect(picker.typedText == "tomorrow at")
            #expect(picker.preview == pending)
            #expect(picker.isApplyEnabled)
            picker.settle(at: .now.advanced(by: .seconds(120)))
            #expect(picker.preview == pending)
            #expect(picker.isApplyEnabled)
            #expect(picker.applyValue == nil)

            let edit = ContinuousClock.now
            picker.type("tomorrow at q", at: edit)
            picker.settle(at: edit.advanced(by: DatePickerState.settleDelay))
            #expect(picker.preview == .unreadable(DatePickerState.unreadableDate))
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
            #expect(picker.locksFixtureHover == (hoverDay != nil))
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

        @Test func increaseContrastSnapshotKeepsThePendingPreviewUntilCapture() throws {
            let window = try makeRegisteredWindow("date-picker-contrast")
            defer { window.close() }
            typealias Root = DatePickerFixtures.FixtureContent<DatePickerFixtures.SinglePicker>
            let host = try #require(window.contentView as? NSHostingView<Root>)
            let fixture = host.rootView.content
            var picker = fixture.picker

            #expect(fixture.context.increaseContrast())
            #expect(picker.typedText == "Dec 9 at")
            picker.settle(at: .now.advanced(by: .seconds(120)))
            #expect(picker.preview == .pending(lastResolved: "Wed, Dec 9"))
            #expect(picker.applyValue == nil)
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
                #expect(picker.locksFixtureHover)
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
                #expect(picker.locksFixtureHover)
            }
        }

        @Test(arguments: [
            "date-picker-range-dragging", "date-picker-range-across-months",
            "date-picker-range-typed", "date-picker-range-unreadable",
        ])
        func rangePickerFixturesShowDistinctDrafts(_ name: String) throws {
            let window = try makeRegisteredWindow(name)
            defer { window.close() }
            typealias Root = DatePickerFixtures.FixtureContent<DatePickerFixtures.RangePicker>
            let host = try #require(window.contentView as? NSHostingView<Root>)
            let picker = host.rootView.content.picker
            let dates = DatePickerFixtures.FixtureDates()
            #expect(picker.mode == .range)
            #expect(!picker.showsTimeRow)
            switch name {
            case "date-picker-range-dragging":
                #expect(picker.dragging)
                #expect(picker.anchor == dates.date(9))
                #expect(picker.focusedDay == dates.date(13))
                #expect(picker.range == DateInterval(start: dates.date(9), end: dates.date(14)))
                #expect(picker.gridModel.position(of: dates.date(11)) == .inRange)
            case "date-picker-range-across-months":
                #expect(!picker.dragging)
                #expect(picker.range == DateInterval(start: dates.date(28, month: 11), end: dates.date(4)))
                #expect(picker.rangeLine == "Nov 28 to Dec 3 · 6 days")
                #expect(picker.gridModel.title == "November 2026")
                #expect(picker.gridModel.position(of: dates.date(28, month: 11)) == .start)
                #expect(picker.gridModel.position(of: dates.date(30, month: 11)) == .inRange)
                #expect(picker.gridModel.position(of: dates.date(3)) == .end)
            case "date-picker-range-typed":
                let interval = DateInterval(start: dates.date(1), end: dates.date(8))
                #expect(picker.typedText == "Dec 1 to 7")
                #expect(picker.preview == .resolved("Dec 1 to 7 · 7 days"))
                #expect(picker.applyValue == .range(interval))
            default:
                #expect(picker.typedText == "blue moon")
                #expect(picker.preview == .unreadable(DatePickerState.unreadableRange))
                #expect(picker.range == DateInterval(start: dates.date(9), end: dates.date(12)))
                #expect(!picker.isApplyEnabled)
                #expect(picker.applyValue == nil)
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
