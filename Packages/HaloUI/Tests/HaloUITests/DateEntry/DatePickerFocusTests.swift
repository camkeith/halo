import AppKit
import SwiftUI
import Synchronization
import Testing

@testable import HaloUI

@Suite(.serialized) @MainActor struct DatePickerFocusTests {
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

    @Test(arguments: [false, true])
    func aPendingPickerFollowsTheAnchorToItsNewHost(cancelFirst: Bool) async throws {
        _ = NSApplication.shared
        let first = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        let second = PickerKeyWindow(
            contentRect: NSRect(x: 120, y: 210, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        let request = PickerRequest(in: first, x: 70)
        defer {
            request.presenter.dismantle()
            second.close()
            first.close()
        }
        var firstKeyChecks = 0
        var secondKeyChecks = 0
        first.holdsKey = {
            firstKeyChecks += 1
            return false
        }
        second.holdsKey = {
            secondKeyChecks += 1
            return false
        }
        request.open()
        try await waitFor("the first host is checked for key status") { firstKeyChecks >= 2 }
        #expect(request.marksReads == 0)
        if cancelFirst {
            request.isPresented = false
            request.update()
        }
        request.anchor.removeFromSuperview()
        request.attach(to: second)
        if cancelFirst { request.open() }
        try await waitFor("the new host is checked for key status") { secondKeyChecks >= 2 }
        #expect(request.marksReads == 0)

        second.holdsKey = { true }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: second)
        try await waitFor("the pending picker opens when its new host becomes key") { request.marksReads == 1 }
        #expect(request.applyCount == 0)
    }

    @Test(arguments: [NSEvent.EventType.leftMouseDown, .leftMouseUp], [true, false])
    func onlyTheClosingClicksReleaseIsSuppressed(closingEvent: NSEvent.EventType, sameClick: Bool) async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let shown = PopoverShowCapture(presenter: request.presenter)
        defer { shown.stop() }
        request.open()
        try await waitFor("the picker opens") { shown.popover?.isShown == true }
        let popover = try #require(shown.popover)
        let point = request.anchor.convert(NSPoint(x: 40, y: 12), to: nil)
        let timestamp = ProcessInfo.processInfo.systemUptime
        func mouseEvent(_ type: NSEvent.EventType, number: Int, elapsed: TimeInterval) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: timestamp + elapsed,
                    windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
        }
        // Drive the outside-close delegate through the native popover, then deliver the anchor's open request.
        request.currentEvent = try mouseEvent(closingEvent, number: 41, elapsed: 0)
        popover.close()
        try #require(!popover.isShown && !request.isPresented)
        let releaseDelay = closingEvent == .leftMouseUp && sameClick ? 0 : 0.03
        let releaseNumber = sameClick || closingEvent == .leftMouseUp ? 41 : 42
        request.currentEvent = try mouseEvent(.leftMouseUp, number: releaseNumber, elapsed: releaseDelay)
        request.open()

        if sameClick {
            try await waitFor("the closing click's release cancels its open request") { !request.isPresented }
            #expect(request.marksReads == 1)
        } else {
            let reopened = PopoverShowCapture(presenter: request.presenter)
            defer { reopened.stop() }
            try await waitFor("a separate quick click opens the picker again") { reopened.popover?.isShown == true }
            #expect(request.isPresented)
        }
        #expect(request.applyCount == 0)
    }

    @Test func aMovingClockDoesNotFeedBackThroughTheOpenPickerBinding() async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let calendar = request.state.calendar
        let today = request.state.today
        let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let clock = Mutex(request.state.now)
        request.context = DatePickerContext(
            now: {
                clock.withLock { instant in
                    defer { instant += 1 }
                    return instant
                }
            }, calendar: { calendar }, increaseContrast: { false }, reduceMotion: { true })
        let openingRange = request.state.applyValue
        request.open()
        try await waitFor("the picker opens") { request.marksReads > 0 }

        let readsBeforeUpdate = request.marksReads
        let writesBeforeUpdate = request.stateWrites
        request.echoStateUpdates = true
        request.update()
        try await waitFor("the caller update re-reads marks") { request.marksReads > readsBeforeUpdate }
        #expect(request.marksReads == readsBeforeUpdate + 1)
        #expect(request.stateWrites == writesBeforeUpdate, "an advancing clock alone must not republish the draft")

        request.marks = [today]
        request.update()
        try await waitFor("a new same-day mark is published") { request.state.gridModel.marks == [today] }
        #expect(request.stateWrites == writesBeforeUpdate + 1)

        request.marks = [nextDay]
        clock.withLock { $0 = nextDay }
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        #expect(request.state.today == nextDay)
        #expect(request.state.gridModel.marks == [nextDay])
        #expect(request.state.applyValue == openingRange)
    }

    @Test func editingAfterAnIdleClockAdvanceResolvesAgainstTheCurrentInstant() async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let calendar = request.state.calendar
        let today = request.state.today
        let morning = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today))
        let noon = try #require(calendar.date(byAdding: .hour, value: 3, to: morning))
        request.state = DatePickerState(mode: .dateAndTime, value: morning, now: morning, calendar: calendar)
        let clock = Mutex(morning)
        request.context = DatePickerContext(
            now: { clock.withLock { $0 } }, calendar: { calendar }, increaseContrast: { false }, reduceMotion: { true })
        request.open()
        try await waitFor("the picker opens") { request.marksReads > 0 }

        clock.withLock { $0 = noon }
        request.presenter.type("in 30 minutes")
        let expected = try #require(calendar.date(byAdding: .minute, value: 30, to: noon))
        #expect(request.state.applyValue == .date(expected))
        let words = DateEntryFormat.previewText(
            expected, hasTime: true, timeZone: calendar.timeZone, calendar: calendar, now: noon)
        #expect(request.state.preview == .resolved(words))
    }

    @Test(arguments: [false, true])
    func anEarlierAnchorSnapshotCannotReplaceTheCurrentDraft(existingBox: Bool) {
        _ = NSApplication.shared
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let now = request.state.now
        let opening = DatePickerState(mode: .dateAndTime, value: now, now: now, calendar: request.state.calendar)
        request.state = opening
        request.state.type("thu")
        let earlier = request.configuration
        request.state = opening
        request.state.type("t")
        let fresh = request.state
        if existingBox { request.update() }

        request.presenter.update(earlier, anchor: request.anchor)
        #expect(request.state == fresh)
        // An echo of the live text should agree with the box and leave the original edit time alone.
        request.presenter.type("t")
        #expect(request.state == fresh)
        #expect(request.stateWrites == 0)

        request.presenter.type("tomorrow")
        #expect(request.state.typedText == "tomorrow" && request.stateWrites == 1)
        #expect(!window.isVisible)
    }

    @Test func aRetiredPickerCannotReplaceTheNextOpeningsDraft() async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let opening = DatePickerState(
            mode: .dateAndTime, value: request.state.now, now: request.state.now, calendar: request.state.calendar)
        request.state = opening
        let first = PopoverShowCapture(presenter: request.presenter)
        defer { first.stop() }
        request.open()
        try await waitFor("the first native picker") { first.popover?.isShown == true }
        let previous = try #require(first.popover?.contentViewController as? DatePickerHostingController)
        previous.rootView.type("thu")
        try #require(request.state.typedText == "thu")
        previous.rootView.close(.apply)
        try await waitFor("the previous picker to finish applying") {
            first.popover?.isShown == false && request.applyCount == 1
        }

        request.state = opening
        request.state.type("t")
        let second = PopoverShowCapture(presenter: request.presenter)
        defer { second.stop() }
        request.open()
        // The outgoing editor can finish writing even before the replacement has mounted.
        previous.rootView.type("thu")
        #expect(request.state.typedText == "t")
        try await waitFor("the replacement native picker") { second.popover?.isShown == true }
        let current = try #require(second.popover?.contentViewController as? DatePickerHostingController)
        try #require(current !== previous)
        previous.rootView.type("thu")
        previous.rootView.box.state.type("friday")
        previous.rootView.close(.cancel)
        #expect(request.isPresented)
        #expect(current.rootView.box.state.typedText == "t")
        #expect(request.state.typedText == "t")
        current.rootView.type("tomorrow")
        #expect(request.state.typedText == "tomorrow")
    }

    @Test func unchangedTextFromTheEditorDoesNotStartASettleTimer() {
        _ = NSApplication.shared
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let now = request.state.now
        let calendar = request.state.calendar
        request.state = DatePickerState(mode: .date, value: now, now: now, calendar: calendar)
        request.state.type("tomorrow")
        let originalEdit = ContinuousClock.now.advanced(by: .seconds(-1))
        request.state.type("tomorrow at", at: originalEdit)
        let pending = request.state.preview
        request.update()

        request.presenter.type("tomorrow at")
        #expect(request.state.lastEdit == originalEdit)
        #expect(request.state.preview == pending)

        request.presenter.type("tomorrow at 3pm")
        #expect(request.state.lastEdit != originalEdit)
        #expect(request.state.applyValue != nil)
    }

    @Test(arguments: [false, true]) func localeChangeRefreshesAnOpenPickerWithoutReplacingItsDraft(
        isEditingTime: Bool
    ) async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        var us = request.state.calendar
        us.firstWeekday = 1
        var gb = us
        gb.locale = Locale(identifier: "en_GB")
        gb.firstWeekday = 2
        let now = request.state.now
        let selected = try #require(us.date(bySettingHour: 15, minute: 30, second: 0, of: now))
        let calendar = Mutex(us)
        request.state = DatePickerState(mode: .dateAndTime, value: selected, now: now, calendar: us)
        request.context = DatePickerContext(
            now: { now }, calendar: { calendar.withLock { $0 } }, increaseContrast: { false }, reduceMotion: { true })
        let shown = PopoverShowCapture(presenter: request.presenter)
        defer { shown.stop() }
        request.open()
        try await waitFor("the native popover is shown") { shown.popover?.isShown == true }
        let controller = try #require(shown.popover?.contentViewController as? DatePickerHostingController)
        let pickerWindow = try #require(controller.view.window)
        let frame = pickerWindow.frame
        let draft = controller.rootView.box
        try #require(draft.state.timeText == "3:30 PM")
        try #require(draft.state.gridModel.weekdayInitials.first == "S")
        if isEditingTime { draft.state.timeText = "15:07" }
        let candidate = draft.state.applyValue

        calendar.withLock { $0 = gb }
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)

        #expect(draft.state.timeText == (isEditingTime ? "15:07" : "15:30"))
        #expect(draft.state.gridModel.weekdayInitials == ["M", "T", "W", "T", "F", "S", "S"])
        #expect(draft.state.applyValue == candidate)
        #expect(request.state == draft.state)
        #expect(controller.view.window === pickerWindow)
        #expect(pickerWindow.frame == frame)
        #expect(shown.popover?.isShown == true)
    }

    @Test func reduceMotionControlsTheNativePopoverAtShowAndWhileOpen() async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let motion = Mutex(true)
        let now = request.state.now
        let calendar = request.state.calendar
        request.context = DatePickerContext(
            now: { now }, calendar: { calendar }, increaseContrast: { false },
            reduceMotion: { motion.withLock { $0 } })
        let shown = PopoverShowCapture(presenter: request.presenter)
        defer { shown.stop() }

        request.open()
        try await waitFor("the native popover begins showing") { shown.popover != nil }
        let popover = try #require(shown.popover)
        #expect(shown.animatesAtShow == false)
        #expect(!popover.animates)

        motion.withLock { $0 = false }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(popover.isShown)
        #expect(popover.animates)

        motion.withLock { $0 = true }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(popover.isShown)
        #expect(!popover.animates)
    }

    @Test func settledPreviewReachesTheOpenPickersAnnouncementSinkOnce() async throws {
        _ = NSApplication.shared
        let window = PickerKeyWindow(
            contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let request = PickerRequest(in: window, x: 70)
        defer {
            request.presenter.dismantle()
            window.close()
        }
        let now = request.state.now
        let calendar = request.state.calendar
        request.state = DatePickerState(mode: .date, value: now, now: now, calendar: calendar)
        var announcements: [String] = []
        var context = DatePickerContext.fixed(now: now, calendar: calendar, reduceMotion: true)
        context.postAnnouncement = { announcements.append($0) }
        request.context = context
        let shown = PopoverShowCapture(presenter: request.presenter)
        defer { shown.stop() }
        request.open()
        try await waitFor("the native popover is shown") { shown.popover?.isShown == true }

        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
        let expected = DateEntryFormat.previewText(
            tomorrow, hasTime: false, timeZone: calendar.timeZone, calendar: calendar, now: now)
        request.presenter.type("today")
        request.presenter.type("tomorrow")
        #expect(announcements.isEmpty)
        try await waitFor("the settled preview reaches the injected announcement sink") { !announcements.isEmpty }
        #expect(announcements == [expected])
    }

    private func waitFor(_ message: Comment, _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: waitLimit(.seconds(2)))
        while !condition() && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), message)
    }

    @Test(arguments: [nil, "library-lens-range"] as [String?])
    func aFocusRequestThatDidNotTakeEffectRestoresThePreviousResponder(_ menuIdentifier: String?) throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let previous = NSButton(title: "Previous control", target: nil, action: nil)
        let other = NSButton(title: "Other control", target: nil, action: nil)
        let anchor = DatePickerAnchorView(frame: NSRect(x: 20, y: 100, width: 120, height: 28))
        let content = try #require(window.contentView)
        content.addSubview(previous)
        content.addSubview(other)
        content.addSubview(anchor)
        try #require(window.makeFirstResponder(other))
        try #require(window.firstResponder === other)

        DatePickerPresenter.restorePreviousResponder(
            previous, in: window, unlessFocused: anchor, menuIdentifier: menuIdentifier)

        #expect(window.firstResponder === previous)
    }
}

@MainActor private final class PopoverShowCapture: NSObject {
    private weak var presenter: DatePickerPresenter?
    private(set) var popover: NSPopover?
    private(set) var animatesAtShow: Bool?

    init(presenter: DatePickerPresenter) {
        self.presenter = presenter
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(willShow(_:)), name: NSPopover.willShowNotification, object: nil)
    }

    @objc private func willShow(_ notification: Notification) {
        guard popover == nil, let presenter, let native = notification.object as? NSPopover,
            native.delegate === presenter
        else { return }
        popover = native
        animatesAtShow = native.animates
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
    }
}

// Exercise the presenter's key-window gate without activating the test process.
private final class PickerKeyWindow: NSWindow {
    var holdsKey: () -> Bool = { true }
    override var isKeyWindow: Bool { holdsKey() }
}

@MainActor private final class PickerRequest {
    lazy var presenter = DatePickerPresenter(currentEvent: { [weak self] in self?.currentEvent })
    var currentEvent: NSEvent?
    let anchor: DatePickerAnchorView
    var isPresented = false
    var marksReads = 0
    var applyCount = 0
    var state: DatePickerState
    var context: DatePickerContext?
    var echoStateUpdates = false
    var stateWrites = 0
    var marks: Set<Date> = []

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
        update()
    }

    func update() {
        presenter.update(configuration, anchor: anchor)
    }

    var configuration: DatePickerAnchor {
        DatePickerAnchor(
            isPresented: Binding(
                get: { [unowned self] in isPresented }, set: { [unowned self] in isPresented = $0 }),
            state: Binding(
                get: { [unowned self] in state },
                set: { [unowned self] value in
                    state = value
                    stateWrites += 1
                    // Model the next SwiftUI anchor update, with a cap to bound a failing run.
                    if echoStateUpdates && stateWrites < 10 {
                        Task { @MainActor [weak self] in self?.update() }
                    }
                }),
            snapshot: state,
            pickerContext: context ?? .fixed(now: state.now, calendar: state.calendar, reduceMotion: true),
            marks: { [weak self] _ in
                self?.marksReads += 1
                return self?.marks ?? []
            }, focus: nil, apply: { [weak self] _ in self?.applyCount += 1 })
    }
}
