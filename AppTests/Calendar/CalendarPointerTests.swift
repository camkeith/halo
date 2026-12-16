import AppKit
import ApplicationServices
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPointerTests {
    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        arguments: [1, 2]
    )
    func weekEventClickOpensDetails(clicks: Int) async throws {
        let harness = CalendarModelHarness(events: [CalendarModelHarness.event("Review", day: 9, hour: 10)])
        try #require(await harness.drawn(["Review"]))
        let model = harness.model
        let key = CalendarModelHarness.key("Review")
        let event = try #require(model.occurrences[key])
        let window = show(
            Text(event.title)
                .frame(width: 160, height: 50)
                .contentShape(Rectangle())
                .modifier(
                    CalendarTimedEventInteraction(
                        model: model, event: event, calendar: .current, select: { model.selection = $0 },
                        popovers: CalendarPopoverCoordinator())))
        defer {
            model.openPopover = nil
            window.close()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try #require(await eventually { window.isKeyWindow })
        try await Task.sleep(for: .milliseconds(200))
        let host = try #require(window.contentView)
        let point = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
        for count in 1...clicks {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count,
                        pressure: type == .leftMouseDown ? 1 : 0))
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        try #require(await eventually { model.selection == .event(key) }, "The click must reach the event block.")
        #expect(await eventually { model.openPopover == .event(key) })
    }
}

@MainActor @Suite struct CalendarSlotPointerTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func clickingAnEmptyWeekSlotClosesDetailsAndPlacesTheCursorAtTheClickedDayAndMinute() async throws {
        let harness = CalendarModelHarness(events: [CalendarModelHarness.event("review", day: 9, hour: 12)])
        try #require(await harness.drawn(["review"]))
        harness.setAccessibility(reduceMotion: true)
        let model = harness.model
        model.scrollAnchor.minute = 11 * 60
        let settings = CalendarSettings()
        let router = CalendarFixtureRouter()
        let popovers = CalendarPopoverCoordinator(router: router)
        let window = show(
            CalendarDayWeekView(
                model: model, settings: settings, calendar: .current, now: FakeCalendar.date(9, 11),
                isFocused: true, popovers: popovers),
            size: CGSize(width: 910, height: 480))
        defer {
            popovers.dismissEventImmediately()
            window.close()
        }
        let key = CalendarModelHarness.key("review")
        model.selection = .event(key)
        try #require(await eventually { popovers.canOpenSelectedWeekEvent(in: model) })
        try #require(popovers.openSelectedWeekEvent(in: model, calendar: .current, beforeOpen: {}))
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        let strip = try #require(popovers.weekGrid)
        let document = try #require(strip.documentView)
        #expect(strip.contentView.bounds.minY > 0)

        // Thursday is the fourth visible column. Aim just inside its 4:00 PM row, not the event's day.
        let x = TimeGutterView.width + 3.5 * strip.configuration.columnWidth
        let y = 16 * settings.hourHeight + 0.25
        let inDocument = NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y)
        try #require(document.visibleRect.contains(inDocument))
        let point = document.convert(inDocument, to: nil)
        let root = try #require(window.contentView)
        let eventY = 12.5 * settings.hourHeight
        let eventPoint = document.convert(
            NSPoint(
                x: TimeGutterView.width + 2.5 * strip.configuration.columnWidth,
                y: document.isFlipped ? eventY : document.bounds.height - eventY), to: nil)
        let eventHit = root.hitTest(eventPoint)
        #expect(!(eventHit is CalendarEmptySlotTarget.SlotView), "The slot target must not cover an event.")
        let hit = root.hitTest(point)
        let target = try #require(hit as? CalendarEmptySlotTarget.SlotView)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        target.mouseDown(with: event)
        try #require(await eventually { model.selection == nil }, "The click must reach the empty grid.")
        #expect(await eventually { !child.isVisible })
        #expect(model.openPopover == nil)
        #expect(model.slotCursor == FakeCalendar.date(10, 16))
        #expect(router.performed.isEmpty)
    }
}

@MainActor @Suite(.serialized) struct CalendarPopoverAnchorTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func weekAllDayBarUsesTheClickedDayForPointerAndFirstVisibleDayForKeyboard() async throws {
        func retreatKey(day: Int) -> OccurrenceKey {
            OccurrenceKey(
                itemID: "retreat",
                instance: .wallClock(CalendarWallClock(year: 2026, month: 12, day: day, hour: 0, minute: 0)))
        }
        let key = retreatKey(day: 6)
        let sibling = retreatKey(day: 13)
        let target = FakeCalendar.event(
            FakeCalendar.fields(
                "retreat", title: "Retreat", start: FakeCalendar.date(6), end: FakeCalendar.date(12),
                allDay: true, repeats: true))
        let harness = CalendarModelHarness(events: [
            target,
            FakeCalendar.event(
                FakeCalendar.fields(
                    "retreat", title: "Retreat", start: FakeCalendar.date(13), end: FakeCalendar.date(14),
                    allDay: true, repeats: true)),
        ])
        try #require(await eventually { Set(harness.model.occurrences.keys) == [key, sibling] })
        harness.setAccessibility(reduceMotion: true)
        let model = harness.model
        let popovers = CalendarPopoverCoordinator()
        let calendar = Calendar.current
        let strip = CalendarStripState(
            window: DayStripWindow(around: FakeCalendar.date(7), weekdaysOnly: false, calendar: calendar))
        let grid = CalendarWeekGrid(
            days: strip.realizedDays, occurrences: Array(model.occurrences.values), calendar: calendar,
            settings: CalendarSettings(), dayWidth: strip.columnWidth - 8, allDayOpen: false)
        let context = CalendarGridContext(
            grid: grid, model: model, selection: nil, isFocused: true, now: FakeCalendar.date(5),
            increaseContrast: false, select: { model.selection = $0 }, openDay: { _ in },
            popovers: popovers, beforeOpenEvent: {})
        let headerHeight = CalendarDayHeaderView.dayRowHeight + CalendarDayHeaderView.allDayRowHeight + 1
        let size = CGSize(width: strip.viewport, height: 200)
        let window = show(
            CalendarDayHeaderView(context: context, strip: strip, allDayOpen: .constant(false))
                .frame(height: headerHeight).frame(width: size.width, height: size.height, alignment: .top),
            size: size)
        defer {
            popovers.dismissEventImmediately()
            window.close()
        }
        window.makeKeyAndOrderFront(nil)
        let root = try #require(window.contentView)
        let width = strip.columnWidth
        // The retreat starts in the prefetched column before this viewport and spans several visible days.
        func segment(_ index: Int) -> NSRect {
            NSRect(
                x: CGFloat(index) * width,
                y: root.isFlipped
                    ? CalendarDayHeaderView.dayRowHeight
                    : root.bounds.height - CalendarDayHeaderView.dayRowHeight - CalendarDayHeaderView.allDayRowHeight,
                width: width, height: CalendarDayHeaderView.allDayRowHeight)
        }
        let clicked = segment(2)
        let point = root.convert(NSPoint(x: clicked.midX, y: clicked.midY), to: nil)
        try await Task.sleep(for: .milliseconds(200))
        func click(
            _ count: Int, types: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp],
            flags: NSEvent.ModifierFlags = []
        ) async throws {
            for type in types {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: flags,
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count,
                        pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.postEvent(event, atStart: false)
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        let focusGrid = DayStripScrollView(frame: .zero)
        // The mounted grid accepts focus when its selection action is available.
        focusGrid.openSelection = { [weak model, weak popovers] in
            guard let model, let popovers else { return false }
            if model.period.view == .day { return popovers.focusDayLedger(in: model) }
            return popovers.openSelectedWeekEvent(in: model, calendar: calendar, beforeOpen: {})
        }
        root.addSubview(focusGrid)
        popovers.weekGrid = focusGrid
        let originalSubviews = root.subviews
        func expectPopover(at expectedSegment: NSRect) throws {
            let children = window.childWindows?.filter(\.isVisible) ?? []
            #expect(children.count == 1)
            let positioning = try #require(root.subviews.first { view in !originalSubviews.contains { $0 === view } })
            #expect(expectedSegment.insetBy(dx: -1, dy: -1).contains(positioning.frame))
            #expect(positioning.frame.width >= width - 3)
        }

        model.selection = .event(key)
        try #require(
            popovers.openSelectedWeekEvent(in: model, calendar: calendar, beforeOpen: {}),
            "Keyboard activation must open the selected all-day bar.")
        try #require(await eventually { model.openPopover == .event(key) })
        try expectPopover(at: segment(0))
        popovers.dismissEventImmediately()
        model.selection = nil

        try await click(1, types: [.leftMouseDown])
        #expect(model.openPopover == nil)
        try await click(1, types: [.leftMouseDragged, .leftMouseUp])
        #expect(model.openPopover == nil)
        strip.isMoving = true
        try await click(1)
        #expect(model.openPopover == nil)
        strip.isMoving = false
        try await click(1, types: [.rightMouseDown, .rightMouseUp])
        #expect(model.openPopover == nil)
        try await click(1, flags: [.control])
        #expect(model.openPopover == nil)

        try await click(1)
        try #require(await eventually { model.openPopover == .event(key) })
        #expect(model.selection == .event(key))
        try expectPopover(at: clicked)
        let visible = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visible)
        try await click(2)
        try expectPopover(at: clicked)
        #expect(child.isVisible)
        try await click(1)
        #expect(await eventually { !child.isVisible && model.openPopover == nil })
        try await click(1)
        try #require(await eventually { model.openPopover == .event(key) })
        let reopened = window.childWindows?.first(where: \.isVisible)
        let detail = try #require(reopened)
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: detail.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        NSApp.sendEvent(escape)
        try #require(await eventually { model.openPopover == nil && window.firstResponder === focusGrid })
        #expect(model.selection == .event(key))

        let day = FakeCalendar.date(9)
        model.show(CalendarPeriod(view: .day, interval: DateInterval(start: day, duration: 86400)))
        model.setDayLedgerDisplay(calendar: calendar, showDeclined: true)
        try #require(await harness.drawn(["retreat"]))
        let ledger = NSTextField(frame: .zero)
        root.addSubview(ledger)
        popovers.dayGrid = focusGrid
        popovers.dayLedgerRoot = ledger
        try await click(1)
        #expect(model.dayLedgerEvent?.key == key && window.firstResponder === focusGrid)
        try await click(2)
        #expect(window.firstResponder === ledger || window.firstResponder === ledger.currentEditor())
        try await click(1)
        #expect(popovers.focusDayLedger(in: model))
        #expect(model.openPopover == nil)

        model.show(CalendarPeriod(view: .week, interval: CalendarModelHarness.week))
        for revokeAccess in [false, true] {
            try #require(await eventually { Set(model.occurrences.keys) == [key, sibling] })
            try await click(1)
            try #require(await eventually { model.selection == .event(key) && model.openPopover == .event(key) })
            popovers.dismissEventImmediately()
            model.selection = nil

            let hit = try #require(root.hitTest(point) as? CalendarEventPointerView.HitView)
            try #require(hit.key == key)
            try await click(1, types: [.leftMouseDown])
            try #require(await eventually { hit.pressed })
            if revokeAccess {
                harness.database.setAuthorization(.denied)
                harness.backend.postChange()
                try #require(await eventually { model.service.access == .denied && model.occurrences.isEmpty })
            } else {
                harness.database.state.withLock { state in
                    state.events.removeAll {
                        $0.fields.itemID == "retreat" && $0.fields.occurrenceDate == target.fields.start
                    }
                }
                harness.refetch()
                try #require(await eventually { Set(model.occurrences.keys) == [sibling] })
            }
            try await click(1, types: [.leftMouseUp])
            try #require(await eventually { !hit.pressed })
            #expect(model.selection == nil)
            #expect(model.openPopover == nil)
            #expect(window.childWindows?.contains(where: \.isVisible) != true)
            if !revokeAccess {
                harness.database.add(target)
                harness.refetch()
            }
        }
    }
}

@MainActor @Suite struct CalendarPopoverPresenterTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func clickingTheOpenWeekBlockDismissesDetailsWithoutReopening() async throws {
        let harness = CalendarModelHarness(events: [CalendarModelHarness.event("Review", day: 9, hour: 10)])
        try #require(await harness.drawn(["Review"]))
        harness.setAccessibility(reduceMotion: true)
        let model = harness.model
        let key = CalendarModelHarness.key("Review")
        let event = try #require(model.occurrences[key])
        let popovers = CalendarPopoverCoordinator()
        var openings = 0
        var selections = 0
        let window = show(
            Text(event.title)
                .frame(width: 160, height: 50)
                .contentShape(Rectangle())
                .modifier(
                    CalendarTimedEventInteraction(
                        model: model, event: event, calendar: .current,
                        select: {
                            selections += 1
                            model.selection = $0
                        }, popovers: popovers, beforeOpen: { openings += 1 })))
        defer {
            popovers.dismissEventImmediately()
            window.close()
        }
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let point = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
        // A synthetic clickCount of 2 commits the exclusive SwiftUI tap recognizer without a real mouse.
        func click(_ number: Int, count: Int = 1) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: count,
                        pressure: type == .leftMouseDown ? 1 : 0))
                NSApplication.shared.postEvent(event, atStart: false)
                try await Task.sleep(for: .milliseconds(30))
            }
        }

        try await click(1)
        try await click(2, count: 2)
        try #require(await eventually { model.openPopover == .event(key) })
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        try await click(3, count: 2)
        let selectedAgain = await eventually { selections == 2 }
        try #require(selectedAgain, "The dismissing click still reaches the block.")
        #expect(!child.isVisible)
        #expect(model.openPopover == nil)
        #expect(model.selection == .event(key))
        #expect(openings == 1)

        try await click(4)
        try await click(5, count: 2)
        #expect(await eventually { model.openPopover == .event(key) && openings == 2 })
    }
}

extension CalendarPointerTests {
    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1")
    )
    func monthPillOpensCurrentAnchoredDetailsOnCompletedClick() async throws {
        let day = FakeCalendar.date(9)
        let harness = CalendarModelHarness(events: [
            CalendarModelHarness.event("Review", title: "Review", day: 9, hour: 10)
        ])
        try #require(await harness.drawn(["Review"]))
        harness.setAccessibility(reduceMotion: true)
        let model = harness.model
        let defaults = try #require(UserDefaults(suiteName: "CalendarPointerTests.\(UUID())"))
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.openMonth(day)
        try #require(await harness.drawn(["Review"]))
        let month = model.period
        let size = CGSize(width: 700, height: 384)
        let key = CalendarModelHarness.key("Review")

        let window = show(CalendarMonthView(section: section), size: size)
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        window.setContentSize(size)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try #require(await eventually { window.isKeyWindow }, "The Month window must be key for synthetic clicks.")
        let identifier = "calendar-month-pill-\(UUID())"
        window.setAccessibilityIdentifier(identifier)
        func pillNode() -> AXFrames.Node? {
            AXFrames.read(windowIdentifier: identifier).first {
                ($0.label == "Review" || $0.label.hasPrefix("Review,")) && !$0.frame.isEmpty
            }
        }
        try #require(await eventually { pillNode() != nil })
        let frame = try #require(pillNode()?.frame)
        let primary = try #require(NSScreen.screens.first)
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: primary.frame.maxY - frame.midY))

        func click(
            _ count: Int, types: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp],
            flags: NSEvent.ModifierFlags = []
        ) async throws {
            for type in types {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: flags,
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count,
                        pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.postEvent(event, atStart: false)
                try await Task.sleep(for: .milliseconds(30))
            }
        }

        try await click(1, types: [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        #expect(model.openPopover == nil)
        try await click(1, types: [.rightMouseDown, .rightMouseUp])
        #expect(model.openPopover == nil)
        try await click(1, flags: [.control])
        #expect(model.openPopover == nil)
        try await click(1)
        try #require(await eventually { model.openPopover == .event(key) })
        #expect(model.selection == .event(key))
        let firstVisible = window.childWindows?.first(where: \.isVisible)
        let firstChild = try #require(firstVisible)
        try await click(2)
        #expect(firstChild.isVisible)
        try await click(1)
        try #require(await eventually { !firstChild.isVisible && model.openPopover == nil })
        try #require(section.canGetEventInfo)
        section.getEventInfo()
        try #require(await eventually { model.openPopover == .event(key) })
        let children = window.childWindows?.filter(\.isVisible) ?? []
        #expect(children.count == 1)
        let child = try #require(children.first)
        let pillOnScreen = CGRect(
            x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        #expect(child.frame.insetBy(dx: -12, dy: -12).intersects(pillOnScreen))
        #expect(model.period == month)
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: child.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        child.makeKey()
        try #require(await eventually { child.isKeyWindow && child.firstResponder != nil })
        NSApp.sendEvent(escape)
        try #require(await eventually { !child.isVisible && model.openPopover == nil })
        #expect(model.selection == .event(key))
        #expect(await eventually { window.isKeyWindow && focusedMonthPill() })
        let accessible = try #require(pillNode())
        var names: CFArray?
        try #require(AXUIElementCopyActionNames(accessible.element, &names) == .success)
        let detailsAction = (names as? [String])?.first { name in
            var description: CFString?
            AXUIElementCopyActionDescription(accessible.element, name as CFString, &description)
            return name == "Show Event Details" || (description as String?) == "Show Event Details"
        }
        let action = try #require(detailsAction)
        try #require(AXUIElementPerformAction(accessible.element, action as CFString) == .success)
        try #require(await eventually { model.openPopover == .event(key) })
        section.popovers.dismissEventImmediately()
        try await click(1, types: [.leftMouseDown])
        harness.database.setAuthorization(.denied)
        harness.backend.postChange()
        try #require(await eventually { model.service.access == .denied && model.occurrences.isEmpty })
        try await click(1, types: [.leftMouseUp])
        #expect(model.openPopover == nil)
    }

    private func focusedMonthPill() -> Bool {
        let app = AXUIElementCreateApplication(getpid())
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return false }
        let element = focused as! AXUIElement
        for attribute in [kAXDescriptionAttribute, kAXTitleAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                let label = value as? String, label == "Review" || label.hasPrefix("Review,")
            {
                return true
            }
        }
        return false
    }

    @Test(
        .enabled(if: AXIsProcessTrusted()),
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1")
    )
    func locationAppearsOnItsOwnLineAboveTheValue() async throws {
        let fixture = FakeCalendar.event(
            FakeCalendar.fields("Review", start: FakeCalendar.date(9, 10), location: "Map Room"))
        let harness = CalendarModelHarness(events: [fixture])
        try #require(await harness.drawn(["Review"]))
        let event = try #require(harness.model.occurrences[CalendarModelHarness.key("Review")])
        let window = show(
            CalendarEventPopoverView(model: harness.model, source: .ledger(event), calendar: .current, close: {}))
        defer { window.close() }
        let identifier = "calendar-event-location-\(UUID().uuidString)"
        window.setAccessibilityIdentifier(identifier)
        try #require(
            await eventually {
                AXFrames.read(windowIdentifier: identifier).contains { $0.label == "Map Room" }
            })
        let nodes = AXFrames.read(windowIdentifier: identifier)
        let label = try #require(nodes.first { $0.label == "Location" })
        let value = try #require(nodes.first { $0.label == "Map Room" })
        #expect(label.frame.maxY <= value.frame.minY)
    }
}

@MainActor private func show(_ view: some View, size: CGSize = CGSize(width: 320, height: 300)) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(origin: CGPoint(x: 240, y: 240), size: size), styleMask: [.titled], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.orderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    return window
}

@MainActor @Suite(.serialized) struct CalendarMountedInputTests {
    private let calendar = Calendar.current
    private let day = FakeCalendar.date(9)

    private func retreat(_ day: Int) -> FakeCalendarDatabase.Event {
        FakeCalendar.event(
            FakeCalendar.fields(
                "retreat", title: "Retreat", start: FakeCalendar.date(day), end: FakeCalendar.date(day + 1),
                allDay: true, repeats: true))
    }

    private func occurrence(_ day: Int) -> OccurrenceKey {
        OccurrenceKey(
            itemID: "retreat",
            instance: .wallClock(CalendarWallClock(year: 2026, month: 12, day: day, hour: 0, minute: 0)))
    }

    private func mount(_ view: some View, size: CGSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    private func hit(_ key: OccurrenceKey, at point: CGPoint, in window: NSWindow) async throws
        -> CalendarEventPointerView.HitView
    {
        let root = try #require(window.contentView)
        func target() -> CalendarEventPointerView.HitView? {
            root.layoutSubtreeIfNeeded()
            return root.hitTest(point) as? CalendarEventPointerView.HitView
        }
        try #require(await eventually { target()?.key == key })
        return try #require(target())
    }

    private func mouse(
        _ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow, on hit: CalendarEventPointerView.HitView
    ) throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
    }

    @Test func dayHeaderSingleClickSelectsTheOccurrenceAndReturnFocusesTheLedger() async throws {
        let harness = CalendarModelHarness(events: [retreat(9)])
        let model = harness.model
        harness.setAccessibility(reduceMotion: true)
        let interval = try #require(calendar.dateInterval(of: .day, for: day))
        model.show(CalendarPeriod(view: .day, interval: interval))
        model.setDayLedgerDisplay(calendar: calendar, showDeclined: false)
        let key = occurrence(9)
        try #require(await eventually { model.occurrences[key] != nil })
        let popovers = CalendarPopoverCoordinator()
        let settings = CalendarSettings()
        let window = mount(
            HStack(spacing: 0) {
                CalendarDayWeekView(
                    model: model, settings: settings, calendar: calendar, now: day, isFocused: true, popovers: popovers)
                CalendarDayLedgerView(model: model, settings: settings, calendar: calendar, popovers: popovers)
                    .frame(width: 280)
            }, size: CGSize(width: 960, height: 480))
        defer { window.close() }
        let y =
            window.contentLayoutRect.height - CalendarDayHeaderView.dayRowHeight - CalendarDayHeaderView.allDayRowHeight
            / 2
        let point = CGPoint(x: TimeGutterView.width + 160, y: y)
        let target = try await hit(key, at: point, in: window)
        let grid = try #require(popovers.dayGrid)
        let ledger = try #require(popovers.dayLedgerRoot)
        try mouse(.leftMouseDown, at: point, in: window, on: target)
        try #require(target.pressed && model.selection == nil)
        try mouse(.leftMouseUp, at: point, in: window, on: target)
        try #require(!target.pressed && model.selection == .event(key) && model.dayLedgerEvent?.key == key)
        try #require(window.firstResponder === grid)
        let enter = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.firstResponder?.keyDown(with: enter)
        #expect(window.firstResponder === ledger && model.selection == .event(key))
        #expect(model.openPopover == nil && !window.isVisible)
    }

    @Test(arguments: [false, true])
    func heldMonthPillReleaseIgnoresADeletedOccurrenceOrRevocation(revoke: Bool) async throws {
        let harness = CalendarModelHarness(events: [retreat(9), retreat(13)])
        let model = harness.model
        harness.setAccessibility(reduceMotion: true)
        let suite = "CalendarMountedInputTests.Month.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let section = CalendarSection(
            model: model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.openMonth(day)
        let key = occurrence(9)
        let sibling = occurrence(13)
        try #require(await eventually { Set(model.occurrences.keys) == [key, sibling] })
        let siblingOccurrence = try #require(model.occurrences[sibling])
        let siblingFields = try #require(
            harness.database.state.withLock { state in
                state.events.first {
                    $0.fields.itemID == sibling.itemID && $0.fields.occurrenceDate == FakeCalendar.date(13)
                }?.fields
            })
        let period = model.period
        let window = mount(CalendarMonthView(section: section), size: CGSize(width: 980, height: 540))
        defer { window.close() }
        let root = try #require(window.contentView)
        func targets(in view: NSView) -> [CalendarEventPointerView.HitView] {
            if let hit = view as? CalendarEventPointerView.HitView, hit.key == key, !hit.visibleRect.isEmpty {
                return [hit]
            }
            return view.subviews.flatMap { targets(in: $0) }
        }
        try #require(
            await eventually {
                root.layoutSubtreeIfNeeded()
                return !targets(in: root).isEmpty
            })
        let held = try #require(targets(in: root).first)
        let point = held.convert(NSPoint(x: held.bounds.midX, y: held.bounds.midY), to: nil)
        try #require(try await hit(key, at: point, in: window) === held)
        try #require(!window.isVisible && model.selection == nil && model.openPopover == nil)
        try mouse(.leftMouseDown, at: point, in: window, on: held)
        try #require(held.pressed && model.selection == nil && model.openPopover == nil)
        if revoke {
            harness.database.setAuthorization(.denied)
            harness.backend.postChange()
            try #require(await eventually { model.service.access == .denied && model.occurrences.isEmpty })
        } else {
            harness.database.state.withLock { state in
                state.events.removeAll { $0.fields.itemID == key.itemID && $0.fields.occurrenceDate == day }
            }
            harness.refetch()
            try #require(await eventually { Set(model.occurrences.keys) == [sibling] })
            let remaining = try #require(model.occurrences[sibling])
            #expect(remaining.key == siblingOccurrence.key && remaining.calendarID == siblingOccurrence.calendarID)
            #expect(remaining.title == siblingOccurrence.title)
            #expect(remaining.start == siblingOccurrence.start && remaining.end == siblingOccurrence.end)
        }
        // Release to the original responder even if the live Month view has removed its pill.
        try #require(held.key == key && held.pressed)
        try mouse(.leftMouseUp, at: point, in: window, on: held)
        #expect(!held.pressed && model.selection == nil && model.openPopover == nil)
        #expect(model.period == period && !window.isVisible)
        #expect((window.childWindows ?? []).allSatisfy { !$0.isVisible })
        #expect(
            harness.database.state.withLock { state in
                state.events.first {
                    $0.fields.itemID == sibling.itemID && $0.fields.occurrenceDate == FakeCalendar.date(13)
                }?.fields
            } == siblingFields)
    }

    @Test(arguments: [false, true])
    func heldWeekHeaderReleaseIgnoresADeletedOccurrenceOrRevocation(revoke: Bool) async throws {
        let harness = CalendarModelHarness(events: [retreat(9), retreat(13)])
        let model = harness.model
        let key = occurrence(9)
        let sibling = occurrence(13)
        try #require(await eventually { Set(model.occurrences.keys) == [key, sibling] })
        let strip = CalendarStripState(
            window: DayStripWindow(around: FakeCalendar.date(7), weekdaysOnly: false, calendar: calendar))
        // Hold the original header snapshot and responder while its live backing occurrence changes.
        let grid = CalendarWeekGrid(
            days: strip.realizedDays, occurrences: Array(model.occurrences.values), calendar: calendar,
            settings: CalendarSettings(), dayWidth: strip.columnWidth - 8, allDayOpen: false)
        var selectionCalls = 0
        let context = CalendarGridContext(
            grid: grid, model: model, selection: nil, isFocused: true, now: day,
            increaseContrast: false,
            select: {
                selectionCalls += 1
                model.selection = $0
            }, openDay: { _ in },
            popovers: CalendarPopoverCoordinator(),
            beforeOpenEvent: { Issue.record("A stale release reached presentation.") })
        let height = CalendarDayHeaderView.dayRowHeight + CalendarDayHeaderView.allDayRowHeight + 1
        let window = mount(
            CalendarDayHeaderView(context: context, strip: strip, allDayOpen: .constant(false)),
            size: CGSize(width: strip.viewport, height: height))
        defer { window.close() }
        let point = CGPoint(
            x: strip.columnWidth * 2.5,
            y: height - CalendarDayHeaderView.dayRowHeight - CalendarDayHeaderView.allDayRowHeight / 2)
        let target = try await hit(key, at: point, in: window)
        try mouse(.leftMouseDown, at: point, in: window, on: target)
        try #require(target.pressed && selectionCalls == 0)
        if revoke {
            harness.database.setAuthorization(.denied)
            harness.backend.postChange()
            try #require(await eventually { model.service.access == .denied && model.occurrences.isEmpty })
        } else {
            harness.database.state.withLock { state in
                state.events.removeAll { $0.fields.itemID == key.itemID && $0.fields.occurrenceDate == day }
            }
            harness.refetch()
            try #require(await eventually { Set(model.occurrences.keys) == [sibling] })
        }
        try #require(try await hit(key, at: point, in: window) === target && target.pressed)
        try mouse(.leftMouseUp, at: point, in: window, on: target)
        #expect(!target.pressed && selectionCalls == 0 && model.selection == nil)
        #expect(model.openPopover == nil && !window.isVisible)
    }
}

@MainActor @Suite(.serialized) struct CalendarMountedHoverTests {
    @Test(arguments: [false, true])
    func monthPillHoverRestoresItsFill(dark: Bool) async throws {
        let day = FakeCalendar.date(9)
        let harness = CalendarModelHarness(events: [
            CalendarModelHarness.event("review", day: 9, hour: 10),
            CalendarModelHarness.event("selected", day: 10, hour: 12),
        ])
        let suite = "CalendarMountedHoverTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let section = CalendarSection(
            model: harness.model, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: day), router: CalendarFixtureRouter(),
            datePicker: SystemCalendarDatePickerProvider())
        section.openMonth(day)
        try #require(await harness.drawn(["review", "selected"]))
        try await checkHover(
            CalendarMonthView(section: section), model: harness.model, dark: dark,
            size: CGSize(width: 980, height: 540), targetKey: CalendarModelHarness.key("review"),
            expectedHover: BlockRGB(HaloTokens.Color.sunken, dark ? .dark : .light))
    }

    @Test(arguments: [false, true])
    func weekAllDaySegmentHoverRestoresItsFill(dark: Bool) async throws {
        let harness = CalendarModelHarness(events: [
            FakeCalendar.event(
                FakeCalendar.fields(
                    "retreat", title: "Retreat", start: FakeCalendar.date(6), end: FakeCalendar.date(12), allDay: true)),
            CalendarModelHarness.event("selected", day: 10, hour: 12),
        ])
        try #require(await harness.drawn(["retreat", "selected"]))
        let strip = CalendarStripState(
            window: DayStripWindow(around: FakeCalendar.date(7), weekdaysOnly: false, calendar: .current))
        let grid = CalendarWeekGrid(
            days: strip.realizedDays, occurrences: Array(harness.model.occurrences.values), calendar: .current,
            settings: CalendarSettings(), dayWidth: strip.columnWidth - 8, allDayOpen: false)
        let context = CalendarGridContext(
            grid: grid, model: harness.model, selection: .event(CalendarModelHarness.key("selected")), isFocused: true,
            now: FakeCalendar.date(5), increaseContrast: false, select: { harness.model.selection = $0 },
            openDay: { _ in }, popovers: CalendarPopoverCoordinator(), beforeOpenEvent: {})
        let key = CalendarModelHarness.key("retreat")
        let retreat = try #require(harness.model.occurrences[key])
        let style = EventBlockStyle(
            color: CalendarBlockContent.swatch(retreat.color).rgb(dark: dark), appearance: dark ? .dark : .light)
        try await checkHover(
            CalendarDayHeaderView(context: context, strip: strip, allDayOpen: .constant(false)),
            model: harness.model, dark: dark,
            size: CGSize(
                width: strip.viewport,
                height: CalendarDayHeaderView.dayRowHeight + CalendarDayHeaderView.allDayRowHeight + 1),
            targetKey: key, expectedHover: style.hoverFill)
    }

    private func checkHover(
        _ view: some View, model: CalendarModel, dark: Bool, size: CGSize, targetKey: OccurrenceKey,
        expectedHover: BlockRGB
    ) async throws {
        let selection = CalendarObjectKey.event(CalendarModelHarness.key("selected"))
        model.selection = selection
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        window.contentView = host
        let focus = DayStripScrollView(frame: .zero)
        focus.openSelection = { false }
        host.addSubview(focus)
        try #require(window.makeFirstResponder(focus))
        try #require(window.firstResponder === focus)

        func targets(in view: NSView) -> [CalendarEventPointerView.HitView] {
            if let hit = view as? CalendarEventPointerView.HitView, hit.key == targetKey, !hit.visibleRect.isEmpty {
                return [hit]
            }
            return view.subviews.flatMap { targets(in: $0) }
        }
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return !targets(in: host).isEmpty
            })
        let visible = targets(in: host).sorted {
            $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX
        }
        let hit = visible[visible.count / 2]
        hit.updateTrackingAreas()
        try #require(hit.trackingAreas.contains { $0.owner === hit && $0.options.contains(.mouseEnteredAndExited) })
        let rect = hit.convert(hit.visibleRect.intersection(hit.bounds), to: host)
        // Sample the empty padding below the text baseline, inside the rounded face.
        let sample = NSRect(x: rect.midX - 2, y: host.isFlipped ? rect.maxY - 3 : rect.minY + 1, width: 4, height: 2)
        func fill() -> BlockRGB? {
            host.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: sample) else { return nil }
            host.cacheDisplay(in: sample, to: bitmap)
            // Normalize the bitmap's embedded display profile before reading channel values.
            guard let srgb = bitmap.converting(to: .sRGB, renderingIntent: .default),
                let color = srgb.colorAt(x: srgb.pixelsWide / 2, y: srgb.pixelsHigh / 2)
            else { return nil }
            return BlockRGB(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(
                NSEvent.enterExitEvent(
                    with: type, location: hit.convert(NSPoint(x: hit.bounds.midX, y: hit.bounds.midY), to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, trackingNumber: 0, userData: nil))
        }
        try #require(!window.isVisible)
        let baseline = try #require(fill())
        hit.mouseEntered(with: try event(.mouseEntered))
        try #require(await eventually { fill().map { $0 != baseline } == true })
        let hovered = try #require(fill())
        #expect(hovered.distance(to: expectedHover) <= 3.0 / 255.0)
        #expect(model.selection == selection)
        #expect(window.firstResponder === focus)
        #expect(model.openPopover == nil)
        hit.mouseExited(with: try event(.mouseExited))
        #expect(await eventually { fill() == baseline })
        #expect(model.selection == selection)
        #expect(window.firstResponder === focus)
        #expect(model.openPopover == nil)
        #expect(!window.isVisible)
    }
}
