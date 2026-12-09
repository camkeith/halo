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

@MainActor private func show(_ view: some View) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.orderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    return window
}
