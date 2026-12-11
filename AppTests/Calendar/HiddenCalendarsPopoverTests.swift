import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct HiddenCalendarsPopoverTests {
    enum Activation: CaseIterable { case checkbox, padding, space }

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
        try #require(didMountRows)
        let workRow = try #require(button("Work", in: content))
        let dictationsRow = try #require(button("Dictations", in: content))
        #expect(workRow.accessibilityRole() == .checkBox)
        #expect(dictationsRow.accessibilityRole() == .checkBox)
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
        let events: [NSEvent]
        if activation == .space {
            try #require(window.makeFirstResponder(button))
            try #require(window.firstResponder === button)
            events = try [NSEvent.EventType.keyDown, .keyUp].map { type in
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: time,
                        windowNumber: window.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ",
                        isARepeat: false, keyCode: 49))
            }
        } else {
            let frame = button.convert(button.bounds, to: nil)
            var point = NSPoint(x: frame.minX + HaloTokens.Spacing.sm, y: frame.midY)
            if activation == .padding {
                point.x = content.convert(content.bounds, to: nil).maxX - HaloTokens.Spacing.xl2
                try #require(point.x > frame.maxX)
            }
            events = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: time,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0))
            }
        }
        // Native controls may track the corresponding up event inside the down event.
        for event in events { NSApp.postEvent(event, atStart: false) }
    }

    private func visibleChild(of window: NSWindow) -> NSWindow? {
        window.childWindows?.first { $0.isVisible }
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }
}
