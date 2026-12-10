import AppKit
import HaloCore
import SwiftUI
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDayLedgerTests {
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
            _ = release.wait(timeout: .now() + 10)
        }
    }
}
