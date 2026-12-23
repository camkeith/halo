import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct HiddenCalendarsPopoverTests {
    enum Activation: CaseIterable { case checkbox, padding, space }

    /// Issue #201: the list opens as the key window, so it draws the active popover material instead of the faded
    /// inactive one over the grid, and Escape reaches it without a click inside first.
    @Test func theListOpensKeyAndEscapeClosesIt() async throws {
        let harness = CalendarSectionHarness(events: [CalendarModelHarness.event("work-event", day: 9, hour: 14)])
        let section = harness.section
        harness.model.setAccessibility(reduceMotion: true)
        try #require(await harness.model.drawn(["work-event"]))
        let work = try #require(section.model.service.calendars.first)
        CalendarVisibility.click(work, .plain, in: section)
        #expect(section.hiddenLabel == "1 calendar hidden")
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 920, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarSectionHeader(section: section))
        window.contentView = host
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        defer {
            section.dismissHiddenList()
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        try #require(await eventually { window.isKeyWindow }, "Recent focus events:\n\(TestHostFocus.focusTrace)")
        // The header draws the hidden button, which the list points at, once it has laid out.
        let didOpen = await eventually {
            host.layoutSubtreeIfNeeded()
            if section.hiddenListRows == nil { section.showHiddenList() }
            return self.visibleChild(of: window) != nil
        }
        try #require(didOpen)
        let child = try #require(visibleChild(of: window))
        #expect(await eventually { child.isKeyWindow }, "the list's popover must open key")
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: child.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                keyCode: 53))
        NSApp.postEvent(escape, atStart: false)
        #expect(await eventually { self.visibleChild(of: window) == nil && section.hiddenListRows == nil })
    }

    /// A row as wide as its calendar's name widened the list, and the checkboxes left the popover's leading edge.
    @Test(arguments: [false, true])
    func aLongCalendarNameIsCutInsideItsRow(inSidebar: Bool) async throws {
        let long = "Cameron and Jon's shared vacation and travel calendar"
        let harness = CalendarSectionHarness(events: [CalendarModelHarness.event("work-event", day: 9, hour: 14)])
        harness.model.database.state.withLock { $0.calendars.append(FakeCalendar.calendar("trips", title: long)) }
        harness.model.refetch()
        let section = harness.section
        try #require(await eventually { section.model.service.calendars.count == 2 })
        for calendar in section.model.service.calendars { CalendarVisibility.click(calendar, .plain, in: section) }
        section.hiddenListRows = section.hiddenRowsToShow
        let width = inSidebar ? HaloTokens.Layout.sidebarMin : PopoverStyle.Width.hiddenCalendars
        let host = NSHostingView(
            rootView: Group {
                if inSidebar {
                    CalendarListView(section: section, inSidebar: true)
                } else {
                    CalendarHiddenList(section: section)
                }
            }.frame(width: width))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 300)
        host.layoutSubtreeIfNeeded()
        let boxes = buttons(in: host).filter { ["Work", long].contains($0.title) }
        #expect(boxes.count == 2)
        for box in boxes {
            let frame = box.convert(box.bounds, to: host)
            #expect(frame.minX >= 0 && frame.maxX <= width, "\(box.title) at \(frame) in \(width)")
        }
        #expect(boxes.first { $0.title == long }?.toolTip == "Show \(long)")
    }

    private func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }

    @Test(arguments: Activation.allCases)
    func showingTheLastHiddenRowKeepsThePopoverOpen(using activation: Activation) async throws {
        let source = CalendarFixtureSource(kind: .dictation, items: [])
        let harness = CalendarSectionHarness(
            events: [CalendarModelHarness.event("work-event", day: 9, hour: 14)], haloSources: [source]
        ) { $0.haloKinds.remove(.dictation) }
        let section = harness.section
        harness.model.setAccessibility(reduceMotion: true)
        try #require(await harness.model.drawn(["work-event"]))
        let work = try #require(section.model.service.calendars.first)
        CalendarVisibility.click(work, .plain, in: section)
        #expect(section.hiddenLabel == "1 calendar and Dictations hidden")
        #expect(section.model.occurrences.isEmpty)

        // Mount the Calendar header without a sidebar, as when the sidebar is collapsed.
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 920, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarSectionHeader(section: section))
        window.contentView = host
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        defer {
            section.dismissHiddenList()
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        try #require(await eventually { window.isVisible })
        section.showHiddenList()
        let didOpen = await eventually { window.childWindows?.contains(where: \.isVisible) == true }
        try #require(didOpen)
        let child = try #require(visibleChild(of: window))
        let content = try #require(child.contentView)
        child.makeKey()
        let didMountRows = await eventually {
            content.layoutSubtreeIfNeeded()
            return child.isKeyWindow && self.button("Work", in: content) != nil
                && self.button("Dictations", in: content) != nil
        }
        try #require(didMountRows, "Recent focus events:\n\(TestHostFocus.focusTrace)")
        let workRow = try #require(button("Work", in: content))
        let dictationsRow = try #require(button("Dictations", in: content))
        if activation == .checkbox {
            let parentID = "hidden-calendars-parent-\(UUID())"
            let childID = "hidden-calendars-child-\(UUID())"
            window.setAccessibilityIdentifier(parentID)
            child.setAccessibilityIdentifier(childID)
            #expect(
                await eventually {
                    let rows = [childID, parentID].flatMap { AXFrames.read(windowIdentifier: $0) }
                        .filter { $0.role == "AXCheckBox" }
                    return rows.contains { $0.label == "Work" } && rows.contains { $0.label == "Dictations" }
                }, "Both visibility rows must be exposed as checkboxes.")
        }
        #expect(workRow.state == .off)
        #expect(dictationsRow.state == .off)

        try activate(workRow, using: activation, in: child, content: content)
        try #require(await harness.model.drawn(["work-event"]))
        #expect(section.hiddenLabel == "Dictations hidden")
        #expect(visibleChild(of: window) === child)
        if activation == .space { #expect(child.firstResponder === workRow) }

        try activate(dictationsRow, using: activation, in: child, content: content)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                content.layoutSubtreeIfNeeded()
                return section.hiddenLabel == nil && workRow.state == .on && dictationsRow.state == .on
            })
        // Let SwiftUI reconcile the header after the count reaches zero.
        try await Task.sleep(for: .milliseconds(400))
        #expect(section.hiddenLabel == nil)
        #expect(visibleChild(of: window) === child)
        #expect(button("Work", in: content) === workRow)
        #expect(button("Dictations", in: content) === dictationsRow)
        if activation == .space { #expect(child.firstResponder === dictationsRow) }

        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: child.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                keyCode: 53))
        NSApp.sendEvent(escape)
        #expect(await eventually { self.visibleChild(of: window) == nil })
        #expect(section.hiddenListRows == nil)
        section.showHiddenList()
        #expect(section.hiddenListRows == nil)
    }

    @Test func showAllRestoresCalendarsAndDictationsAndFocusesThePeriodTitle() async throws {
        let item = CalendarHaloItem(
            id: "fixture-dictation", kind: .dictation, start: FakeCalendar.date(9, 11),
            end: FakeCalendar.date(9, 11, 1), title: "Synthetic dictation")
        let harness = CalendarSectionHarness(
            events: [CalendarModelHarness.event("work-event", day: 9, hour: 14)],
            haloSources: [CalendarFixtureSource(kind: .dictation, items: [item])]
        ) { $0.haloKinds.remove(.dictation) }
        let section = harness.section
        harness.model.setAccessibility(reduceMotion: true)
        section.show(.day, containing: item.start)
        try #require(await harness.model.drawn(["work-event"]))
        let work = try #require(section.model.service.calendars.first)
        CalendarVisibility.click(work, .plain, in: section)
        let hiddenLabel = "1 calendar and Dictations hidden"
        #expect(section.hiddenLabel == hiddenLabel)
        #expect(section.model.occurrences.isEmpty)
        func ledgerItems() -> [CalendarHaloItem] {
            CalendarDayLedgerView(model: section.model, settings: section.settings, calendar: section.calendar)
                .haloItems
        }
        #expect(ledgerItems().isEmpty)

        // There is no sidebar in this fixture, so the header is the only recovery path.
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 920, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarSectionHeader(section: section))
        window.contentView = host
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        defer {
            section.datePicker.closeGoToDate()
            section.dismissHiddenList()
            window.close()
        }
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return section.activateHiddenList != nil
            })
        let previousFocus = NSTextView(frame: .zero)
        host.addSubview(previousFocus)
        try #require(window.makeFirstResponder(previousFocus))
        section.showHiddenList()
        try #require(await eventually { self.visibleChild(of: window) != nil })
        let content = try #require(visibleChild(of: window)?.contentView)
        try #require(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return self.button("Show All", in: content)?.isEnabled == true
            }, "The hidden list must offer Show All.")
        try #require(button("Show All", in: content)).performClick(nil)

        #expect(section.hiddenLabel == nil)
        #expect(section.hiddenListRows == nil)
        let store = CalendarSettingsStore(defaults: harness.defaults)
        #expect(store.loadHiddenCalendars().isEmpty)
        #expect(store.load().haloKinds.contains(.dictation))
        #expect(await harness.model.drawn(["work-event"]))
        #expect(await eventually { ledgerItems() == [item] })
        try #require(await eventually { self.visibleChild(of: window) == nil })
        // The title is the header's focus fallback. The hosted window can record its responder without being key.
        #expect(
            await eventually {
                host.layoutSubtreeIfNeeded()
                guard let responder = window.firstResponder else { return false }
                return responder !== previousFocus && responder !== window && responder !== host
            })
    }

    private func activate(_ button: NSButton, using activation: Activation, in window: NSWindow, content: NSView)
        throws
    {
        let time = ProcessInfo.processInfo.systemUptime
        if activation == .space {
            try #require(window.makeFirstResponder(button))
            try #require(window.firstResponder === button)
            let events = try [NSEvent.EventType.keyDown, .keyUp].map { type in
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: time,
                        windowNumber: window.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ",
                        isARepeat: false, keyCode: 49))
            }
            for event in events { NSApp.postEvent(event, atStart: false) }
        } else {
            let frame = button.convert(button.bounds, to: nil)
            var point = NSPoint(x: frame.minX + HaloTokens.Spacing.sm, y: frame.midY)
            if activation == .padding {
                point.x = content.convert(content.bounds, to: nil).maxX - HaloTokens.Spacing.xl2
                try #require(point.x > frame.maxX)
            }
            func mouseEvent(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: time,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0))
            }
            let down = try mouseEvent(.leftMouseDown)
            let up = try mouseEvent(.leftMouseUp)
            if activation == .checkbox {
                // NSButton tracks mouse-up while processing the mouse-down event.
                NSApp.postEvent(up, atStart: true)
                window.sendEvent(down)
            } else {
                window.sendEvent(down)
                window.sendEvent(up)
            }
        }
    }

    private func visibleChild(of window: NSWindow) -> NSWindow? {
        window.childWindows?.first { $0.isVisible }
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }
}
