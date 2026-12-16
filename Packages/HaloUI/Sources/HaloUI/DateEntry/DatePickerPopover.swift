import AppKit
import Foundation
import HaloCore
import Observation
import SwiftUI

/// Where the picker reads the clock, the calendar and the two accessibility flags (add-date-picker D6). No picker
/// view reads them directly, so fixtures and tests pass `.fixed` and stay deterministic.
public struct DatePickerContext: Sendable {
    public var now: @Sendable () -> Date
    public var calendar: @Sendable () -> Calendar
    public var increaseContrast: @Sendable () -> Bool
    public var reduceMotion: @Sendable () -> Bool
    /// Posts a local accessibility announcement. Hosted tests can observe the same delivery path.
    public var postAnnouncement: @MainActor @Sendable (String) -> Void = {
        AccessibilityNotification.Announcement($0).post()
    }

    public init(
        now: @escaping @Sendable () -> Date, calendar: @escaping @Sendable () -> Calendar,
        increaseContrast: @escaping @Sendable () -> Bool, reduceMotion: @escaping @Sendable () -> Bool
    ) {
        self.now = now
        self.calendar = calendar
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
    }

    /// The Mac: the real clock, the user's calendar (first weekday, hour cycle, time zone) and the Accessibility
    /// display settings.
    public static let system = DatePickerContext(
        now: { Date() }, calendar: { .autoupdatingCurrent },
        increaseContrast: { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast },
        reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })

    /// A frozen clock and calendar, for fixtures and tests.
    public static func fixed(
        now: Date, calendar: Calendar, increaseContrast: Bool = false, reduceMotion: Bool = false
    ) -> DatePickerContext {
        DatePickerContext(
            now: { now }, calendar: { calendar }, increaseContrast: { increaseContrast },
            reduceMotion: { reduceMotion })
    }
}

// MARK: Entry points

extension View {
    /// Opens the date picker popover below this view while `isPresented` is true (add-date-picker D6), in `.date`
    /// or `.dateAndTime` mode. The caller owns `state` (`DateField` builds it on open). `onApply` receives the
    /// applied value; nil only from Remove Date on an optional field. `marks` gives the days with items in the shown
    /// grid; it is asked on open, after every month change and on every update of this view while open. Focus
    /// returns through `focus` after Apply and Cancel; a click outside cancels and leaves focus where the click put
    /// it.
    public func datePickerPopover(
        isPresented: Binding<Bool>, state: Binding<DatePickerState>, context: DatePickerContext = .system,
        marks: @escaping (DateInterval) -> Set<Date> = { _ in [] }, focus: FocusState<Bool>.Binding? = nil,
        control: DatePickerPopoverControl? = nil, restoreFocusAfterApply: Bool = true,
        onApply: @escaping (Date?) -> Void
    ) -> some View {
        background(
            DatePickerAnchorHost(
                anchor: DatePickerAnchor(
                    isPresented: isPresented, state: state, snapshot: state.wrappedValue, pickerContext: context,
                    marks: marks, focus: focus, control: control, restoreFocusAfterApply: restoreFocusAfterApply,
                    apply: { selection in
                        if case .date(let date) = selection.value { onApply(date) }
                    })))
    }

    /// The range form of `datePickerPopover` (`.range` mode): `onApply` receives a day-aligned interval with an
    /// exclusive end.
    public func dateRangePickerPopover(
        isPresented: Binding<Bool>, state: Binding<DatePickerState>, context: DatePickerContext = .system,
        marks: @escaping (DateInterval) -> Set<Date> = { _ in [] }, focus: FocusState<Bool>.Binding? = nil,
        onApply: @escaping (DateInterval) -> Void
    ) -> some View {
        dateRangePickerPopover(
            isPresented: isPresented, state: state, context: context, marks: marks, focus: focus,
            menuIdentifier: nil, onApply: { range, _ in onApply(range) })
    }

    /// A menu anchor identifies its focused accessibility element by identifier (K9).
    func dateRangePickerPopover(
        isPresented: Binding<Bool>, state: Binding<DatePickerState>, context: DatePickerContext,
        marks: @escaping (DateInterval) -> Set<Date>, focus: FocusState<Bool>.Binding?, menuIdentifier: String?,
        onApply: @escaping (DateInterval, DateRangePreset?) -> Void
    ) -> some View {
        background(
            DatePickerAnchorHost(
                anchor: DatePickerAnchor(
                    isPresented: isPresented, state: state, snapshot: state.wrappedValue, pickerContext: context,
                    marks: marks, focus: focus, menuIdentifier: menuIdentifier,
                    apply: { selection in
                        if case .range(let range) = selection.value { onApply(range, selection.rangePreset) }
                    })))
    }
}

// MARK: Anchor

/// Lets a window coordinate this picker with another native popover anchored in the same window.
@MainActor public final class DatePickerPopoverControl {
    fileprivate weak var presenter: DatePickerPresenter?

    public init() {}

    /// Closes immediately so another surface can open without overlapping this one.
    public func dismiss(restoreFocus: Bool) {
        presenter?.dismiss(restoreFocus: restoreFocus)
    }

    /// The release that already closed the picker should leave it closed.
    public func consumesAnchorClosingClick() -> Bool {
        presenter?.consumesAnchorClosingClick() == true
    }
}

@MainActor final class DatePickerAnchorPresentation {
    var isOwned = false
}

/// A measured but unused adaptive layout branch must leave the visible branch's open request intact.
private struct DatePickerAnchorHost: View {
    let anchor: DatePickerAnchor
    @State private var presentation = DatePickerAnchorPresentation()

    var body: some View {
        var mounted = anchor
        mounted.presentation = presentation
        return mounted.onDisappear {
            guard presentation.isOwned else { return }
            presentation.isOwned = false
            if anchor.isPresented { anchor.isPresented = false }
        }
    }
}

/// The view the popover points at: the modified view's frame, invisible to clicks.
struct DatePickerAnchor: NSViewRepresentable {
    @Binding var isPresented: Bool
    @Binding var state: DatePickerState
    /// The state's value, so SwiftUI updates the anchor on every change of it.
    let snapshot: DatePickerState
    let pickerContext: DatePickerContext
    let marks: (DateInterval) -> Set<Date>
    let focus: FocusState<Bool>.Binding?
    var menuIdentifier: String? = nil
    var control: DatePickerPopoverControl? = nil
    var restoreFocusAfterApply = true
    let apply: (DatePickerState.ApplySelection) -> Void
    var presentation: DatePickerAnchorPresentation? = nil

    func makeCoordinator() -> DatePickerPresenter { DatePickerPresenter() }

    func makeNSView(context: Context) -> DatePickerAnchorView {
        let view = DatePickerAnchorView()
        view.presenter = context.coordinator
        return view
    }

    func updateNSView(_ view: DatePickerAnchorView, context: Context) {
        context.coordinator.update(self, anchor: view)
    }

    static func dismantleNSView(_ view: DatePickerAnchorView, coordinator: DatePickerPresenter) {
        coordinator.dismantle()
    }
}

final class DatePickerAnchorView: NSView {
    weak var presenter: DatePickerPresenter?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        presenter?.anchorMoved()
    }
}

// MARK: Hosting

/// The popover's state as the hosted content edits it: a change reaches the content at once and is copied to the
/// caller's binding.
@MainActor @Observable final class DatePickerBox {
    var state: DatePickerState {
        didSet {
            if state != oldValue { changed?(state) }
        }
    }
    @ObservationIgnored var changed: (@MainActor (DatePickerState) -> Void)?

    init(state: DatePickerState) { self.state = state }
}

struct DatePickerPopoverRoot: View {
    @Bindable var box: DatePickerBox
    let type: @MainActor (String) -> Void
    let close: @MainActor (DatePickerClose) -> Void
    let monthChanged: @MainActor () -> Void
    let postAnnouncement: @MainActor (String) -> Void

    var body: some View {
        DatePickerContent(
            state: $box.state, type: type, close: close, monthChanged: monthChanged, postAnnouncement: postAnnouncement)
    }
}

/// Esc that nothing inside handled reaches `cancelOperation` here: it closes this picker only and is never passed
/// on to a parent popover (D6).
final class DatePickerHostingController: NSHostingController<DatePickerPopoverRoot> {
    var cancel: (@MainActor () -> Void)?

    override func cancelOperation(_ sender: Any?) {
        cancel?()
    }
}

// MARK: Presenter

/// Owns one `NSPopover` (add-date-picker D6, D7, K1, K9, K10): opens it below the anchor at its mode's fixed size
/// once the anchor's window is key, moves focus to the typed line, keeps the state live while open, routes every
/// close through `close(_:)` and returns focus after Apply and Cancel.
@MainActor final class DatePickerPresenter: NSObject, NSPopoverDelegate {
    private let currentEvent: @MainActor () -> NSEvent?
    private var config: DatePickerAnchor?
    private weak var anchor: DatePickerAnchorView?
    private var box: DatePickerBox?
    private var popover: NSPopover?
    private var pendingClose: DatePickerClose?
    private var restoreFocusOnClose = true
    /// The event that closed the popover and the one eligible to suppress its own anchor tap (D6).
    private var closingClick: NSEvent?
    private var anchorClosingClick: NSEvent?
    private weak var previousResponder: NSResponder?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var keyObserver: NSObjectProtocol?
    private weak var observedHost: NSWindow?
    private var openScheduled = false
    private var refreshScheduled = false

    /// The presenters with a popover shown, so opening one closes the others (D6 "One at a time").
    private static var shown: [ObjectIdentifier: WeakPresenter] = [:]

    private struct WeakPresenter {
        weak var presenter: DatePickerPresenter?
    }

    private var isShown: Bool { popover?.isShown ?? false }
    private var popoverWindow: NSWindow? { popover?.contentViewController?.view.window }

    init(currentEvent: @escaping @MainActor () -> NSEvent? = { NSApp.currentEvent }) {
        self.currentEvent = currentEvent
    }

    // MARK: Updates

    func update(_ config: DatePickerAnchor, anchor: DatePickerAnchorView) {
        if self.config?.control !== config.control, self.config?.control?.presenter === self {
            self.config?.control?.presenter = nil
        }
        self.config = config
        self.anchor = anchor
        config.control?.presenter = self
        if !config.isPresented || observedHost !== anchor.window { stopWaitingForKey() }
        // The snapshot triggered this update. The caller may have edited the binding since then.
        _ = synchronizedBox(for: config.state)
        if config.isPresented {
            if isShown {
                scheduleRefresh()
            } else if consumesClosingClick(on: anchor) {
                // The click that closed the popover must not also reopen it.
                Task { @MainActor [weak self] in self?.config?.isPresented = false }
            } else {
                scheduleOpen()
            }
        } else if isShown {
            closeSilently()
        }
    }

    private func synchronizedBox(for state: DatePickerState) -> DatePickerBox {
        if let box {
            if box.state != state { box.state = state }
            return box
        }
        let box = DatePickerBox(state: state)
        box.changed = { [weak self] state in self?.push(state) }
        self.box = box
        return box
    }

    /// A field editor can send its final binding update after its popover has started closing.
    private func retireDraft() {
        box?.changed = nil
        box = nil
    }

    /// A state the content changed, copied to the caller.
    private func push(_ state: DatePickerState) {
        guard let config, config.state != state else { return }
        config.state = state
    }

    func anchorMoved() {
        if anchor?.window == nil || observedHost !== anchor?.window { stopWaitingForKey() }
        if anchor?.window == nil {
            closeSilently()
        } else if config?.isPresented == true, !isShown {
            scheduleOpen()
        }
    }

    func dismantle() {
        let retiringPopover = popover
        retiringPopover?.delegate = nil
        retireDraft()
        popover = nil
        Self.shown[ObjectIdentifier(self)] = nil
        stopObserving()
        stopWaitingForKey()
        if config?.control?.presenter === self { config?.control?.presenter = nil }
        config = nil
        anchor = nil
        pendingClose = nil
        closingClick = nil
        anchorClosingClick = nil
        previousResponder = nil
        retiringPopover?.close()
    }

    // MARK: Opening

    private func scheduleOpen() {
        guard !openScheduled else { return }
        openScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.openScheduled = false
            self.open()
        }
    }

    private func open() {
        guard let config, config.isPresented, popover == nil, let anchor, let window = anchor.window
        else { return }
        // A child picker can hold the key window that this host needs in order to open its replacement.
        // Retire that child before waiting, but leave unrelated windows alone until this host is key.
        if !window.isKeyWindow { closeOtherPickers(around: window, sameHostOnly: true) }
        guard window.isKeyWindow else {
            waitForKey(window)
            return
        }
        stopWaitingForKey()
        closeOtherPickers(around: window, sameHostOnly: false)
        restoreFocusOnClose = true
        let box = synchronizedBox(for: config.state)
        refresh()

        previousResponder = window.firstResponder
        let currentPresenter = { [weak self] in self?.box === box ? self : nil }
        let controller = DatePickerHostingController(
            rootView: DatePickerPopoverRoot(
                box: box, type: { currentPresenter()?.type($0) }, close: { currentPresenter()?.close($0) },
                monthChanged: { currentPresenter()?.refresh() },
                postAnnouncement: config.pickerContext.postAnnouncement))
        controller.sizingOptions = []
        controller.cancel = { currentPresenter()?.close(.cancel) }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !box.state.reduceMotion
        popover.delegate = self
        popover.contentViewController = controller
        // The final size before it opens: every month, message and preview fits in it (D6 "Size").
        popover.contentSize = NSSize(
            width: DatePickerLayout.width, height: DatePickerLayout.contentHeight(for: box.state.mode))
        self.popover = popover
        config.presentation?.isOwned = true
        Self.shown[ObjectIdentifier(self)] = WeakPresenter(presenter: self)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        startObserving()
        focusTypedLine()
    }

    private func waitForKey(_ window: NSWindow) {
        guard observedHost !== window else { return }
        stopWaitingForKey()
        observedHost = window
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopWaitingForKey()
                self?.scheduleOpen()
            }
        }
    }

    private func stopWaitingForKey() {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        observedHost = nil
    }

    /// Closes every other picker popover, except the ones this anchor sits inside (D6, K10).
    private func closeOtherPickers(around window: NSWindow, sameHostOnly: Bool) {
        let others = Self.shown.values.compactMap(\.presenter).filter { $0 !== self }
        if sameHostOnly {
            for other in others where other.anchor?.window === window {
                other.closeSilently()
            }
            return
        }
        var parents: [DatePickerPresenter] = []
        var current: NSWindow? = window
        while let inner = current, let parent = others.first(where: { $0.popoverWindow === inner }) {
            parents.append(parent)
            current = parent.anchor?.window
        }
        for other in others where !parents.contains(where: { $0 === other }) {
            // The opening picker owns the next focus, even if the old picker already started its close.
            other.restoreFocusOnClose = false
            other.closeSilently()
        }
    }

    /// Makes the popover key and puts the caret at the end of the typed line (D6 "Focus in", K1), again on the
    /// next turn of the run loop in case SwiftUI moved focus while laying out.
    private func focusTypedLine() {
        // Set opening focus here, not with SwiftUI defaultFocus, which can reclaim it on Down Arrow.
        guard let window = popoverWindow else { return }
        window.makeKey()
        moveFocusToTypedLine(in: window)
        Task { @MainActor [weak self] in
            guard let self, self.isShown, let window = self.popoverWindow else { return }
            self.moveFocusToTypedLine(in: window)
        }
    }

    private func moveFocusToTypedLine(in window: NSWindow) {
        guard let box, let content = window.contentView else { return }
        let fields = Self.views(in: content).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        // The typed line is the topmost text field; the time field sits below the grid.
        guard
            let line = fields.max(by: {
                $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY
            })
        else { return }
        line.setAccessibilityLabel(box.state.typedAccessibilityLabel)
        line.setAccessibilityIdentifier(DatePickerIdentifier.typedLine)
        if (window.firstResponder as? NSTextView)?.delegate !== line {
            window.makeFirstResponder(line)
        }
        if let editor = window.firstResponder as? NSTextView {
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    private static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }

    // MARK: Live while open (D6)

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            if self.isShown { self.refresh(anchorUpdate: true) }
        }
    }

    func type(_ text: String) {
        // SwiftUI can echo the seeded text when AppKit attaches the field editor. That is not an edit.
        guard let config, let box, text != box.state.typedText else { return }
        var state = box.state
        // Relative time input needs the current instant even when the displayed day has not changed.
        state.refresh(now: config.pickerContext.now(), calendar: config.pickerContext.calendar())
        state.type(text)
        box.state = state
    }

    /// Writes the context's clock, calendar and accessibility flags into the state and asks for the shown grid's
    /// marks. Never changes the pending value, the shown month or the popover's size.
    private func refresh(anchorUpdate: Bool = false) {
        guard let config, let box else { return }
        var state = box.state
        let now = config.pickerContext.now()
        let calendar = Calendar.gregorian(matching: config.pickerContext.calendar())
        // Publishing a new clock sample on every anchor update would schedule another update. Only a
        // civil-day or calendar change can affect the displayed dates on this path.
        if !anchorUpdate || calendar != state.calendar || !calendar.isDate(now, inSameDayAs: state.now)
            || !state.localCalendar.isDate(now, inSameDayAs: state.now)
        {
            state.refresh(now: now, calendar: calendar)
        }
        state.increaseContrast = config.pickerContext.increaseContrast()
        state.reduceMotion = config.pickerContext.reduceMotion()
        state.setMarks(config.marks(state.marksInterval))
        if state != box.state { box.state = state }
        popover?.animates = !state.reduceMotion
    }

    private func startObserving() {
        stopObserving()
        let center = NotificationCenter.default
        let names: [(NotificationCenter, Notification.Name)] = [
            (center, .NSCalendarDayChanged), (center, .NSSystemTimeZoneDidChange), (center, .NSSystemClockDidChange),
            (center, NSLocale.currentLocaleDidChangeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
        ]
        observers = names.map { center, name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            return (center, token)
        }
    }

    private func stopObserving() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
    }

    // MARK: Closing (D6)

    /// Every close: Apply (only while the state has a value to apply), Cancel, or a click outside.
    private func close(_ reason: DatePickerClose, immediately: Bool = false) {
        guard pendingClose == nil, let popover, popover.isShown else { return }
        let selection = reason == .apply ? box?.state.applySelection : nil
        guard reason != .apply || selection != nil else { return }
        let apply = config?.apply
        if reason == .apply, config?.restoreFocusAfterApply == false { restoreFocusOnClose = false }
        pendingClose = reason
        // A new action during the native dismissal must be able to request a new presentation.
        if reason != .outside, config?.isPresented == true { config?.isPresented = false }
        if immediately { popover.animates = false }
        popover.close()
        if let selection { apply?(selection) }
    }

    /// Closes with no apply and no focus move: the caller cleared `isPresented`, another picker opened, or the
    /// anchor left its window.
    private func closeSilently() {
        close(.outside)
    }

    func dismiss(restoreFocus: Bool) {
        if !restoreFocus { restoreFocusOnClose = false }
        if pendingClose == nil {
            close(restoreFocus ? .cancel : .outside, immediately: true)
        }
        if config?.isPresented == true { config?.isPresented = false }
        stopWaitingForKey()
    }

    func consumesAnchorClosingClick() -> Bool {
        guard let anchor else { return false }
        return consumesClosingClick(on: anchor)
    }

    func popoverWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPopover, closing === popover else { return }
        retireDraft()
        guard pendingClose == nil, let event = currentEvent(),
            event.type == .leftMouseDown || event.type == .leftMouseUp
        else { return }
        closingClick = event
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPopover, closing === popover else { return }
        let reason = pendingClose ?? .outside
        let click = closingClick
        pendingClose = nil
        closingClick = nil
        stopObserving()
        popover = nil
        config?.presentation?.isOwned = false
        Self.shown[ObjectIdentifier(self)] = nil
        anchorClosingClick = nil
        if reason == .outside {
            if let click, let anchor, contains(click, anchor) { anchorClosingClick = click }
            if config?.isPresented == true { config?.isPresented = false }
        } else if config?.isPresented == true {
            scheduleOpen()
        } else if restoreFocusOnClose {
            returnFocus()
        }
    }

    /// A focus binding is a request, not proof that the anchor took focus. A menu cannot take it with Full
    /// Keyboard Access off, so skip the request in that case (K9).
    private func returnFocus() {
        guard let window = anchor?.window, let config else { return }
        window.makeKey()
        let previous = previousResponder
        let menuIdentifier = config.menuIdentifier
        if menuIdentifier != nil, !NSApp.isFullKeyboardAccessEnabled {
            Self.restorePreviousResponder(previous, in: window, unlessFocused: nil)
            return
        }
        config.focus?.wrappedValue = true
        Task { @MainActor [weak self] in
            guard let self, let anchor = self.anchor, anchor.window === window, window.isKeyWindow, !self.isShown
            else { return }
            Self.restorePreviousResponder(
                previous, in: window, unlessFocused: anchor, menuIdentifier: menuIdentifier)
        }
    }

    static func restorePreviousResponder(
        _ previous: NSResponder?, in window: NSWindow, unlessFocused anchor: DatePickerAnchorView?,
        menuIdentifier: String? = nil
    ) {
        guard let previous, previous === window || (previous as? NSView)?.window === window else { return }
        if let anchor, anchor.window === window,
            let focused = NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol,
            focused.accessibilityWindow() as? NSWindow === window
        {
            if let menuIdentifier {
                guard focused.accessibilityIdentifier() != menuIdentifier else { return }
            } else {
                // SwiftUI controls can share one AppKit responder. Match the actual AX element to the anchor's
                // screen rect rather than accepting that hosting view or requiring a caller-specific identifier.
                let frame = focused.accessibilityFrame()
                let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
                guard frame.isEmpty || !anchorFrame.contains(NSPoint(x: frame.midX, y: frame.midY)) else { return }
            }
        }
        window.makeFirstResponder(previous)
    }

    /// True for the release of the anchor click that closed the popover, whether AppKit closed on press or release.
    private func consumesClosingClick(on anchor: DatePickerAnchorView) -> Bool {
        defer { anchorClosingClick = nil }
        guard let click = anchorClosingClick, let up = currentEvent(), up.type == .leftMouseUp,
            up.timestamp >= click.timestamp, click.window === up.window,
            let number = click.cgEvent?.getIntegerValueField(.mouseEventNumber),
            up.cgEvent?.getIntegerValueField(.mouseEventNumber) == number
        else { return false }
        if click.type == .leftMouseUp, up.timestamp != click.timestamp { return false }
        return contains(up, anchor)
    }

    private func contains(_ event: NSEvent, _ anchor: DatePickerAnchorView) -> Bool {
        guard let window = anchor.window, event.window === window else { return false }
        return anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
    }
}
