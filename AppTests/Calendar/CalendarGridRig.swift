import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// The Calendar section mounted in an ordinary window, for tests that send keys and mouse events to the Week grid and
/// its popovers. The window is ordered in so a popover can open, but never needs to be key: keys go to the view or the
/// popover's window directly.
@MainActor final class CalendarGridRig {
    let fixture: CalendarSectionHarness
    let window: NSWindow
    let host: NSHostingView<CalendarSectionView>
    private(set) var spoken: [(text: String, priority: NSAccessibilityPriorityLevel)] = []

    var section: CalendarSection { fixture.section }
    var model: CalendarModel { fixture.model.model }

    /// The week of Monday, December 7, 2026, with now on Wednesday at 11:00.
    init(
        events: [FakeCalendarDatabase.Event], haloSources: [any CalendarHaloItemSource] = [],
        configure: (inout CalendarSettings) -> Void = { _ in }
    ) throws {
        _ = NSApplication.shared
        fixture = CalendarSectionHarness(events: events, haloSources: haloSources) {
            $0.firstWeekday = 2
            $0.hourHeight = 64
            configure(&$0)
        }
        fixture.model.setAccessibility(reduceMotion: true)
        host = NSHostingView(rootView: CalendarSectionView(section: fixture.section))
        host.sizingOptions = []
        let screen = try #require(NSScreen.main).visibleFrame
        window = NSWindow(
            contentRect: NSRect(x: screen.midX - 448, y: screen.midY - 270, width: 896, height: 540),
            styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = try #require(window.contentView)
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        window.orderFront(nil)
        section.setWindowVisible(true)
        section.popovers.announce = { [weak self] in self?.spoken.append(($0, $1)) }
    }

    func close() {
        section.popovers.dismissEventImmediately()
        window.close()
    }

    static func key(_ id: String) -> OccurrenceKey { CalendarModelHarness.key(id) }

    /// Waits for the events and a laid-out strip, scrolls to 8:00 and gives the strip the keyboard.
    func ready(_ ids: Set<String>) async throws -> DayStripScrollView {
        try #require(await fixture.model.drawn(ids))
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                guard let strip = findStrip(in: host) else { return false }
                return strip.contentView.bounds.height > 100 && strip.documentView?.bounds.width ?? 0 > 800
            }, "The Week grid must fill the window.")
        let strip = try #require(findStrip(in: host))
        strip.contentView.scroll(to: NSPoint(x: 0, y: 8 * section.settings.hourHeight))
        strip.reflectScrolledClipView(strip.contentView)
        try #require(window.makeFirstResponder(strip))
        return strip
    }

    private func findStrip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        return view.subviews.lazy.compactMap { self.findStrip(in: $0) }.first
    }

    /// The open popover's window.
    var child: NSWindow? { window.childWindows?.first(where: \.isVisible) }

    enum Arrow: UInt16 {
        case left = 123
        case right, down, up
    }

    static func event(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws
        -> NSEvent
    {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
    }

    private static let arrowText: [Arrow: String] = [
        .left: "\u{F702}", .right: "\u{F703}", .down: "\u{F701}", .up: "\u{F700}",
    ]

    func press(_ arrow: Arrow, in target: NSWindow? = nil) throws {
        try send(arrow.rawValue, Self.arrowText[arrow] ?? "", to: target)
    }

    func pressReturn(in target: NSWindow? = nil) throws { try send(36, "\r", to: target) }
    func pressEscape(in target: NSWindow? = nil) throws { try send(53, "\u{1b}", to: target) }
    func pressTab(_ flags: NSEvent.ModifierFlags = [], in target: NSWindow? = nil) throws {
        try send(48, "\t", flags, to: target)
    }

    /// To the popover through the app, where its key monitor listens; to the grid through its first responder.
    func send(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [], to target: NSWindow? = nil) throws {
        if let target {
            NSApp.sendEvent(try Self.event(code, text, flags, in: target))
        } else {
            window.firstResponder?.keyDown(with: try Self.event(code, text, flags, in: window))
        }
    }

    /// Selects `id` and opens its Week popover with Return.
    func open(_ id: String) async throws -> NSWindow {
        model.selection = .event(Self.key(id))
        try #require(await eventually { section.canGetWeekEventInfo }, "The block of \(id) must be visible.")
        try pressReturn()
        try #require(await eventually { model.openPopover == .event(Self.key(id)) })
        return try #require(child)
    }
}
