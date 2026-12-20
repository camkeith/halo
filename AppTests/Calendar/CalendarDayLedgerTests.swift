import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDayLedgerTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func clickingAgendaRowPaddingSelectsTheEventInTheLedger() async throws {
        let day = FakeCalendar.date(9)
        let calendar = Calendar.current
        let interval = try #require(calendar.dateInterval(of: .day, for: day))
        let title = "Project review"
        let key = CalendarModelHarness.key("review")
        let harness = CalendarModelHarness(events: [
            CalendarModelHarness.event("review", title: title, day: 9, hour: 11)
        ])
        let model = harness.model
        model.show(CalendarPeriod(view: .day, interval: interval))
        model.setDayLedgerDisplay(calendar: calendar, showDeclined: false)
        try #require(await harness.drawn(["review"]))

        let host = NSHostingView(
            rootView: CalendarDayLedgerView(model: model, settings: CalendarSettings(), calendar: calendar))
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 360, height: 360), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let identifier = "calendar-agenda-padding-\(UUID())"
        window.setAccessibilityIdentifier(identifier)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        func agendaRow() -> AXFrames.Node? {
            AXFrames.read(windowIdentifier: identifier).first { $0.label.contains(title) && !$0.frame.isEmpty }
        }
        try #require(await eventually { window.isKeyWindow && agendaRow() != nil })
        let row = try #require(agendaRow())
        let screen = try #require(NSScreen.screens.first)
        let y = window.convertPoint(fromScreen: NSPoint(x: row.frame.midX, y: screen.frame.maxY - row.frame.midY)).y
        let x = host.convert(NSPoint(x: host.bounds.maxX - HaloTokens.Spacing.xl, y: host.bounds.midY), to: nil).x
        #expect(model.selection == nil)
        // Until the first layout pass the scroll view's content takes no clicks (macOS 27.3), though AX lists it.
        host.layoutSubtreeIfNeeded()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        try #require(await eventually { model.dayLedgerEvent?.key == key })
        #expect(model.selection == .event(key))
        #expect(model.openPopover == nil)
        #expect(model.period.interval == interval)
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        arguments: ["Return", "Space", "Get Info"]
    )
    func timedBlockMovesFocusIntoTheLedgerAndEscapeReturnsIt(trigger: String) async throws {
        let calendar = CalendarSectionHarness(events: [
            CalendarModelHarness.event("review", day: 9, hour: 11)
        ])
        calendar.model.setAccessibility(reduceMotion: true)
        calendar.section.openDay(FakeCalendar.date(9))
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: library, calendar: calendar.section)
        let window = controller.window
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1060, height: 720))
        window.center()
        library.state.select(.section(.calendar))
        NSApp.activate()
        controller.showUnoccluded()
        defer { window.close() }
        func mountedStrip(in view: NSView?) -> DayStripScrollView? {
            if let strip = view as? DayStripScrollView { return strip }
            return view?.subviews.lazy.compactMap { mountedStrip(in: $0) }.first
        }
        try #require(await eventually { mountedStrip(in: window.contentView)?.contentSize.height ?? 0 > 100 })
        let strip = try #require(mountedStrip(in: window.contentView))
        calendar.section.setWindowVisible(true)
        try #require(await calendar.model.drawn(["review"]))
        try #require(await eventually { strip.documentView?.bounds.height ?? 0 > 0 })

        func key(_ character: String, code: UInt16) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        let model = calendar.model.model
        let selection = CalendarObjectKey.event(CalendarModelHarness.key("review"))
        model.selection = selection
        try #require(await eventually { model.dayLedgerEvent != nil })
        try #require(window.makeFirstResponder(strip))
        #expect(window.firstResponder === strip)
        #expect(model.openPopover == nil)

        switch trigger {
        case "Return": strip.keyDown(with: try key("\r", code: 36))
        case "Space": strip.keyDown(with: try key(" ", code: 49))
        default:
            #expect(controller.canGetCalendarInfo)
            controller.getCalendarInfo()
        }
        try #require(
            await eventually {
                guard let responder = window.firstResponder as? NSView else { return false }
                let point = responder.convert(NSPoint(x: responder.bounds.midX, y: responder.bounds.midY), to: nil)
                let gridFrame = strip.convert(strip.bounds, to: nil)
                return point.x >= gridFrame.maxX
            }, "Opening the selection must move focus out of the grid and into the Day ledger.")
        #expect(model.openPopover == nil)
        #expect(window.childWindows?.contains(where: \.isVisible) != true)
        window.firstResponder?.keyDown(with: try key("\u{1b}", code: 53))
        #expect(await eventually { window.firstResponder === strip }, "Escape returns focus to the grid.")
        #expect(model.selection == selection)
    }

    @Test(arguments: [false, true])
    func selectedDetailRefreshesWithoutReselection(revokeAccess: Bool) async throws {
        let calendar = Calendar.current
        let interval = try #require(calendar.dateInterval(of: .day, for: FakeCalendar.date(9)))
        let fixture = FakeCalendar.event(
            FakeCalendar.fields("review", start: FakeCalendar.date(9, 10), hasNotes: true, hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("Original guest", email: "original@example.com")]),
            notes: "Original notes")
        let harness = CalendarModelHarness(events: [fixture])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        model.show(CalendarPeriod(view: .day, interval: interval))
        model.setDayLedgerDisplay(calendar: calendar, showDeclined: false)
        let workspace = FakeCalendarWorkspace()
        let defaults = try #require(UserDefaults(suiteName: "CalendarDayLedgerTests.\(UUID())"))
        let library = LibraryWindowModel(store: nil, defaults: defaults)
        let router = CalendarDefaultRouter(workspace: workspace, library: library)
        let host = NSHostingView(
            rootView: CalendarDayLedgerView(
                model: model, settings: CalendarSettings(), calendar: calendar, router: router))
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 360, height: 360), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        let key = CalendarModelHarness.key("review")
        model.selection = .event(key)
        func shows(_ guest: String, _ notes: String) -> Bool {
            model.presentedEventDetail?.invitees.map(\.displayName) == [guest]
                && model.presentedEventDetail?.notes == notes
        }
        try #require(await eventually { shows("Original guest", "Original notes") })
        let initialEvent = try #require(model.dayLedgerEvent)

        func edit(guest: String, notes: String, gate: DetailGate) {
            let person = FakeCalendar.person(guest, email: "updated@example.com")
            let database = harness.database
            harness.backend.counters.withLock {
                $0.beforeNextEventSnapshot = {
                    database.update(itemID: "review") {
                        $0.participants.attendees = [person]
                        $0.notes = notes
                    }
                }
                $0.afterNextParticipantSnapshot = { gate.hold() }
            }
            harness.refetch()
        }

        let refresh = DetailGate()
        defer { refresh.release.signal() }
        let generation = try #require(harness.service.cache.latestGeneration)
        edit(guest: "Updated guest", notes: "Updated notes", gate: refresh)
        try #require(await eventually { (harness.service.cache.latestGeneration ?? 0) > generation })
        let began = await eventually { refresh.entered.withLock { $0 } }
        try #require(began, "An accepted fetch with no grid changes must refresh the selected ledger detail.")
        #expect(model.dayLedgerEvent == initialEvent)
        #expect(shows("Original guest", "Original notes"))
        refresh.release.signal()
        try #require(await eventually { shows("Updated guest", "Updated notes") })
        #expect(model.selection == .event(key))

        let interrupted = DetailGate()
        defer { interrupted.release.signal() }
        edit(guest: "Must not reappear", notes: "Must not reappear", gate: interrupted)
        try #require(await eventually { interrupted.entered.withLock { $0 } })
        if revokeAccess {
            harness.database.setAuthorization(.denied)
        } else {
            model.selection = nil
            #expect(model.presentedEventDetail == nil)
        }
        interrupted.release.signal()
        await harness.service.checkAccess()
        try #require(await eventually { model.presentedEventDetail == nil })
        #expect(model.dayLedgerEvent == nil)
        if revokeAccess {
            #expect(harness.service.access == .denied)
            try #require(
                await eventually {
                    host.layoutSubtreeIfNeeded()
                    return button("Open System Settings", in: host) != nil
                }, "Revoking access must replace the selected detail, not return to Agenda.")
            #expect(button("Open in Calendar", in: host) == nil)
            try #require(button("Open System Settings", in: host)).performClick(nil)
            try #require(await eventually { !workspace.opened.isEmpty })
            #expect(
                workspace.opened.map(\.absoluteString) == [
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
                ])
            try #require(button("Close", in: host)).performClick(nil)
            #expect(await eventually { model.selection == nil && button("Open System Settings", in: host) == nil })
        } else {
            #expect(button("Open System Settings", in: host) == nil)
        }
    }

    @Test func confirmedDeletionKeepsTheDayLedgerOpenWithoutPrivateRowsOrActions() async throws {
        let calendar = Calendar.current
        let start = FakeCalendar.date(9, 10)
        let interval = try #require(calendar.dateInterval(of: .day, for: start))
        let fixture = FakeCalendar.event(
            FakeCalendar.fields("review", title: "Ledger review", start: start, hasNotes: true, hasAttendees: true),
            participants: .init(organizer: nil, attendees: [FakeCalendar.person("Private guest", email: "guest@test")]),
            notes: "Private notes")
        let harness = CalendarModelHarness(events: [fixture])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        model.show(CalendarPeriod(view: .day, interval: interval))
        model.setDayLedgerDisplay(calendar: calendar, showDeclined: false)
        let router = CalendarFixtureRouter()
        let host = NSHostingView(
            rootView: CalendarDayLedgerView(
                model: model, settings: CalendarSettings(), calendar: calendar, router: router))
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 360, height: 360), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        let key = CalendarModelHarness.key("review")
        model.selection = .event(key)
        try #require(await eventually { model.presentedEventDetail?.notes == "Private notes" })
        try #require(await eventually { button("Open in Calendar", in: host) != nil })

        harness.database.remove(itemID: "review")
        harness.refetch()
        try #require(await eventually { model.occurrences[key] == nil })
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return button("Close", in: host)?.keyEquivalent == "\r"
            }, "A confirmed deletion must leave the selected ledger open with Close, not switch to Agenda.")
        #expect(model.selection == .event(key))
        #expect(harness.backend.counters.withLock { $0.refreshReads } == 1)
        #expect(model.presentedEventDetail == nil)
        #expect(button("Open in Calendar", in: host) == nil)
        #expect(window.childWindows?.isEmpty != false)
        try #require(button("Close", in: host)).performClick(nil)
        #expect(await eventually { model.selection == nil && button("Close", in: host) == nil })
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }

    private final class DetailGate: Sendable {
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)

        func hold() {
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + waitLimit(.seconds(10)) / .seconds(1))
        }
    }
}
