import AppKit
import HaloCore
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPopoverLiveTests {
    @Test func syncReplacesVisibleDetailsAndRevocationKeepsThePopoverWithoutPrivateRows() async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        let event = try #require(model.occurrences[key])
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        let coordinator = CalendarPopoverCoordinator()
        defer {
            coordinator.dismissEvent(at: anchor)
            window.close()
        }
        try #require(await eventually { window.isVisible })
        harness.setAccessibility(reduceMotion: true)
        model.selection = .event(key)
        coordinator.openWeekEvent(event, in: model, calendar: .current, at: anchor)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let content = CalendarEventPopoverView(model: model, source: .week(key), calendar: .current, close: {})
        #expect(content.currentEvent?.title == "Original review")
        try #require(await eventually { guests(in: model) == ["First guest"] })

        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        harness.backend.counters.withLock { $0.afterNextParticipantSnapshot = { gate.hold() } }
        harness.database.update(itemID: "review") {
            $0.fields.title = "Renamed review"
            $0.participants.attendees = [FakeCalendar.person("Second guest", email: "second@example.com")]
        }
        harness.backend.postChange()
        let began = await eventually { gate.entered.withLock { $0 } }
        #expect(began, "A same-key sync must re-read the visible details.")
        #expect(content.currentEvent?.title == "Renamed review")
        #expect(guests(in: model) == ["First guest"], "Keep the old detail while a refresh is pending.")
        gate.release.signal()
        released = true
        #expect(await eventually { guests(in: model) == ["Second guest"] })
        #expect(child.isVisible)

        harness.database.setAuthorization(.denied)
        harness.backend.postChange()
        try #require(await eventually { model.service.access == .denied && model.occurrences.isEmpty })
        anchor.removeFromSuperview()
        #expect(model.presentedEventDetail == nil)
        #expect(content.currentEvent == nil)
        #expect(model.openPopover == .event(key))
        #expect(window.childWindows?.first(where: \.isVisible) === child)
    }

    @Test func closingDuringAReadCannotRepublishInvitees() async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        harness.backend.counters.withLock { $0.afterNextParticipantSnapshot = { gate.hold() } }
        model.openPopover = .event(CalendarModelHarness.key("review"))
        try #require(await eventually { gate.entered.withLock { $0 } })
        model.openPopover = nil
        gate.release.signal()
        released = true
        await model.service.store.storeDidChange()
        await Task.yield()
        #expect(model.presentedEventDetail == nil)
    }

    @Test func authorizationLostDuringTheReadDiscardsTheSnapshot() async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let event = try #require(harness.model.occurrences[CalendarModelHarness.key("review")])
        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        harness.backend.counters.withLock { $0.afterNextParticipantSnapshot = { gate.hold() } }
        let read = Task { await harness.service.store.detail(for: event, holdForResolve: false) }
        try #require(await eventually { gate.entered.withLock { $0 } })
        harness.database.setAuthorization(.denied)
        gate.release.signal()
        released = true
        #expect(await read.value == nil)
    }

    private func fixture() -> FakeCalendarDatabase.Event {
        FakeCalendar.event(
            FakeCalendar.fields(
                "review", title: "Original review", start: FakeCalendar.date(9, 10), hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("First guest", email: "first@example.com")]))
    }

    private func guests(in model: CalendarModel) -> [String]? {
        model.presentedEventDetail?.invitees.map(\.displayName)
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
