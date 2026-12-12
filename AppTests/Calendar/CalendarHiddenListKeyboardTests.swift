import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarHiddenListKeyboardTests {
    @Test func hiddenListFocusesNavigatesAndTogglesWithoutOrderingAWindow() async throws {
        let harness = CalendarSectionHarness(
            events: [CalendarModelHarness.event("work-event", day: 9, hour: 14)],
            haloSources: [CalendarFixtureSource(kind: .dictation, items: [])]
        ) { $0.haloKinds.remove(.dictation) }
        let section = harness.section
        harness.model.setAccessibility(reduceMotion: true)
        try #require(await harness.model.drawn(["work-event"]))
        let calendar = try #require(section.model.service.calendars.first)
        CalendarVisibility.click(calendar, .plain, in: section)
        let hiddenRows: CalendarSection.HiddenListRows = try #require(section.hiddenRowsToShow)
        section.hiddenListRows = hiddenRows
        let selection = section.model.selection
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CalendarHiddenList(section: section))
        window.contentView = host
        defer {
            section.hiddenListRows = nil
            window.close()
        }
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return self.button("Work", in: host) != nil && self.button("Dictations", in: host) != nil
            })
        let work = try #require(button("Work", in: host))
        let dictations = try #require(button("Dictations", in: host))
        #expect(!window.isVisible)
        try #require(
            await eventually { window.firstResponder === work },
            "The hidden list must focus its first native row without the test assigning focus.")
        #expect(work.accessibilityRole() == .checkBox && dictations.accessibilityRole() == .checkBox)
        #expect(work.state == .off && dictations.state == .off)

        try key(125, characters: "\u{f701}", in: window)
        #expect(window.firstResponder === dictations)
        #expect(work.state == .off && dictations.state == .off && section.model.selection == selection)
        try key(126, characters: "\u{f700}", in: window)
        #expect(window.firstResponder === work)
        try key(49, characters: " ", in: window)
        try #require(await harness.model.drawn(["work-event"]))
        #expect(work.state == .on && section.hiddenLabel == "Dictations hidden")
        try key(125, characters: "\u{f701}", in: window)
        #expect(window.firstResponder === dictations)
        try key(49, characters: " ", in: window)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return section.hiddenLabel == nil && work.state == .on && dictations.state == .on
            })
        #expect(section.hiddenListRows != nil && window.firstResponder === dictations)
        #expect(button("Work", in: host) === work && button("Dictations", in: host) === dictations)
        try key(125, characters: "\u{f701}", in: window)
        #expect(window.firstResponder === dictations && section.model.selection == selection)
        #expect(!window.isVisible)
    }

    private func key(_ code: UInt16, characters: String, in window: NSWindow) throws {
        let responder = try #require(window.firstResponder)
        let events = try [NSEvent.EventType.keyDown, .keyUp].map { type in
            try #require(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        if code == 49 {
            // A native button can track key-up while handling Space. Queue it without activating the app.
            NSApp.postEvent(events[1], atStart: true)
            responder.keyDown(with: events[0])
        } else {
            responder.keyDown(with: events[0])
            window.firstResponder?.keyUp(with: events[1])
        }
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }
}
