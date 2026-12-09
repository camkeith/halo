import AppKit
import SwiftUI
import Testing

@testable import HaloUI

@Suite @MainActor struct DatePickerFocusTests {
    @Test func sameHostReplacementRetiresTheFirstPickerBeforeWaitingForKey() async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        let start = PickerRequest(in: window, x: 70)
        let range = PickerRequest(in: window, x: 200)
        defer {
            range.presenter.dismantle()
            start.presenter.dismantle()
        }

        start.open()
        try await waitFor("the original picker opens") { start.marksReads > 0 }
        try #require(start.isPresented)
        window.holdsKey = { !start.isPresented }
        try #require(!window.isKeyWindow)

        range.open()
        try await waitFor("the replacement opens without an external key-window change") { range.marksReads > 0 }
        #expect(!start.isPresented, "the old picker's binding must clear before its replacement opens")
        #expect(start.applyCount == 0, "replacement cancels rather than committing the old draft")
        #expect(range.isPresented)

        range.anchor.removeFromSuperview()
        try await waitFor("removing the anchor clears its binding") { !range.isPresented }
        range.attach(to: window)
        let previousReads = range.marksReads
        await Task.yield()
        #expect(range.marksReads == previousReads, "reattaching the anchor must not reopen the dismissed picker")
    }

    private func waitFor(_ message: Comment, _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !condition() && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), message)
    }

    @Test func aMenuFocusRequestThatDidNotTakeEffectRestoresThePreviousResponder() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let previous = NSButton(title: "Previous control", target: nil, action: nil)
        let other = NSButton(title: "Other control", target: nil, action: nil)
        let content = try #require(window.contentView)
        content.addSubview(previous)
        content.addSubview(other)
        try #require(window.makeFirstResponder(other))
        try #require(window.firstResponder === other)

        DatePickerPresenter.restorePreviousResponder(
            previous, in: window, focusRequested: true, menuIdentifier: "library-lens-range")

        #expect(window.firstResponder === previous)
    }
}

// Exercise the presenter's key-window gate without activating the test process.
private final class PickerKeyWindow: NSWindow {
    var holdsKey: () -> Bool = { true }
    override var isKeyWindow: Bool { holdsKey() }
}

@MainActor private final class PickerRequest {
    let presenter = DatePickerPresenter()
    let anchor: DatePickerAnchorView
    var isPresented = false
    var marksReads = 0
    var applyCount = 0
    var state: DatePickerState

    init(in window: NSWindow, x: CGFloat) {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US")
        state = DatePickerState(range: nil, now: now, calendar: calendar)
        anchor = DatePickerAnchorView(frame: NSRect(x: x, y: 200, width: 80, height: 24))
        anchor.presenter = presenter
        attach(to: window)
    }

    func attach(to window: NSWindow) {
        window.contentView?.addSubview(anchor)
    }

    func open() {
        isPresented = true
        presenter.update(
            DatePickerAnchor(
                isPresented: Binding(
                    get: { [unowned self] in isPresented }, set: { [unowned self] in isPresented = $0 }),
                state: Binding(get: { [unowned self] in state }, set: { [unowned self] in state = $0 }),
                snapshot: state, pickerContext: .fixed(now: state.now, calendar: state.calendar, reduceMotion: true),
                marks: { [weak self] _ in
                    self?.marksReads += 1
                    return []
                }, focus: nil, apply: { [weak self] _ in self?.applyCount += 1 }), anchor: anchor)
    }
}
