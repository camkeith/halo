import AppKit
import ApplicationServices
import HaloCore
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
        try #require(await eventually { window.isVisible })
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
            }
        }
        try #require(await eventually { model.selection == .event(key) }, "The click must reach the event block.")
        #expect(await eventually { model.openPopover == .event(key) })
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

    private func show(_ view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }
}
