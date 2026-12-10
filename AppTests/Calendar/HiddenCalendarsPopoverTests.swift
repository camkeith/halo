import AppKit
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct HiddenCalendarsPopoverTests {
    @Test func showingTheLastHiddenRowKeepsThePopoverOpen() async throws {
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
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try #require(await eventually { window.isVisible })
        section.showHiddenList()
        let didOpen = await eventually { window.childWindows?.contains(where: \.isVisible) == true }
        try #require(didOpen)
        let child = try #require(visibleChild(of: window))
        let content = try #require(child.contentView)
        let didMountRows = await eventually {
            content.layoutSubtreeIfNeeded()
            return self.checkbox("Work", in: content) != nil && self.checkbox("Dictations", in: content) != nil
        }
        try #require(didMountRows)
        let workRow = try #require(checkbox("Work", in: content))
        let dictationsRow = try #require(checkbox("Dictations", in: content))
        #expect(workRow.state == .off)
        #expect(dictationsRow.state == .off)

        workRow.performClick(nil)
        try #require(await harness.model.drawn(["work-event"]))
        #expect(section.hiddenLabel == "Dictations hidden")
        #expect(visibleChild(of: window) === child)

        dictationsRow.performClick(nil)
        #expect(section.hiddenLabel == nil)
        #expect(
            await eventually {
                host.layoutSubtreeIfNeeded()
                content.layoutSubtreeIfNeeded()
                return workRow.state == .on && dictationsRow.state == .on
            })
        // Let SwiftUI reconcile the header after the count reaches zero.
        try await Task.sleep(for: .milliseconds(400))
        #expect(visibleChild(of: window) === child)
        #expect(checkbox("Work", in: content) === workRow)
        #expect(checkbox("Dictations", in: content) === dictationsRow)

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

    private func visibleChild(of window: NSWindow) -> NSWindow? {
        window.childWindows?.first { $0.isVisible }
    }

    private func checkbox(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { self.checkbox(title, in: $0) }.first
    }
}
