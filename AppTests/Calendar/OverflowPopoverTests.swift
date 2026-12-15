import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct OverflowPopoverTests {
    @Test(arguments: [CalendarViewKind.week, .day])
    func timedMoreOpensAtTheGridBlockWithoutChangingPeriod(view: CalendarViewKind) async throws {
        let day = FakeCalendar.date(9)
        let ids = (0..<14).map { "overlap\($0)" }
        let events = ids.enumerated().map { index, id in
            CalendarModelHarness.event(id, day: 9, hour: 2, minutes: 60 + index * 5)
        }
        let harness = CalendarModelHarness(events: events)
        try #require(await harness.drawn(Set(ids)))
        harness.setAccessibility(reduceMotion: true)
        let defaults = try #require(UserDefaults(suiteName: "OverflowPopoverTests.\(UUID())"))
        let section = CalendarSection(
            model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.show(view, containing: day)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        let period = harness.model.period
        let window = NSWindow(
            contentRect: NSRect(x: 160, y: 150, width: 850, height: 690), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let width: CGFloat = view == .week ? 120 : 560
        let grid = CalendarWeekGrid(
            days: [day], occurrences: Array(harness.model.occurrences.values), calendar: section.calendar,
            settings: section.settings, dayWidth: width - 8, allDayOpen: false)
        let more = try #require(grid.layout.days.first?.more.first)
        #expect(more.cluster.map(\.itemID) == Array(ids.reversed()))
        let context = CalendarGridContext(
            grid: grid, model: harness.model, selection: nil, isFocused: true, now: day, increaseContrast: false,
            select: { harness.model.selection = $0 }, openDay: section.openDay, popovers: section.popovers,
            beforeOpenEvent: {})
        let host = NSHostingView(
            rootView: CalendarDayColumnView(
                context: context, dayIndex: 0, titleSize: 12, width: width, height: 400))
        window.contentView = host
        window.setContentSize(NSSize(width: width, height: 400))
        window.orderFront(nil)
        defer {
            section.popovers.dismissOverflow()
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        // The list block shows the rows that fit, then "+N more" for the rest (issue #201); click that last row.
        let label = try #require(more.label.map { _ in more.rowFrame(more.rows.count) })
        let target = label.offsetBy(dx: more.frame.minX, dy: more.frame.minY)
        let point = host.convert(
            NSPoint(x: target.midX, y: host.isFlipped ? target.midY : host.bounds.height - target.midY), to: nil)

        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        try #require(
            await eventually { window.childWindows?.contains(where: \.isVisible) == true },
            "The timed overflow control must open its list.")
        #expect(harness.model.period == period)
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        let block = NSRect(
            x: more.frame.minX, y: host.isFlipped ? more.frame.minY : host.bounds.height - more.frame.maxY,
            width: more.frame.width, height: more.frame.height)
        let blockOnScreen = window.convertToScreen(host.convert(block, to: nil))
        #expect(child.frame.insetBy(dx: -24, dy: -24).intersects(blockOnScreen))
        if view == .day {
            // The list starts on the first (longest) event. Down then Return chooses the second.
            try sendKey("\u{f701}", code: 125, to: child)
            try sendKey("\r", code: 36, to: child)
            let expected = CalendarModelHarness.key("overlap12")
            #expect(await eventually { harness.model.dayLedgerEvent?.key == expected && !child.isVisible })
            #expect(harness.model.period == period)
            #expect(harness.model.openPopover == nil)
        } else {
            try await checkPushAndBack(
                first: "overlap13", second: "overlap12", model: harness.model, parent: window, child: child)
        }
    }

    /// Issue #201: a Week column too narrow for two columns lists overlapping events as rows; a click on a row opens
    /// that event's details at the row, and the block says no "+N more" when every event has a row.
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func listRowOpensItsEventAtTheRow() async throws {
        let day = FakeCalendar.date(9)
        let events = [
            CalendarModelHarness.event("first", title: "Design review", day: 9, hour: 2, minutes: 60),
            CalendarModelHarness.event("second", title: "Customer call", day: 9, hour: 2, minutes: 65),
        ]
        let harness = CalendarModelHarness(events: events)
        try #require(await harness.drawn(["first", "second"]))
        harness.setAccessibility(reduceMotion: true)
        let defaults = try #require(UserDefaults(suiteName: "OverflowPopoverTests.\(UUID())"))
        let section = CalendarSection(
            model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.show(.week, containing: day)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        let width: CGFloat = 120
        let grid = CalendarWeekGrid(
            days: [day], occurrences: Array(harness.model.occurrences.values), calendar: section.calendar,
            settings: section.settings, dayWidth: width - 8, allDayOpen: false)
        let more = try #require(grid.layout.days.first?.more.first)
        #expect(grid.layout.days[0].blocks.isEmpty)
        #expect(more.rows.map(\.itemID) == ["second", "first"])
        #expect(more.label == nil)
        let window = NSWindow(
            contentRect: NSRect(x: 160, y: 150, width: width, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let context = CalendarGridContext(
            grid: grid, model: harness.model, selection: nil, isFocused: true, now: day, increaseContrast: false,
            select: { harness.model.selection = $0 }, openDay: section.openDay, popovers: section.popovers,
            beforeOpenEvent: {})
        let host = NSHostingView(
            rootView: CalendarDayColumnView(context: context, dayIndex: 0, titleSize: 12, width: width, height: 400))
        window.contentView = host
        window.setContentSize(NSSize(width: width, height: 400))
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        // A SwiftUI tap gesture needs the key window, as `CalendarPointerTests` does for a block.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try #require(await eventually { window.isKeyWindow })
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let target = more.rowFrame(1).offsetBy(dx: more.frame.minX, dy: more.frame.minY)
        let point = host.convert(
            NSPoint(x: target.midX, y: host.isFlipped ? target.midY : host.bounds.height - target.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
        let expected = CalendarModelHarness.key("first")
        try #require(
            await eventually { harness.model.selection == .event(expected) }, "The click must reach the listed row.")
        #expect(await eventually { harness.model.openPopover == .event(expected) })
    }

    private func sendKey(_ characters: String, code: UInt16, to window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        NSApplication.shared.sendEvent(event)
    }

    @Test func monthMoreOpensAChildPopoverWithoutLeavingMonth() async throws {
        let day = FakeCalendar.date(9)
        let events = [
            CalendarModelHarness.event("late", title: "Late review", day: 9, hour: 15),
            FakeCalendar.event(
                FakeCalendar.fields("all", title: "Away", start: day, end: FakeCalendar.date(10), allDay: true)),
            CalendarModelHarness.event("early", title: "Early review", day: 9, hour: 9),
            CalendarModelHarness.event("mid", title: "Midday review", day: 9, hour: 12),
            CalendarModelHarness.event("neighbor", title: "Neighbor", day: 10, hour: 9),
        ]
        let harness = CalendarModelHarness(events: events)
        try #require(await harness.drawn(["late", "all", "early", "mid", "neighbor"]))
        harness.setAccessibility(reduceMotion: true)
        let defaults = try #require(UserDefaults(suiteName: "OverflowPopoverTests.\(UUID())"))
        let section = CalendarSection(
            model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.openMonth(day)
        let month = harness.model.period
        let cell = CGSize(width: 100, height: 60)
        let layout = CalendarMonthGrid.layout(
            month: month.interval.start, occurrences: Array(harness.model.occurrences.values),
            settings: section.settings, calendar: section.calendar, today: day, cellSize: cell)
        let row = try #require(layout.rows.firstIndex { $0.contains { $0.date == day } })
        let column = try #require(layout.rows[row].firstIndex { $0.date == day })
        let busy = layout.rows[row][column]
        try #require(busy.moreLabel != nil)
        #expect(busy.orderedKeys.map(\.itemID) == ["all", "early", "mid", "late"])
        #expect(busy.pills.count < busy.orderedKeys.count)
        let window = NSWindow(
            contentRect: NSRect(x: 160, y: 200, width: 700, height: 384), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarMonthView(section: section))
        window.contentView = host
        window.setContentSize(NSSize(width: 700, height: 384))
        window.orderFront(nil)
        defer {
            section.popovers.dismissOverflow()
            window.close()
        }
        try #require(await eventually { window.isVisible })
        host.layoutSubtreeIfNeeded()
        let pillsHeight = busy.pills.reduce(CGFloat.zero) { $0 + $1.height + 1 }
        let fromTop = 24 + CGFloat(row) * cell.height + 22 + 1 + pillsHeight + 6
        let point = host.convert(
            NSPoint(x: CGFloat(column) * cell.width + 24, y: host.isFlipped ? fromTop : host.bounds.height - fromTop),
            to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        try #require(
            await eventually {
                harness.model.period != month || window.childWindows?.contains(where: \.isVisible) == true
            }, "The Month overflow control must handle the click.")
        #expect(harness.model.period == month)
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        let clickOnScreen = window.convertPoint(toScreen: point)
        #expect(
            child.frame.insetBy(dx: -24, dy: -24).contains(clickOnScreen), "The popover must meet the clicked cell.")
        try await chooseMonthOverflowRowPadding(model: harness.model, in: child, parent: window)
        try await checkPushAndBack(first: "all", second: "early", model: harness.model, parent: window, child: child)
    }

    private func chooseMonthOverflowRowPadding(model: CalendarModel, in child: NSWindow, parent: NSWindow) async throws
    {
        let parentID = "calendar-overflow-parent-\(UUID())"
        let childID = "calendar-overflow-child-\(UUID())"
        parent.setAccessibilityIdentifier(parentID)
        child.setAccessibilityIdentifier(childID)
        NSApp.activate()
        child.makeKey()
        let screen = try #require(NSScreen.screens.first)
        func secondRow() -> AXFrames.Node? {
            [childID, parentID].lazy.flatMap { AXFrames.read(windowIdentifier: $0) }.first {
                $0.label.contains("Early review") && !$0.frame.isEmpty
                    && child.frame.contains(NSPoint(x: $0.frame.midX, y: screen.frame.maxY - $0.frame.midY))
            }
        }
        try #require(await eventually { child.isKeyWindow && secondRow() != nil })
        let row = try #require(secondRow())
        let content = try #require(child.contentView)
        let y = child.convertPoint(fromScreen: NSPoint(x: row.frame.midX, y: screen.frame.maxY - row.frame.midY)).y
        let x = content.convert(
            NSPoint(x: content.bounds.maxX - HaloTokens.Spacing.xl2, y: content.bounds.midY), to: nil
        ).x
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: child.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            child.sendEvent(event)
        }
        let target = CalendarObjectKey.event(CalendarModelHarness.key("early"))
        try #require(
            await eventually { model.openPopover == target && child.isVisible },
            "One click in the second row's padding must push that event in the existing popover.")
        try sendKey("\u{f702}", code: 123, to: child)
        try #require(await eventually { model.openPopover == nil && child.isVisible })
        try sendKey("\u{f700}", code: 126, to: child)
    }

    private func checkPushAndBack(
        first: String, second: String, model: CalendarModel, parent: NSWindow, child: NSWindow
    ) async throws {
        let period = model.period
        let width = child.contentView?.frame.width
        let initialFrame = child.frame
        let secondTarget = CalendarObjectKey.event(CalendarModelHarness.key(second))
        let firstTarget = CalendarObjectKey.event(CalendarModelHarness.key(first))

        try sendKey("\u{f701}", code: 125, to: child)
        try sendKey("\r", code: 36, to: child)
        try #require(await eventually { model.openPopover == secondTarget }, "Return must push the selected row.")
        try #require(await eventually { model.presentedEventDetail?.key == CalendarModelHarness.key(second) })
        try #require(await eventually { self.containsDetailsButton(in: child.contentView) })
        #expect(parent.childWindows?.filter(\.isVisible) == [child])
        #expect(child.contentView?.frame.width == width)
        // The same place and width; only the height follows the pushed content.
        #expect(child.frame.minX == initialFrame.minX && child.frame.width == initialFrame.width)

        try sendKey("\u{f702}", code: 123, to: child)
        try #require(await eventually { model.openPopover == nil && child.isVisible }, "Left must go back in place.")
        #expect(model.presentedEventDetail == nil)
        try sendKey("\r", code: 36, to: child)
        try #require(await eventually { model.openPopover == secondTarget }, "Back must keep the selected row.")
        try sendKey("\u{1b}", code: 53, to: child)
        try #require(await eventually { model.openPopover == nil && child.isVisible }, "Esc must go back in place.")
        try sendKey("\u{f700}", code: 126, to: child)
        try sendKey("\r", code: 36, to: child)
        try #require(await eventually { model.openPopover == firstTarget }, "Up must move to the preceding row.")
        #expect(parent.childWindows?.filter(\.isVisible) == [child])
        #expect(child.contentView?.frame.width == width)
        try sendKey("\u{1b}", code: 53, to: child)
        try #require(await eventually { model.openPopover == nil && child.isVisible })
        try sendKey("\u{1b}", code: 53, to: child)
        #expect(await eventually { !child.isVisible })
        #expect(model.period == period)
    }

    private func containsDetailsButton(in view: NSView?) -> Bool {
        if let button = view as? NSButton, button.title == "Open in Calendar" { return true }
        return view?.subviews.contains { containsDetailsButton(in: $0) } == true
    }
}
