import AppKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI

// An explicit key: Xcode 27 rejects a closure stored through `@Entry` (closures are not comparable).
private enum CalendarPopoverFitKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    /// Popover content that changed its natural height asks the presenter to measure it again (D12 Sizing).
    var calendarPopoverFit: (() -> Void)? {
        get { self[CalendarPopoverFitKey.self] }
        set { self[CalendarPopoverFitKey.self] = newValue }
    }
}

/// Presents Calendar details and overflow at their originating control.
@MainActor final class CalendarPopoverController: NSObject, NSPopoverDelegate {
    private let popover: NSPopover
    private var monitor: Any?
    private var onClose: (() -> Void)?
    private var afterClose: (() -> Void)?
    private var outsideClick: ((NSEvent) -> Bool)?
    private(set) var suppressesAnchorActivation = false
    private weak var shownAnchor: NSView?
    private var shownKind = AnchorKind.block
    private var maxHeight: CGFloat = 1
    private var fitPending = false
    /// True from the popover's show until anything closes it.
    var isOpen: Bool { onClose != nil }
    var isKey: Bool { popover.isShown && popover.contentViewController?.view.window?.isKeyWindow == true }

    /// The keys an event or dictation popover answers (D12 Keyboard).
    struct Keyboard {
        /// The system's Keyboard navigation setting: with it on, Tab visits every button, else the disclosures only.
        var navigation: () -> Bool
        /// An arrow at the root moves to the nearest event.
        var move: (CalendarGridDirection) -> Void = { _ in }
        /// D, W, M, Y and T close the popover and act; true when handled.
        var viewKey: (String) -> Bool = { _ in false }
        /// Closes and gives focus back to the grid.
        var close: () -> Void
    }

    private final class PopoverRoot<Content: View>: NSHostingView<Content>, CalendarFittingView {
        /// Event and dictation popovers start with focus on the root; a list popover's list takes it itself.
        var takesFocus = false
        override var acceptsFirstResponder: Bool { takesFocus || super.acceptsFirstResponder }
        override func becomeFirstResponder() -> Bool { takesFocus || super.becomeFirstResponder() }

        /// A hosting view has a fitting size only while it offers SwiftUI's ideal size to Auto Layout.
        func naturalHeight() -> CGFloat {
            layoutSubtreeIfNeeded()
            sizingOptions = [.minSize, .intrinsicContentSize]
            defer { sizingOptions = [] }
            return ceil(fittingSize.height)
        }
    }

    init(popover: NSPopover = NSPopover()) {
        self.popover = popover
        super.init()
    }

    isolated deinit { stopMonitoring() }

    func show(
        beside anchor: NSView, reduceMotion: Bool, placementKind: AnchorKind = .block, content: some View,
        keepOpeningDoubleClick: Bool = false, openingDoubleClick: (() -> Void)? = nil,
        outsideClick: ((NSEvent) -> Bool)? = nil, afterClose: (() -> Void)? = nil,
        handleKey: ((NSEvent) -> Bool)? = nil,
        keyboard: Keyboard? = nil,
        onClose: @escaping () -> Void
    )
        -> Bool
    {
        guard !popover.isShown, let window = anchor.window, !anchor.visibleRect.isEmpty else { return false }
        stopMonitoring()
        // Fixed per kind, so content never changes width (D12): the header's hidden-calendars list, else 320 pt.
        let width = placementKind == .header ? PopoverStyle.Width.hiddenCalendars : PopoverStyle.Width.event
        let placement = placement(for: anchor, in: window, width: width, kind: placementKind)
        maxHeight = max(1, placement.maxHeight)
        let body = content.frame(width: width).frame(maxHeight: maxHeight)
            .environment(\.calendarPopoverFit, { [weak self] in self?.fit() })
        let root = PopoverRoot(rootView: body)
        let height = ceil(root.fittingSize.height)
        root.sizingOptions = []
        root.takesFocus = keyboard != nil
        let host = NSViewController()
        host.view = root
        popover.behavior = .applicationDefined
        popover.animates = !reduceMotion
        popover.delegate = self
        popover.contentViewController = host
        popover.contentSize = NSSize(width: width, height: min(max(1, height), maxHeight))
        shownAnchor = anchor
        shownKind = placementKind
        self.onClose = onClose
        self.afterClose = afterClose
        self.outsideClick = outsideClick
        popover.show(
            relativeTo: placement.rect, of: anchor, preferredEdge: placement.edge.rectEdge(flipped: anchor.isFlipped))
        guard popover.isShown else {
            self.afterClose = nil
            finishClose()
            return false
        }
        if keyboard != nil, let child = host.view.window {
            child.makeKey()
            child.makeFirstResponder(host.view)
        } else if placementKind == .header, let child = host.view.window {
            // The hidden-calendars list opens key, so it draws the active popover material (not the inactive one,
            // which looked half faded over the grid, issue #201) and its rows, Escape and ⌘W reach it; its list
            // takes focus itself.
            child.makeKey()
        }
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if handleKey != nil || keyboard != nil { mask.insert(.keyDown) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self, weak window, weak host] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard let root = host?.view, let child = root.window, event.window === child else { return event }
                if handleKey?(event) == true { return nil }
                return keyboard.map { Self.handle(event, in: child, root: root, keyboard: $0) } == true ? nil : event
            }
            if suppressesAnchorActivation {
                stopMonitoring()
            } else if let window, event.window === window {
                let hitAnchor = outsideClick?(event) == true
                if keepOpeningDoubleClick, hitAnchor, event.clickCount == 2 {
                    openingDoubleClick?()
                    return nil
                }
                suppressesAnchorActivation = hitAnchor
                close(immediately: placementKind == .header || suppressesAnchorActivation)
            }
            return event
        }
        return true
    }

    private static func handle(_ event: NSEvent, in window: NSWindow, root: NSView, keyboard: Keyboard) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers == "w" {
            keyboard.close()
            return true
        }
        if event.keyCode == 48, modifiers.isSubset(of: .shift) {
            moveFocus(in: window, root: root, backward: modifiers == .shift, all: keyboard.navigation())
            return true
        }
        guard modifiers.isEmpty else { return false }
        if event.keyCode == 53 {
            keyboard.close()
            return true
        }
        let confirms = event.keyCode == 36 || event.keyCode == 76
        if let button = window.firstResponder as? NSButton, confirms || event.keyCode == 49 {
            button.performClick(nil)
            return true
        }
        // A focused control that leaves gives its focus to the window, which is the root's (D33).
        guard window.firstResponder === root || window.firstResponder === window else { return false }
        if event.keyCode == 49 {
            keyboard.close()
            return true
        }
        if confirms {
            // The hosting view does not forward plain Return to its native button subtree.
            if let primary = buttons(in: root).first(where: { $0.keyEquivalent == "\r" }) {
                primary.performClick(nil)
            } else {
                keyboard.close()
            }
            return true
        }
        if let direction = CalendarGridDirection(event) {
            keyboard.move(direction)
            return true
        }
        return event.charactersIgnoringModifiers.map(keyboard.viewKey) == true
    }

    /// Tab and Shift-Tab: the next button in visual order, staying inside the popover.
    private static func moveFocus(in window: NSWindow, root: NSView, backward: Bool, all: Bool) {
        let stops = buttons(in: root).filter { all || ($0 as? CalendarDetailButton)?.isDisclosure == true }
        guard !stops.isEmpty else {
            window.makeFirstResponder(root)
            return
        }
        let current = stops.firstIndex { $0 === window.firstResponder }
        let next = current.map { $0 + (backward ? -1 : 1) } ?? (backward ? -1 : 0)
        let stop = stops[(next + stops.count) % stops.count]
        window.makeFirstResponder(stop)
        stop.scrollToVisible(stop.bounds)
    }

    /// The enabled buttons in visual order: top to bottom, then leading to trailing on a row. A button in the scrolling
    /// rows is placed by its scroll view first, so one scrolled out of sight still comes before the pinned actions.
    static func buttons(in root: NSView) -> [NSButton] {
        struct Place {
            let button: NSButton
            let block: CGFloat
            let row: CGRect
        }
        func find(_ view: NSView) -> [NSButton] {
            guard !view.isHidden else { return [] }
            if let button = view as? NSButton { return button.isEnabled ? [button] : [] }
            return view.subviews.flatMap(find)
        }
        func top(_ rect: CGRect, in view: NSView) -> CGFloat { view.isFlipped ? rect.midY : -rect.midY }
        let places = find(root).map { button -> Place in
            let document = button.enclosingScrollView.flatMap { $0.isDescendant(of: root) ? $0.documentView : nil }
            let container = document ?? root
            let frame = button.convert(button.bounds, to: container)
            let outer = document?.enclosingScrollView.map { $0.convert($0.bounds, to: root) } ?? frame
            return Place(
                button: button, block: top(outer, in: root),
                row: CGRect(x: frame.minX, y: top(frame, in: container), width: frame.width, height: frame.height))
        }
        var rows: [[Place]] = []
        for place in places.sorted(by: { ($0.block, $0.row.minY) < ($1.block, $1.row.minY) }) {
            if let last = rows.last?.last, abs(last.block - place.block) < place.row.height / 2,
                abs(last.row.minY - place.row.minY) < place.row.height / 2
            {
                rows[rows.count - 1].append(place)
            } else {
                rows.append([place])
            }
        }
        return rows.flatMap { $0.sorted { $0.row.minX < $1.row.minX }.map(\.button) }
    }

    /// Measures the content once after it changed and shows the popover again on the same anchor, so the arrow stays
    /// on it (D12 Sizing). SwiftUI never resizes the popover on its own.
    private func fit() {
        guard !fitPending else { return }
        fitPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            fitPending = false
            guard popover.isShown, let host = popover.contentViewController?.view as? any CalendarFittingView else {
                return
            }
            let height = min(max(1, host.naturalHeight()), maxHeight)
            guard abs(height - popover.contentSize.height) >= 1 else { return }
            popover.contentSize.height = height
            if let shownAnchor { reposition(beside: shownAnchor, kind: shownKind) }
        }
    }

    func close(immediately: Bool = false) {
        if immediately { popover.animates = false }
        notifyClosed()
        popover.close()
    }

    func reposition(beside anchor: NSView, kind: AnchorKind = .block) {
        guard popover.isShown, let window = anchor.window, !anchor.visibleRect.isEmpty else { return }
        shownAnchor = anchor
        shownKind = kind
        let placement = placement(for: anchor, in: window, width: popover.contentSize.width, kind: kind)
        popover.show(
            relativeTo: placement.rect, of: anchor, preferredEdge: placement.edge.rectEdge(flipped: anchor.isFlipped))
    }

    enum AnchorKind { case block, gridItem, header }

    private func placement(for anchor: NSView, in window: NSWindow, width: CGFloat, kind: AnchorKind)
        -> PopoverPlacement
    {
        let target: PopoverAnchor =
            switch kind {
            case .block: .block(segments: [anchor.bounds], clicked: 0)
            case .gridItem: .gridItem(anchor.bounds)
            case .header: .header(anchor.bounds)
            }
        return PopoverPlacement(
            anchor: target,
            visibleRect: anchor.visibleRect,
            leadingInset: 0, topInset: 0, isFlipped: anchor.isFlipped,
            viewOnScreen: window.convertToScreen(anchor.convert(anchor.bounds, to: nil)),
            screens: NSScreen.screens.map(\.visibleFrame), popoverWidth: width)
    }

    func popoverDidClose(_ notification: Notification) { finishClose() }

    func popoverShouldDetach(_ popover: NSPopover) -> Bool { false }

    private func finishClose() {
        if !suppressesAnchorActivation { stopMonitoring() }
        outsideClick = nil
        popover.contentViewController = nil
        notifyClosed()
        let restore = afterClose
        afterClose = nil
        restore?()
    }

    // SwiftUI may deliver the tap after AppKit has moved on to a window event.
    // Keep the suppression tied to this press until the next press.
    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        suppressesAnchorActivation = false
    }

    private func notifyClosed() {
        let callback = onClose
        onClose = nil
        callback?()
    }
}

/// A popover root whose content can be measured at its own height.
@MainActor private protocol CalendarFittingView: NSView {
    func naturalHeight() -> CGFloat
}

/// Serializes Calendar popovers without waiting for a SwiftUI update to dismiss them.
@MainActor final class CalendarPopoverCoordinator {
    /// The section's ways into the editor (add-calendar-editing 1.12, 2.2); unset, nothing offers them.
    var canAddEvents: () -> Bool = { false }
    var newEvent: () -> Void = {}
    var newAllDayEvent: (Date) -> Void = { _ in }
    var editEvent: (OccurrenceKey) -> Void = { _ in }
    var cancelNudge: () -> Bool = { false }
    /// VoiceOver's move actions: minutes and days.
    var moveEvent: (OccurrenceKey, Int, Int) -> Void = { _, _, _ in }

    private let presenter: CalendarPopoverController
    private let datePicker: (any CalendarDatePickerProvider)?
    private let router: (any CalendarLinkRouter)?
    private let dictationText: CalendarDictationTextReader?
    private weak var eventAnchor: NSView?
    private weak var eventPositioning: NSView?
    private var weekAnchors: [OccurrenceKey: CalendarAnchor] = [:]
    private var weekAllDayAnchors: [OccurrenceKey: [Date: CalendarAnchor]] = [:]
    weak var weekGrid: DayStripScrollView?
    weak var dayGrid: DayStripScrollView?
    weak var dayLedgerRoot: NSView?
    private weak var dictationAnchor: NSView?
    private var dictationPositioning: NSView?
    private var singletonDictationID: String?
    private var singletonDictationPeriod: CalendarPeriod?
    private var singletonDictationAnchor: CalendarAnchor?
    private var dictationAnchors: [String: CalendarAnchor] = [:]
    private var dictationCluster: CalendarDictationCluster?
    private let keyboardNavigation: () -> Bool
    private var eventSpan: DateInterval?
    private var eventKey: OccurrenceKey?
    private var dismissedEvent: CalendarObjectKey?
    private var overflowShown = false
    private var hiddenListShown = false
    private weak var dismissedHiddenAnchor: NSView?
    private var restoreHiddenFocus = false
    var goToWeekEvent: ((CalendarOccurrence) -> Void)?
    var currentTime: () -> Date = { .now }
    /// Settings › Calendar › Time zone support, read when an event popover opens.
    var showsEventZone: () -> Bool = { false }
    /// What VoiceOver hears while an event popover is open: time crossing a boundary (D33), a change elsewhere (D14)
    /// and the event an arrow moved to (D12). Tests record it.
    var announce: @MainActor (String, NSAccessibilityPriorityLevel) -> Void = CalendarPopoverCoordinator.post
    /// The nearest event to the open popover's object in an arrow's direction, scrolled into view (D12); the mounted
    /// grid supplies it.
    var neighbor: ((CalendarObjectKey, CalendarGridDirection) -> OccurrenceKey?)?
    /// Scrolls the hours to an event or a dictation mark; the mounted grid supplies it.
    var reveal: ((CalendarGridFocus) -> Void)?
    /// D, W, M, Y and T typed at a popover's root (D12).
    var viewKey: ((String) -> Bool)?
    /// A visible Month pill's anchor.
    var monthAnchor: ((OccurrenceKey) -> NSView?)?
    /// Gives a Month pill keyboard focus when the popover that closed had moved to it.
    var focusMonthPill: ((OccurrenceKey) -> Void)?
    /// Opens the "+N more" list of the visible block or label that hides an event first (D16, D20).
    private(set) var overflowOpeners: [OccurrenceKey: @MainActor () -> Void] = [:]
    var isKey: Bool { presenter.isKey }
    #if DEBUG
        /// Snapshot fixtures (task 14.3) choose a row in the open overflow as a click does: with no accessibility client
        /// SwiftUI exposes no element a hook can press.
        private(set) var fixtureOverflowChoose: ((OccurrenceKey) -> Void)?
    #endif
    private final class PositioningView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    init(
        datePicker: (any CalendarDatePickerProvider)? = nil, router: (any CalendarLinkRouter)? = nil,
        keyboardNavigation: @escaping () -> Bool = { NSApp.isFullKeyboardAccessEnabled },
        popover: NSPopover = NSPopover(), dictationText: CalendarDictationTextReader? = nil
    ) {
        self.keyboardNavigation = keyboardNavigation
        self.datePicker = datePicker
        self.router = router
        self.dictationText = dictationText
        presenter = CalendarPopoverController(popover: popover)
    }

    static func post(_ text: String, _ priority: NSAccessibilityPriorityLevel) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    /// Each visible "+N more" registers the action its click runs under every event it hides.
    func registerOverflow(hiding keys: [OccurrenceKey], open: @escaping @MainActor () -> Void) {
        for key in keys { overflowOpeners[key] = open }
    }

    func blockActions(for key: OccurrenceKey, in model: CalendarModel) -> [CalendarEventActions.Item] {
        guard let router, model.service.access == .fullAccess else { return [] }
        return CalendarEventActions.items(for: model.occurrences[key], now: currentTime(), router: router)
    }

    func performBlockAction(_ command: CalendarEventActions.Command, for key: OccurrenceKey, in model: CalendarModel) {
        guard let router, let item = blockActions(for: key, in: model).first(where: { $0.command == command })
        else { return }
        Task { await router.perform(item.action) }
    }

    var routesDictationActions: Bool { router != nil }

    func dictationActions(for id: String, in model: CalendarModel) -> [CalendarEventActions.Item] {
        guard let router else { return [] }
        if let rows = dictationCluster, rows.anchorID == id {
            let item = rows.items.first { $0.id == rows.selectedID }
            return CalendarEventActions.items(forDictation: item, router: router)
        }
        return CalendarEventActions.items(forDictation: dictation(id, in: model), router: router)
    }

    func performDictationAction(_ command: CalendarEventActions.Command, id: String, in model: CalendarModel) {
        guard let router, let item = dictationActions(for: id, in: model).first(where: { $0.command == command })
        else { return }
        Task { await router.perform(item.action) }
    }

    private func dictation(_ id: String, in model: CalendarModel) -> CalendarHaloItem? {
        model.haloItems.first { $0.kind == .dictation && $0.id == id }
    }

    func registerDictationAnchor(_ anchor: CalendarAnchor, for id: String) {
        dictationAnchors[id] = anchor
    }

    func unregisterDictationAnchor(_ anchor: CalendarAnchor, for id: String, in model: CalendarModel) {
        if dictationAnchors[id] === anchor { dictationAnchors[id] = nil }
        if singletonDictationID == id, singletonDictationAnchor === anchor {
            if singletonDictationPeriod == model.period,
                model.openPopover == .halo(.dictation, id), dictation(id, in: model) == nil,
                dictationPositioning?.window != nil
            {
                return
            }
            presenter.close(immediately: true)
            return
        }
        dismissDictation(at: anchor.view)
    }

    func canShowDictation(_ id: String, in model: CalendarModel) -> Bool {
        guard dictationAnchors[id]?.view?.window != nil else { return false }
        return dictation(id, in: model) != nil
    }

    func toggleDictation(_ id: String, in model: CalendarModel, calendar: Calendar) {
        if model.openPopover == .halo(.dictation, id) {
            presenter.close(immediately: true)
        } else if let item = dictation(id, in: model), let view = dictationAnchors[id]?.view {
            if view.bounds.intersection(view.visibleRect).isEmpty { reveal?(.dictation(id)) }
            openDictation(item, in: model, calendar: calendar, at: view)
        }
    }

    func openWeekEvent(_ event: CalendarOccurrence, in model: CalendarModel, calendar: Calendar, at anchor: NSView) {
        guard model.period.view == .week else { return }
        openGridEvent(event, in: model, calendar: calendar, at: anchor)
    }

    func registerWeekAnchor(_ anchor: CalendarAnchor, for key: OccurrenceKey) {
        weekAnchors[key] = anchor
    }

    func unregisterWeekAnchor(_ anchor: CalendarAnchor, for key: OccurrenceKey) {
        if weekAnchors[key] === anchor { weekAnchors[key] = nil }
    }

    func registerWeekAllDayAnchor(_ anchor: CalendarAnchor, for key: OccurrenceKey, on day: Date) {
        weekAllDayAnchors[key, default: [:]][day] = anchor
    }

    func unregisterWeekAllDayAnchor(_ anchor: CalendarAnchor, for key: OccurrenceKey, on day: Date) {
        guard weekAllDayAnchors[key]?[day] === anchor else { return }
        weekAllDayAnchors[key]?[day] = nil
        if weekAllDayAnchors[key]?.isEmpty == true { weekAllDayAnchors[key] = nil }
    }

    func canOpenSelectedWeekEvent(in model: CalendarModel) -> Bool {
        model.openPopover == nil && selectedWeekAnchor(in: model, visible: false) != nil
    }

    func canFocusDayLedger(in model: CalendarModel) -> Bool {
        guard model.dayLedgerEvent != nil, let window = dayGrid?.window else { return false }
        return dayLedgerRoot?.window === window
    }

    @discardableResult
    func focusDayLedger(in model: CalendarModel) -> Bool {
        guard canFocusDayLedger(in: model), let root = dayLedgerRoot else { return false }
        return root.window?.makeFirstResponder(root) == true
    }

    func returnFocusToDayGrid() {
        guard let grid = dayGrid else { return }
        grid.window?.makeFirstResponder(grid)
    }

    private func selectedWeekAnchor(in model: CalendarModel, visible: Bool = true) -> (CalendarOccurrence, NSView)? {
        guard model.period.view == .week, model.service.access == .fullAccess,
            case .event(let key) = model.selection,
            let event = model.occurrences[key], let anchor = weekAnchor(for: event, visible: visible)
        else { return nil }
        return (event, anchor)
    }

    /// The block's anchor, or the first visible day of an all-day bar; with `visible` false, also a block scrolled out
    /// of the hours.
    private func weekAnchor(for event: CalendarOccurrence, visible: Bool = true) -> NSView? {
        let key = event.key
        let candidates =
            event.isAllDay
            ? weekAllDayAnchors[key]?.sorted { $0.key < $1.key }.map(\.value) ?? []
            : [weekAnchors[key]].compactMap { $0 }
        return candidates.compactMap(\.view).first {
            $0.window != nil && (!visible || !$0.bounds.intersection($0.visibleRect).isEmpty)
        }
    }

    private var grid: DayStripScrollView? { weekGrid ?? dayGrid }

    /// Closes the open event or dictation popover and gives the grid focus (D32). The slot cursor takes the place of
    /// an event that was deleted while its popover was open.
    private func closeToGrid(in model: CalendarModel?) {
        // The content also calls this after another cause closed the popover, whose click already chose the focus.
        guard presenter.isOpen else { return }
        let deleted = model?.deletedWeekEvent.flatMap { model?.lastPresentedWeekEvent(for: $0, in: .current) }
        presenter.close(immediately: true)
        if let deleted {
            model?.selection = nil
            model?.slotCursor = deleted.start
        }
        guard let grid, let window = grid.window else { return }
        window.makeKey()
        window.makeFirstResponder(grid)
    }

    /// The keys of an event or dictation popover over the Day or Week grid or a Month pill (D12).
    private func keyboard(
        in model: CalendarModel, calendar: Calendar, close: @escaping () -> Void
    ) -> CalendarPopoverController.Keyboard {
        CalendarPopoverController.Keyboard(
            navigation: keyboardNavigation,
            move: { [weak self, weak model] direction in
                guard let self, let model else { return }
                movePopover(direction, in: model, calendar: calendar)
            }, viewKey: { [weak self] in self?.viewKey?($0) == true }, close: close)
    }

    /// An arrow at the root (D12): the same popover moves to the nearest event and shows it; nothing at the edge of
    /// the visible period. From a dictation the event's own popover opens.
    private func movePopover(_ direction: CalendarGridDirection, in model: CalendarModel, calendar: Calendar) {
        guard model.service.access == .fullAccess, model.period.view != .day, let current = model.openPopover,
            let key = neighbor?(current, direction), let event = model.occurrences[key]
        else { return }
        let projected = CalendarWeekGrid.project(event, to: calendar.timeZone)
        let anchor = model.period.view == .month ? monthAnchor?(key) : weekAnchor(for: event)
        guard let anchor else { return }
        model.selection = .event(key)
        if case .event = current {
            model.moveEventPopover(to: key)
            followWeekEvent(projected, in: model, calendar: calendar, at: anchor)
        } else {
            openGridEvent(event, in: model, calendar: calendar, at: anchor)
        }
        let time = event.isAllDay ? "All day" : CalendarTimeText.time(projected.start, calendar: calendar)
        announce("\(event.title.isEmpty ? "New Event" : event.title), \(time)", .medium)
    }

    @discardableResult
    func openSelectedWeekEvent(in model: CalendarModel, calendar: Calendar, beforeOpen: () -> Void = {}) -> Bool {
        guard model.openPopover == nil, canOpenSelectedWeekEvent(in: model) else { return false }
        // The selection may have been scrolled away since: bring it back rather than do nothing.
        if selectedWeekAnchor(in: model) == nil, case .event(let key)? = model.selection { reveal?(.event(key)) }
        guard let (event, anchor) = selectedWeekAnchor(in: model) else { return false }
        beforeOpen()
        openWeekEvent(event, in: model, calendar: calendar, at: anchor)
        return model.openPopover == .event(event.key)
    }

    func openMonthEvent(
        _ event: CalendarOccurrence, in model: CalendarModel, calendar: Calendar, at anchor: NSView,
        restoreFocus: @escaping () -> Void
    ) {
        guard model.period.view == .month else { return }
        openGridEvent(event, in: model, calendar: calendar, at: anchor, restoreFocus: restoreFocus)
    }

    private func openGridEvent(
        _ event: CalendarOccurrence, in model: CalendarModel, calendar: Calendar, at anchor: NSView,
        restoreFocus: (() -> Void)? = nil
    ) {
        let target = CalendarObjectKey.event(event.key)
        let period = model.period
        let visible = anchor.bounds.intersection(anchor.visibleRect)
        guard model.service.access == .fullAccess, model.openPopover != target,
            model.occurrences[event.key] != nil,
            let root = anchor.window?.contentView, !visible.isEmpty
        else { return }
        datePicker?.closeGoToDate(restoreFocus: false)
        presenter.close(immediately: true)
        // The grid drops its block when access is revoked. Keep the popover attached to the window, not that block.
        let positioning = PositioningView(frame: anchor.convert(visible, to: root))
        root.addSubview(positioning)
        // The read of notes, invitees and alerts this starts runs only after this turn, when the popover shows (L7);
        // until then their rows hold skeleton lines, so the popover opens at the height it knows.
        model.beginWeekPopover(for: event.key, router: router)
        let close: () -> Void =
            period.view == .month
            ? { [weak self] in self?.presenter.close(immediately: true) }
            : { [weak self, weak model] in self?.closeToGrid(in: model) }
        let content = CalendarEventPopoverView(
            model: model, source: .week(event.key), calendar: calendar, router: router, goThere: goToWeekEvent,
            currentTime: currentTime, announce: announce, showsEventZone: showsEventZone(),
            width: PopoverStyle.Width.event, close: close)
        // The swallowed second click of a double-click opens the editor in the details' place (2.2).
        var editOnDoubleClick: (() -> Void)?
        if canAddEvents(), event.readOnlyReason == nil {
            editOnDoubleClick = { [weak self] in
                self?.dismissEventImmediately()
                self?.editEvent(event.key)
            }
        }
        if presenter.show(
            beside: positioning, reduceMotion: model.reduceMotion, content: content,
            keepOpeningDoubleClick: period.view == .month || event.isAllDay, openingDoubleClick: editOnDoubleClick,
            outsideClick: { [weak self] event in
                guard event.type == .leftMouseDown, let anchor = self?.eventAnchor else { return false }
                return anchor.bounds.intersection(anchor.visibleRect).contains(
                    anchor.convert(event.locationInWindow, from: nil))
            },
            afterClose: restoreFocus.map { restore in
                { [weak self, weak anchor, weak model] in
                    guard let window = anchor?.window, let model, model.period == period,
                        case .event(let selected)? = model.selection
                    else { return }
                    window.makeKey()
                    if selected == event.key { restore() } else { self?.focusMonthPill?(selected) }
                }
            },
            keyboard: keyboard(in: model, calendar: calendar, close: close),
            onClose: { [weak self, weak model] in
                positioning.removeFromSuperview()
                self?.eventAnchor = nil
                self?.eventPositioning = nil
                self?.eventSpan = nil
                self?.eventKey = nil
                if let model, let current = model.weekPopoverKey(openedAt: event.key) {
                    self?.dismissedEvent = .event(current)
                    model.openPopover = nil
                }
            })
        {
            eventAnchor = anchor
            eventPositioning = positioning
            eventSpan = span(of: event)
            eventKey = event.key
        } else {
            positioning.removeFromSuperview()
            if model.openPopover == target { model.openPopover = nil }
        }
    }

    func dismissedByClick(on target: CalendarObjectKey) -> Bool {
        dismissedEvent == target && presenter.suppressesAnchorActivation
    }

    func followWeekEvent(_ event: CalendarOccurrence, in model: CalendarModel, calendar: Calendar, at anchor: NSView) {
        let span = span(of: event)
        let visible = anchor.bounds.intersection(anchor.visibleRect)
        guard let positioning = eventPositioning, let root = positioning.superview,
            let window = anchor.window, window === root.window, !visible.isEmpty,
            model.weekPopoverMove(for: event.key, in: calendar) == nil,
            let current = model.weekPopoverEvent(for: event.key, in: calendar),
            self.span(of: current) == span
        else { return }
        // A resize or an expanded all-day strip can move the block without changing the occurrence.
        let frame = anchor.convert(visible, to: root)
        let eventMoved = eventKey != event.key || eventSpan != span
        eventAnchor = anchor
        eventSpan = span
        eventKey = event.key
        if positioning.frame != frame {
            positioning.frame = frame
            presenter.reposition(beside: positioning)
        }
        if eventMoved { model.weekPopoverNavigation = nil }
    }

    func followWeekViewport(in clip: NSClipView, model: CalendarModel, calendar: Calendar) {
        if let id = singletonDictationID, let anchor = dictationAnchor, anchor.isDescendant(of: clip) {
            followDictation(id, in: model, at: anchor, clip: clip)
            return
        }
        guard model.period.view == .week, model.service.access == .fullAccess,
            case .event(let key) = model.openPopover, eventKey == key,
            model.weekPopoverMove(for: key, in: calendar) == nil,
            let current = model.weekPopoverEvent(for: key, in: calendar), span(of: current) == eventSpan,
            let anchor = eventAnchor, anchor.isDescendant(of: clip),
            let positioning = eventPositioning, let root = positioning.superview, let window = root.window
        else { return }
        let viewport = clip.convert(clip.visibleRect, to: root)
        guard viewport.width > TimeGutterView.width, !viewport.isEmpty else { return }
        let placement = PopoverPlacement(
            anchor: .block(segments: [anchor.convert(anchor.bounds, to: root)], clicked: 0),
            visibleRect: viewport, leadingInset: TimeGutterView.width, topInset: 0, isFlipped: root.isFlipped,
            viewOnScreen: window.convertToScreen(root.convert(root.bounds, to: nil)),
            screens: NSScreen.screens.map(\.visibleFrame), popoverWidth: positioning.bounds.width)
        guard positioning.frame != placement.rect else { return }
        positioning.frame = placement.rect
        presenter.reposition(beside: positioning)
    }

    private func span(of event: CalendarOccurrence) -> DateInterval {
        DateInterval(start: event.start, end: max(event.start, event.end))
    }

    func toggleGoToDate(
        below anchor: NSView, day: Date, trigger: NSEvent?, onClose: @escaping (CalendarGoToDateResult) -> Void
    ) {
        presenter.close(immediately: true)
        datePicker?.toggleGoToDate(below: anchor, day: day, trigger: trigger, onClose: onClose)
    }

    func toggleHiddenList(below anchor: NSView, in section: CalendarSection, restoreFocus: @escaping () -> Void) {
        if hiddenListShown {
            dismissHiddenList(restoreFocus: true)
            return
        }
        guard !(dismissedHiddenAnchor === anchor && presenter.suppressesAnchorActivation),
            let rows = section.hiddenRowsToShow, anchor.window != nil, !anchor.visibleRect.isEmpty
        else { return }
        datePicker?.closeGoToDate(restoreFocus: false)
        presenter.close(immediately: true)
        section.hiddenListRows = rows
        hiddenListShown = presenter.show(
            beside: anchor, reduceMotion: section.model.reduceMotion, placementKind: .header,
            content: CalendarHiddenList(section: section),
            outsideClick: { [weak self, weak anchor] event in
                guard event.type == .leftMouseDown, let anchor,
                    anchor.visibleRect.contains(anchor.convert(event.locationInWindow, from: nil))
                else { return false }
                self?.dismissedHiddenAnchor = anchor
                self?.restoreHiddenFocus = true
                return true
            },
            afterClose: { [weak self, weak window = anchor.window] in
                guard let self, restoreHiddenFocus else { return }
                restoreHiddenFocus = false
                window?.makeKey()
                restoreFocus()
            },
            handleKey: { [weak self] event in
                let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
                let key = event.charactersIgnoringModifiers
                guard (flags.isEmpty && key == "\u{1b}") || (flags == .command && key == "w") else { return false }
                self?.dismissHiddenList(restoreFocus: true)
                return true
            },
            onClose: { [weak self, weak section] in
                self?.hiddenListShown = false
                section?.hiddenListRows = nil
            })
        if !hiddenListShown { section.hiddenListRows = nil }
    }

    func dismissHiddenList(restoreFocus: Bool = false) {
        guard hiddenListShown else { return }
        restoreHiddenFocus = restoreFocus
        presenter.close(immediately: true)
    }

    func openDictation(_ item: CalendarHaloItem, in model: CalendarModel, calendar: Calendar, at anchor: NSView) {
        let target = CalendarObjectKey.halo(.dictation, item.id)
        guard model.openPopover != target else { return }
        let cluster = CalendarDictationCluster.items(at: item.id, in: model, calendar: calendar)
        guard !cluster.isEmpty else { return }
        if cluster.count > 1 {
            openDictationCluster(item.id, in: model, calendar: calendar, at: anchor)
            return
        }
        let visible = anchor.bounds.intersection(anchor.visibleRect)
        guard let root = anchor.window?.contentView, !visible.isEmpty else { return }
        datePicker?.closeGoToDate(restoreFocus: false)
        presenter.close(immediately: true)
        let period = model.period
        let positioning = PositioningView(frame: anchor.convert(visible, to: root))
        root.addSubview(positioning)
        let content = CalendarDictationDetails(
            model: model, id: item.id, calendar: calendar, router: router, readText: dictationText
        ) { [weak self, weak model] in
            guard let self, dictationPositioning === positioning else { return }
            closeToGrid(in: model)
        }
        if presenter.show(
            beside: positioning, reduceMotion: model.reduceMotion, placementKind: .gridItem, content: content,
            keyboard: keyboard(in: model, calendar: calendar) { [weak self, weak model] in
                self?.closeToGrid(in: model)
            },
            onClose: { [weak self, weak model] in
                positioning.removeFromSuperview()
                guard let self, dictationPositioning === positioning else { return }
                dictationPositioning = nil
                singletonDictationID = nil
                singletonDictationPeriod = nil
                singletonDictationAnchor = nil
                dictationAnchor = nil
                if model?.openPopover == target { model?.openPopover = nil }
            })
        {
            dictationAnchor = anchor
            dictationPositioning = positioning
            singletonDictationID = item.id
            singletonDictationPeriod = period
            singletonDictationAnchor = dictationAnchors[item.id].flatMap { $0.view === anchor ? $0 : nil }
            model.openPopover = target
        } else {
            positioning.removeFromSuperview()
        }
    }

    func followDictation(_ id: String, in model: CalendarModel, at anchor: NSView, clip: NSClipView? = nil) {
        guard singletonDictationID == id, singletonDictationPeriod == model.period,
            model.openPopover == .halo(.dictation, id), dictation(id, in: model) != nil,
            let positioning = dictationPositioning, let root = positioning.superview,
            let window = root.window, anchor.window === window
        else { return }
        let frame: CGRect
        if let clip = clip ?? anchor.enclosingScrollView?.contentView {
            let viewport = clip.convert(clip.visibleRect, to: root)
            guard viewport.width > TimeGutterView.width, !viewport.isEmpty else { return }
            frame =
                PopoverPlacement(
                    anchor: .gridItem(anchor.convert(anchor.bounds, to: root)), visibleRect: viewport,
                    leadingInset: TimeGutterView.width, topInset: 0, isFlipped: root.isFlipped,
                    viewOnScreen: window.convertToScreen(root.convert(root.bounds, to: nil)),
                    screens: NSScreen.screens.map(\.visibleFrame), popoverWidth: 320
                ).rect
        } else {
            let visible = anchor.bounds.intersection(anchor.visibleRect)
            guard !visible.isEmpty else { return }
            frame = anchor.convert(visible, to: root)
        }
        dictationAnchor = anchor
        if let registered = dictationAnchors[id], registered.view === anchor { singletonDictationAnchor = registered }
        if positioning.frame != frame {
            positioning.frame = frame
            presenter.reposition(beside: positioning, kind: .gridItem)
        }
    }

    private func openDictationCluster(_ first: String, in model: CalendarModel, calendar: Calendar, at anchor: NSView) {
        guard let router else { return }
        let target = CalendarObjectKey.halo(.dictation, first)
        datePicker?.closeGoToDate(restoreFocus: false)
        presenter.close(immediately: true)
        let period = model.period
        let rows = CalendarDictationCluster(anchorID: first, model: model, calendar: calendar, router: router)
        let close: () -> Void = { [weak self, weak model] in self?.closeToGrid(in: model) }
        let open: (String) -> Void = { [weak self] id in
            Task { @MainActor [weak self] in
                guard let self, dictationCluster === rows, model.period == period, model.openPopover == target
                else { return }
                if await rows.open(id), dictationCluster === rows { close() }
            }
        }
        let content = CalendarDictationClusterView(rows: rows, open: open)
        if presenter.show(
            beside: anchor, reduceMotion: model.reduceMotion, placementKind: .gridItem, content: content,
            handleKey: { [keyboardNavigation] event in
                rows.handle(event, keyboardNavigation: keyboardNavigation(), open: open)
            },
            keyboard: CalendarPopoverController.Keyboard(navigation: keyboardNavigation, close: close),
            onClose: { [weak self, weak model] in
                self?.dictationCluster = nil
                self?.dictationAnchor = nil
                if model?.openPopover == target { model?.openPopover = nil }
            })
        {
            dictationCluster = rows
            dictationAnchor = anchor
            model.openPopover = target
        }
    }

    func dismissDictation(at anchor: NSView?) {
        guard let anchor, dictationAnchor === anchor || singletonDictationAnchor?.view === anchor else { return }
        presenter.close(immediately: true)
    }

    func openMonthOverflow(day: Date, keys: [OccurrenceKey], section: CalendarSection, at anchor: NSView) {
        guard section.model.period.view == .month else { return }
        openOverflow(day: day, keys: keys, span: nil, model: section.model, calendar: section.calendar, at: anchor) {
            [weak section] in section?.openDay(day)
        }
    }

    func openClusterOverflow(
        day: Date, keys: [OccurrenceKey], span: String, model: CalendarModel, calendar: Calendar, at anchor: NSView,
        openDay: @escaping () -> Void
    ) {
        let view = model.period.view
        guard view == .day || view == .week else { return }
        openOverflow(
            day: day, keys: keys, span: span, model: model, calendar: calendar, at: anchor,
            openDay: view == .day ? nil : openDay)
    }

    private func openOverflow(
        day: Date, keys: [OccurrenceKey], span: String?, model: CalendarModel, calendar: Calendar, at anchor: NSView,
        openDay: (() -> Void)?
    ) {
        guard model.service.access == .fullAccess, anchor.window != nil, !anchor.visibleRect.isEmpty else { return }
        datePicker?.closeGoToDate(restoreFocus: false)
        presenter.close(immediately: true)
        let navigate: (() -> Void)? = openDay.map { go in
            { [weak self] in
                self?.dismissOverflow()
                go()
            }
        }
        let period = model.period
        let rows = CalendarOverflowRows(model: model, keys: keys)
        let choose: (OccurrenceKey) -> Void = { [weak self] key in
            guard let self, self.overflowShown, model.period == period,
                model.service.access == .fullAccess, let event = model.occurrences[key]
            else { return }
            if period.view == .day {
                guard
                    CalendarOccurrenceCache.overlaps(
                        CalendarWeekGrid.project(event, to: calendar.timeZone), period.interval)
                else { return }
                model.selection = .event(key)
                self.dismissOverflow()
            } else {
                rows.selected = key
                model.beginWeekPopover(for: key, router: self.router)
            }
        }
        #if DEBUG
            fixtureOverflowChoose = choose
        #endif
        let content = CalendarOverflowView(
            day: day, rows: rows, span: span, model: model, calendar: calendar, router: router,
            currentTime: currentTime, showsEventZone: showsEventZone(), openDay: navigate, choose: choose
        ) { [weak self] in
            self?.dismissOverflow()
        }
        overflowShown = presenter.show(
            beside: anchor, reduceMotion: model.reduceMotion, placementKind: .gridItem, content: content,
            handleKey: { [weak self, weak model] event in
                guard let self, self.overflowShown, let model,
                    event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                else { return false }
                // The child stays open when its SwiftUI focus targets are replaced.
                if event.charactersIgnoringModifiers == "\u{1b}" {
                    if model.openPopover != nil { model.openPopover = nil } else { self.dismissOverflow() }
                    return true
                }
                if model.openPopover != nil {
                    guard event.specialKey == .leftArrow else { return false }
                    model.openPopover = nil
                    return true
                }
                switch event.specialKey {
                case .upArrow: return rows.move(-1)
                case .downArrow: return rows.move(1)
                default:
                    guard event.charactersIgnoringModifiers == "\r", let key = rows.selection else { return false }
                    choose(key)
                    return true
                }
            },
            onClose: { [weak self, weak model] in
                self?.overflowShown = false
                if period.view != .day { model?.openPopover = nil }
            })
    }

    func dismissOverflow() {
        if overflowShown { presenter.close(immediately: true) }
    }

    func dismissEvent(at anchor: NSView?) {
        guard let anchor, eventAnchor === anchor else { return }
        presenter.close()
    }

    /// A week block's view left. A redraw can replace the view while its event stays drawn, as when an overlap
    /// cluster becomes separate blocks, and the replacement can mount just before or just after the old view leaves:
    /// the open popover moves to the replacement's anchor, and closes only when none takes over by the next turn.
    func dismissWeekEvent(_ key: OccurrenceKey, at anchor: NSView?, in model: CalendarModel) {
        guard let anchor, eventAnchor === anchor else { return }
        if adoptReplacementAnchor(for: key, leaving: anchor, in: model) { return }
        Task { @MainActor [weak self, weak model] in
            guard let self, eventAnchor === anchor else { return }
            if let model, adoptReplacementAnchor(for: key, leaving: anchor, in: model) { return }
            presenter.close()
        }
    }

    private func adoptReplacementAnchor(for key: OccurrenceKey, leaving anchor: NSView, in model: CalendarModel) -> Bool
    {
        guard model.openPopover == .event(key), let replacement = weekAnchors[key]?.view, replacement !== anchor,
            let window = replacement.window, window === eventPositioning?.window
        else { return false }
        // The replacement's own geometry change places the popover beside it once it has laid out.
        eventAnchor = replacement
        return true
    }

    func dismissEventImmediately() {
        if eventPositioning != nil || overflowShown || dictationAnchor != nil || dictationPositioning != nil {
            presenter.close(immediately: true)
        }
    }

    func dismissGridPopovers() {
        datePicker?.closeGoToDate(restoreFocus: false)
        dismissHiddenList()
        dismissEventImmediately()
    }
}

struct CalendarDictationDetails: View {
    let model: CalendarModel
    let id: String
    let calendar: Calendar
    let router: (any CalendarLinkRouter)?
    let close: () -> Void
    private let readText: CalendarDictationTextReader?
    @State private var excerpt: CalendarDictationExcerptState
    @State private var copied = false
    @State private var copiedTask: Task<Void, Never>?
    @State private var lifetime: UUID?
    @Environment(\.calendarPopoverFit) private var fit

    init(
        model: CalendarModel, id: String, calendar: Calendar, router: (any CalendarLinkRouter)?,
        readText: CalendarDictationTextReader? = nil,
        excerpt: CalendarDictationExcerptState = CalendarDictationExcerptState(), close: @escaping () -> Void
    ) {
        self.model = model
        self.id = id
        self.calendar = calendar
        self.router = router
        self.readText = readText
        self.close = close
        _excerpt = State(initialValue: excerpt)
    }

    private var liveItem: CalendarHaloItem? {
        model.haloItems.first { $0.id == id && $0.kind == .dictation }
    }

    private var isDeleted: Bool { model.openPopover == .halo(.dictation, id) && liveItem == nil }

    /// What can change the popover's height: the words, the item and Copy.
    private struct FitToken: Equatable {
        var words: String?
        var item: CalendarHaloItem?
        var canCopy: Bool
    }

    private var fitToken: FitToken {
        FitToken(words: excerpt.currentText(for: readRequest), item: liveItem, canCopy: canCopy)
    }

    private var canCopy: Bool {
        model.openPopover == .halo(.dictation, id) && liveItem?.canCopyDictation == true
    }

    private var readRequest: CalendarDictationExcerptRequest? {
        guard let lifetime, readText != nil, canCopy,
            CalendarDictationCluster.items(at: id, in: model, calendar: calendar).count == 1
        else { return nil }
        return CalendarDictationExcerptRequest(
            id: id, revision: model.dictationContentRevision, period: model.period, lifetime: lifetime)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if let item = liveItem {
                HStack(spacing: HaloTokens.Spacing.md) {
                    Text(CalendarTimeText.time(item.start, calendar: calendar))
                    if let milliseconds = item.audioMilliseconds {
                        let spoken = DictationsViewState.spokenDuration(milliseconds / 1000 * 1000)
                        Text(DictationsViewState.duration(milliseconds))
                            .accessibilityLabel("Duration, \(spoken)")
                    }
                }
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                let words = excerpt.currentText(for: readRequest) ?? item.title
                Text(CalendarDictationExcerptLayout.text(words, width: excerpt.width))
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .accessibilityLabel(words)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: { width in
                        if width > 0, excerpt.width != width { excerpt.width = width }
                    }
            } else if isDeleted {
                Text("This dictation was deleted.")
                    .haloTextStyle(HaloTokens.Typography.callout)
            }
            HStack(spacing: HaloTokens.Spacing.sm) { actions }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HaloTokens.Spacing.lg)
        .onChange(of: fitToken) { fit?() }
        .onExitCommand(perform: close)
        .onAppear { lifetime = UUID() }
        .task(id: readRequest) { [request = readRequest] in
            guard !Task.isCancelled else { return }
            guard let request, let readText else {
                if readRequest == nil { excerpt.invalidate() }
                return
            }
            guard readRequest == request else { return }
            excerpt.begin(request)
            do {
                let text = try await readText(request.id)
                guard !Task.isCancelled, readRequest == request else { return }
                excerpt.accept(text, for: request)
            } catch {
                // A failed read is not a deletion. The current grid preview remains until a successful refresh.
            }
        }
        .onChange(of: readRequest) { _, request in
            if request == nil { excerpt.invalidate() }
        }
        .onChange(of: model.openPopover) { _, target in
            if lifetime != nil, target != .halo(.dictation, id) {
                excerpt.invalidate()
                close()
            }
        }
        .onChange(of: canCopy) { _, canCopy in
            if !canCopy {
                // Invalidate pending feedback even if words return before an earlier Copy finishes.
                if lifetime != nil { lifetime = UUID() }
                excerpt.invalidate()
                copiedTask?.cancel()
                copiedTask = nil
                copied = false
            }
        }
        .onDisappear {
            excerpt.invalidate()
            lifetime = nil
            copiedTask?.cancel()
            copiedTask = nil
            copied = false
        }
    }

    /// One row, as in the event popover: Copy leading, then the primary action and Close.
    @ViewBuilder private var actions: some View {
        if canCopy, let router, case .shown(let help) = router.availability(.copyDictation(id)) {
            CalendarDetailActionButton(
                title: copied ? "Copied" : "Copy", help: help, copySymbol: copied ? "checkmark" : "doc.on.doc",
                action: copy
            )
            .fixedSize()
        }
        Spacer(minLength: 0)
        let action = CalendarAction.openDictation(id)
        if liveItem != nil, let router, case .shown(let help) = router.availability(action) {
            CalendarDetailActionButton(title: "Open in Dictations", help: help, isPrimary: true) {
                Task { @MainActor in
                    guard model.openPopover == .halo(.dictation, id), liveItem != nil else { return }
                    if await router.perform(action), model.openPopover == .halo(.dictation, id) { close() }
                }
            }
            .fixedSize()
        }
        if isDeleted {
            CalendarDetailActionButton(
                title: "Close", help: "Closes dictation details", isPrimary: true, focusOnMount: true, action: close
            )
            .fixedSize()
        } else {
            CalendarDetailActionButton(title: "Close", help: "Closes dictation details", action: close).fixedSize()
        }
    }

    private func copy() {
        guard let lifetime, canCopy, let router,
            case .shown = router.availability(.copyDictation(id))
        else { return }
        Task { @MainActor in
            guard self.lifetime == lifetime, canCopy,
                case .shown = router.availability(.copyDictation(id))
            else { return }
            guard await router.perform(.copyDictation(id)), self.lifetime == lifetime, canCopy else { return }
            copiedTask?.cancel()
            copied = true
            copiedTask = Task { @MainActor in
                try? await Task.sleep(for: DictationsCopy.confirmationDuration)
                guard !Task.isCancelled, self.lifetime == lifetime else { return }
                copied = false
            }
        }
    }
}

@MainActor @Observable private final class CalendarOverflowRows {
    let model: CalendarModel
    let keys: [OccurrenceKey]
    var selected: OccurrenceKey?

    init(model: CalendarModel, keys: [OccurrenceKey]) {
        self.model = model
        self.keys = keys
    }

    /// All-day and multi-day first, then timed in start order, longer first on a tie (D16).
    var events: [CalendarOccurrence] {
        guard model.service.access == .fullAccess else { return [] }
        let events = keys.compactMap { model.occurrences[$0] }
        let byKey = Dictionary(events.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = events.map {
            OverflowPopoverState.Row(key: $0.key, title: $0.title, start: $0.start, end: $0.end, isAllDay: $0.isAllDay)
        }
        return OverflowPopoverState.order(rows).compactMap { byKey[$0.key] }
    }

    var selection: OccurrenceKey? {
        if let selected, events.contains(where: { $0.key == selected }) { return selected }
        return events.first?.key
    }

    func move(_ step: Int) -> Bool {
        let visibleKeys = events.map(\.key)
        guard let selection, let index = visibleKeys.firstIndex(of: selection) else { return false }
        let next = index + step
        if visibleKeys.indices.contains(next) { selected = visibleKeys[next] }
        return true
    }
}

private struct CalendarOverflowView: View {
    let day: Date
    let rows: CalendarOverflowRows
    let span: String?
    let model: CalendarModel
    let calendar: Calendar
    let router: (any CalendarLinkRouter)?
    let currentTime: () -> Date
    let showsEventZone: Bool
    let openDay: (() -> Void)?
    let choose: (OccurrenceKey) -> Void
    let close: () -> Void
    @FocusState private var listFocused: Bool
    @Environment(\.calendarPopoverFit) private var fit

    /// About ten rows, then the list scrolls (D16).
    private static let listHeight: CGFloat = 400

    var body: some View {
        Group { content }
            .onChange(of: rows.events) { fit?() }
            .onChange(of: model.openPopover) { fit?() }
    }

    @ViewBuilder private var content: some View {
        if case .event = model.openPopover, let origin = rows.selected {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                let dateStyle = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
                    .weekday(.abbreviated).month(.abbreviated).day()
                Button(action: back) {
                    Label(day.formatted(dateStyle), systemImage: "chevron.left")
                }
                .buttonStyle(CalendarPlainLinkStyle())
                .accessibilityLabel("Back to events")
                CalendarEventPopoverView(
                    model: model, source: .week(origin), calendar: calendar, router: router,
                    currentTime: currentTime, showsEventZone: showsEventZone, focusRootOnOpen: true, close: back)
            }
            .padding([.top, .leading, .trailing], HaloTokens.Spacing.lg)
        } else {
            list
                .padding(HaloTokens.Spacing.lg)
                .onExitCommand(perform: close)
        }
    }

    private var list: some View {
        let dateStyle = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).month(.wide).day()
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text([day.formatted(dateStyle), span].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 17, weight: .semibold))
            if let openDay {
                Button(action: openDay) {
                    Label("Open in Day View", systemImage: "chevron.right")
                }
                .buttonStyle(CalendarPlainLinkStyle())
                .accessibilityHint(day.formatted(dateStyle))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                        ForEach(rows.events, id: \.key) { event in
                            let selected = rows.selection == event.key
                            Button {
                                choose(event.key)
                            } label: {
                                row(CalendarWeekGrid.project(event, to: calendar.timeZone))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? HaloTokens.Color.selection.color : .clear)
                                    .modifier(CalendarRowHover(reduceMotion: model.reduceMotion, isSelected: selected))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(event.key)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .focusable()
                .focused($listFocused)
                .task {
                    // The detail's focus target must leave before the list can reclaim focus.
                    await Task.yield()
                    listFocused = true
                    if let key = rows.selection { proxy.scrollTo(key) }
                }
                .frame(maxHeight: Self.listHeight)
                .onChange(of: rows.selection) { _, key in
                    if let key { proxy.scrollTo(key) }
                }
            }
        }
    }

    private func back() { model.openPopover = nil }

    private func row(_ event: CalendarOccurrence) -> some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            CalendarSwatchDot(swatch: CalendarBlockContent.swatch(event.color))
            Text(event.isAllDay ? "All day" : CalendarTimeText.time(event.start, calendar: calendar))
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            Text(event.title.isEmpty ? "New Event" : event.title)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What a pointer or a chord can do to an event, for VoiceOver (add-calendar-editing D18), on timed blocks, all-day bars
/// and Month pills; nothing when it cannot be changed.
struct CalendarChangeActions: ViewModifier {
    let event: CalendarOccurrence
    let model: CalendarModel
    let popovers: CalendarPopoverCoordinator

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if popovers.canAddEvents(), event.readOnlyReason == nil {
                Button("Edit Event") { popovers.editEvent(event.key) }
                Button("Delete Event") { popovers.performBlockAction(.deleteEvent, for: event.key, in: model) }
                if !event.isAllDay {
                    Button("Move Earlier") { popovers.moveEvent(event.key, -15, 0) }
                    Button("Move Later") { popovers.moveEvent(event.key, 15, 0) }
                }
                Button("Move a Day Back") { popovers.moveEvent(event.key, 0, -1) }
                Button("Move a Day On") { popovers.moveEvent(event.key, 0, 1) }
            }
        }
    }
}

struct CalendarTimedEventInteraction: ViewModifier {
    let model: CalendarModel
    let event: CalendarOccurrence
    let calendar: Calendar
    let select: (CalendarObjectKey?) -> Void
    let popovers: CalendarPopoverCoordinator
    var beforeOpen: () -> Void = {}
    /// True while the day strip moves: the block keeps no hover fill (issue #218).
    var stripMoving = false
    /// Pointer enter and exit. The tracking view passes clicks through to this modifier's gesture.
    var hover: ((Bool) -> Void)? = nil
    @State private var anchor = CalendarAnchor()

    func body(content: Content) -> some View {
        let target = CalendarObjectKey.event(event.key)
        content
            .overlay {
                if let hover {
                    CalendarEventPointerView(
                        anchor: anchor, key: event.key, isMoving: stripMoving, passthrough: true,
                        claimsAnchor: false, hover: hover, activate: { _ in })
                }
            }
            .overlay {
                CalendarContextMenuAnchor(
                    anchor: anchor, identifier: "calendar-event-context-\(event.key.itemID)",
                    prepareMenu: {
                        popovers.dismissEventImmediately()
                        popovers.dismissOverflow()
                        select(target)
                        return popovers.blockActions(for: event.key, in: model)
                    }, perform: { popovers.performBlockAction($0, for: event.key, in: model) })
            }
            .gesture(
                TapGesture(count: 2).onEnded { activate(target, fromPointer: true, openDayDetail: true) }
                    .exclusively(before: TapGesture().onEnded { activate(target, fromPointer: true) })
            )
            .accessibilityAction(named: Text("Show Event Details")) { activate(target, openDayDetail: true) }
            .modifier(CalendarChangeActions(event: event, model: model, popovers: popovers))
            .onAppear { popovers.registerWeekAnchor(anchor, for: event.key) }
            .onChange(of: model.openPopover == target, initial: true) { _, shown in
                if shown { followMove() }
            }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: { _ in
                followMove()
            }
            .onChange(of: event.start) { followMove() }
            .onChange(of: event.end) { followMove() }
            .onDisappear {
                popovers.unregisterWeekAnchor(anchor, for: event.key)
                // Revocation removes the block, but its open popover must show the access-lost state.
                guard model.service.access == .fullAccess else { return }
                if case .event = model.openPopover {
                    if model.occurrences[event.key] == nil || model.weekPopoverNavigation == event.key { return }
                }
                if let moved = model.weekPopoverEvent(for: event.key, in: calendar),
                    moved.start != event.start || moved.end != event.end
                {
                    return
                }
                popovers.dismissWeekEvent(event.key, at: anchor.view, in: model)
            }
    }

    private func followMove() {
        guard model.openPopover == .event(event.key) else { return }
        // Let the replacement anchor finish mounting and lay out before reading its visible rect.
        Task { @MainActor in
            guard let view = anchor.view else { return }
            popovers.followWeekEvent(event, in: model, calendar: calendar, at: view)
        }
    }

    private func activate(_ target: CalendarObjectKey, fromPointer: Bool = false, openDayDetail: Bool = false) {
        guard model.occurrences[event.key] != nil else { return }
        select(target)
        // A double-click edits an event that can be changed (D5); VoiceOver's Show Event Details keeps the details.
        if fromPointer, openDayDetail, popovers.canAddEvents(), event.readOnlyReason == nil {
            popovers.editEvent(event.key)
            return
        }
        if model.period.view == .day {
            if openDayDetail {
                popovers.focusDayLedger(in: model)
            } else if fromPointer {
                popovers.returnFocusToDayGrid()
            }
            return
        }
        guard model.period.view == .week, model.openPopover != target, let view = anchor.view else { return }
        guard !fromPointer || !popovers.dismissedByClick(on: target) else { return }
        if fromPointer, let strip = view.enclosingScrollView as? DayStripScrollView {
            view.window?.makeFirstResponder(strip)
        }
        beforeOpen()
        popovers.openWeekEvent(event, in: model, calendar: calendar, at: view)
    }
}

/// Shares the item's anchor without taking ordinary clicks from the SwiftUI control.
struct CalendarContextMenuAnchor: NSViewRepresentable {
    let anchor: CalendarAnchor
    let identifier: String
    var getInfo: (() -> Void)? = nil
    let prepareMenu: () -> [CalendarEventActions.Item]
    let perform: (CalendarEventActions.Command) -> Void

    func makeNSView(context: Context) -> ContextView { ContextView() }

    func updateNSView(_ view: ContextView, context: Context) {
        anchor.view = view
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.getInfo = getInfo
        view.prepareMenu = prepareMenu
        view.perform = perform
    }

    final class ContextView: NSView {
        var getInfo: (() -> Void)?
        var prepareMenu: (() -> [CalendarEventActions.Item])?
        var perform: ((CalendarEventActions.Command) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.window === window else { return nil }
            let controlClick = event.type == .leftMouseDown && event.modifierFlags.contains(.control)
            guard event.type == .rightMouseDown || controlClick else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let actions = prepareMenu?(), !actions.isEmpty || getInfo != nil else { return nil }
            let menu = NSMenu()
            if getInfo != nil {
                let item = NSMenuItem(title: "Get Info", action: #selector(showInfo(_:)), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            for action in actions {
                let item = NSMenuItem(
                    title: action.command.title, action: #selector(performEventAction(_:)), keyEquivalent: "")
                item.target = self
                item.tag = action.command.rawValue
                item.toolTip = action.help
                menu.addItem(item)
            }
            return menu
        }

        @objc private func showInfo(_ sender: NSMenuItem) { getInfo?() }

        @objc private func performEventAction(_ sender: NSMenuItem) {
            guard let command = CalendarEventActions.Command(rawValue: sender.tag) else { return }
            perform?(command)
        }
    }
}

struct CalendarEventPopoverView: View {
    enum Source {
        case week(OccurrenceKey)
        case ledger(CalendarOccurrence)
        case ledgerAccessLost
    }

    let model: CalendarModel
    let source: Source
    let calendar: Calendar
    var router: (any CalendarLinkRouter)? = nil
    var goThere: ((CalendarOccurrence) -> Void)? = nil
    var currentTime: () -> Date = { .now }
    var announce: @MainActor (String, NSAccessibilityPriorityLevel) -> Void = CalendarPopoverCoordinator.post
    /// Settings › Calendar › Time zone support: the Date row adds the event's own zone's times.
    var showsEventZone = false
    var focusRootOnOpen = false
    var onEscape: (() -> Void)? = nil
    /// A popover's fixed width, which the notes preview is cut for; nil measures it (the resizable Day ledger).
    var width: CGFloat? = nil
    let close: () -> Void
    @Environment(\.calendarPopoverFit) private var fit
    @State private var updated: UUID? = nil
    @FocusState private var rootFocused: Bool
    @State private var copyConfirmation: UUID? = nil
    @State private var expandedInvitees: OccurrenceKey?
    @State private var expandedNotes: OccurrenceKey?
    @State private var eventLinks: (key: OccurrenceKey, links: CalendarEventLinks)?

    var body: some View {
        panel
            .task(id: LinkRead(key: currentEvent?.key, minute: Int(currentTime().timeIntervalSince1970 / 60))) {
                await readLinks()
            }
            .modifier(
                CalendarEventLiveUpdates(
                    values: drawnValues, isDeleted: isDeleted, isMoved: movedEvent != nil,
                    accessLost: model.service.access != .fullAccess, isAccessLostLedger: isAccessLostLedger,
                    updated: $updated, announce: announce)
            )
            .onChange(of: fitToken) { fit?() }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if model.service.access != .fullAccess {
                Text("Halo can't see your calendar anymore.")
                    .foregroundStyle(HaloTokens.Color.ink.color)
            } else if isDeleted {
                Text("This event was deleted.")
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let currentEvent { details(for: currentEvent) }
            } else if let move = movedEvent {
                let day = move.start.formatted(
                    Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
                        .weekday(.abbreviated).month(.abbreviated).day())
                Text("Moved to \(day), \(time(move.start)).")
                    .foregroundStyle(HaloTokens.Color.ink.color)
            } else if let currentEvent {
                details(for: currentEvent)
            }
            if model.service.access == .fullAccess, let event = currentEvent,
                let reason = popoverState(for: event).footerReason
            {
                Label(reason, systemImage: "lock")
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            changeActions
            VStack(alignment: .trailing, spacing: HaloTokens.Spacing.sm) {
                // All four buttons are wider than the popover, so Join and Close get their own row.
                if joinIsShown && meetingIsShown {
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        leadingActions
                        meetingButton
                    }
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        joinButton
                        if model.service.access == .fullAccess, !isDeleted { closeButton() }
                    }
                } else {
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        leadingActions
                        meetingButton
                        joinButton
                        if model.service.access == .fullAccess, !isDeleted { closeButton() }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(HaloTokens.Spacing.lg)
        .focusable(focusRootOnOpen)
        .focused($rootFocused)
        .onAppear { if focusRootOnOpen { rootFocused = true } }
        .onExitCommand(perform: onEscape ?? close)
        .onChange(of: isWeekPopoverOpen) { _, shown in
            if !shown { close() }
        }
        .onChange(of: currentEvent?.key) {
            copyConfirmation = nil
            expandedInvitees = nil
            expandedNotes = nil
            updated = nil
        }
        .onChange(of: currentEvent?.callLinkURL) { copyConfirmation = nil }
        .onChange(of: currentEvent.map { popoverState(for: $0).transition }) { previous, next in
            // D33: VoiceOver hears "Starts now" and "Ended" when time crosses a boundary while the popover is open.
            guard let previous, let next, let words = next.announcement(from: previous) else { return }
            announce(words, .medium)
        }
        .task(id: copyConfirmation) { [confirmation = copyConfirmation] in
            guard let confirmation else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, copyConfirmation == confirmation { copyConfirmation = nil }
        }
    }

    /// Edit and Delete, only for an event that can be changed, in a build that may change calendars.
    @ViewBuilder private var changeActions: some View {
        if model.service.access == .fullAccess, !isDeleted, movedEvent == nil, let event = currentEvent,
            event.readOnlyReason == nil, let router, router.availability(.editEvent(event.key)).isShown
        {
            HStack(spacing: HaloTokens.Spacing.sm) {
                changeButton("Edit", .editEvent(event.key), of: event.key, router: router)
                changeButton("Delete", .deleteEvent(event.key), of: event.key, router: router)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private func changeButton(
        _ title: String, _ action: CalendarAction, of key: OccurrenceKey, router: any CalendarLinkRouter
    ) -> some View {
        if case .shown(let help) = router.availability(action) {
            CalendarDetailActionButton(title: title, help: help) {
                Task { @MainActor in
                    guard isPresenting(key) else { return }
                    if case .week = source { close() }
                    await router.perform(action)
                }
            }
            .fixedSize()
        }
    }

    private var joinIsShown: Bool { isShown(currentEvent.flatMap(joinAction)) }

    private var meetingIsShown: Bool { isShown(currentEvent.flatMap(meetingToOpen)) }

    private func isShown(_ action: CalendarAction?) -> Bool {
        guard let action, let router else { return false }
        return router.availability(action).isShown
    }

    /// Open in Calendar, or what replaces it: Go There, or the actions for lost access and a deleted event.
    @ViewBuilder private var leadingActions: some View {
        if model.service.access != .fullAccess {
            accessLostActions
        } else if isDeleted {
            closeButton(isPrimary: true)
        } else if movedEvent != nil, let goThere {
            CalendarDetailActionButton(title: "Go There", help: "Shows the event's new day", isPrimary: true) {
                if let move = movedEvent { goThere(move) }
            }
            .fixedSize()
        } else if let event = currentEvent, isPresenting(event.key), let router,
            case .shown(let help) = router.availability(.openInCalendar)
        {
            CalendarDetailActionButton(title: "Open in Calendar", help: help) {
                Task { @MainActor in
                    guard isPresenting(event.key) else { return }
                    await router.perform(.openInCalendar)
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var meetingButton: some View {
        if let event = currentEvent, let action = meetingToOpen(for: event), let router,
            case .shown(let help) = router.availability(action)
        {
            CalendarDetailActionButton(
                title: "Open Meeting", help: help, isPrimary: popoverState(for: event).primary == .openMeeting
            ) { openLink(action, of: event.key) }
            .fixedSize()
        }
    }

    @ViewBuilder private var joinButton: some View {
        if let event = currentEvent, let action = joinAction(for: event), let router,
            case .shown(let help) = router.availability(action)
        {
            CalendarDetailActionButton(
                title: "Join", help: help, isPrimary: popoverState(for: event).primary == .join
            ) {
                Task { @MainActor in
                    guard let latest = liveEvent, latest.key == event.key, joinAction(for: latest) == action
                    else { return }
                    await router.perform(action)
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var accessLostActions: some View {
        let action = CalendarAction.openCalendarAccessSettings
        if presentsAccessLoss, let router, case .shown(let help) = router.availability(action) {
            CalendarDetailActionButton(title: "Open System Settings", help: help, isPrimary: true) {
                Task { @MainActor in
                    guard model.service.access != .fullAccess, presentsAccessLoss else { return }
                    await router.perform(action)
                }
            }
            .fixedSize()
            closeButton()
        } else {
            closeButton(isPrimary: true)
        }
    }

    private func closeButton(isPrimary: Bool = false) -> some View {
        CalendarDetailActionButton(title: "Close", help: "Closes the details", isPrimary: isPrimary, action: close)
            .fixedSize()
    }

    private var isAccessLostLedger: Bool { if case .ledgerAccessLost = source { true } else { false } }

    /// The event's values as the popover words them (D14): what decides "Updated just now".
    fileprivate struct DrawnValues: Equatable {
        struct Detail: Equatable {
            var organizer: String?
            var invitees: [String]
            var notes: String?
            var alerts: String?
        }

        var key: OccurrenceKey
        var rows: [String]
        var color: CalendarColor
        var detail: Detail?

        /// The same event with another value; a detail that arrives after the first read is not a change.
        func differs(from old: DrawnValues) -> Bool {
            guard key == old.key else { return false }
            return rows != old.rows || color != old.color
                || (old.detail != nil && detail != nil && detail != old.detail)
        }
    }

    private var drawnValues: DrawnValues? {
        guard let event = currentEvent else { return nil }
        var rows = [event.title, event.location ?? "", event.url?.absoluteString ?? ""]
        rows.append(event.callLinkURL?.absoluteString ?? "")
        rows += dateLines(for: event)
        rows += metadataRows(for: event).filter { $0.label != "Alerts" }.map { $0.label + " " + $0.value }
        rows.append(event.status == .canceled ? "canceled" : "")
        rows.append(String(describing: event.ownStatus))
        rows.append(popoverState(for: event).footerReason ?? "")
        let detail = presentedDetail(for: event).map { detail in
            DrawnValues.Detail(
                organizer: detail.organizerName, invitees: detail.invitees.map(\.displayName), notes: detail.notes,
                alerts: alertText(for: event))
        }
        return DrawnValues(key: event.key, rows: rows, color: event.color, detail: detail)
    }

    /// Whatever can change the popover's height, so it is measured once per change.
    private struct FitToken: Equatable {
        var values: DrawnValues?
        var caption: String?
        var callLine: String?
        var actions: [EventPopoverState.Action]
        var links: CalendarEventLinks?
        var flags: [Bool]
    }

    private var fitToken: FitToken {
        let state = currentEvent.map { popoverState(for: $0) }
        return FitToken(
            values: drawnValues, caption: state?.caption, callLine: state?.callLine, actions: state?.actions ?? [],
            links: currentEvent.flatMap { links(for: $0) },
            flags: [
                model.service.access == .fullAccess, isDeleted, movedEvent != nil, updated != nil,
                expandedInvitees != nil, expandedNotes != nil, model.isReadingEventDetail,
            ])
    }

    /// Read again each minute, so a recording that ends while the details show becomes a meeting with its length.
    private struct LinkRead: Equatable {
        var key: OccurrenceKey?
        var minute: Int
    }

    private func readLinks() async {
        guard let event = currentEvent, let read = model.readEventLinks else { return }
        guard let links = try? await read(event), !Task.isCancelled else { return }
        eventLinks = (event.key, links)
    }

    /// What Halo keeps from `event`, nil while there is nothing to open or the event is no longer presented.
    private func links(for event: CalendarOccurrence) -> CalendarEventLinks? {
        guard let eventLinks, eventLinks.key == event.key, !eventLinks.links.isEmpty, isPresenting(event.key)
        else { return nil }
        return eventLinks.links
    }

    private func meetingToOpen(for event: CalendarOccurrence) -> CalendarAction? {
        links(for: event)?.meetings.first.map { .openMeeting($0.id) }
    }

    private func presentedDetail(for event: CalendarOccurrence) -> CalendarEventDetail? {
        model.presentedEventDetail.flatMap { $0.key == event.key ? $0 : nil }
    }

    private func alertText(for event: CalendarOccurrence) -> String? {
        presentedDetail(for: event).flatMap {
            AlertSummary.text($0.alerts, start: event.start, isAllDay: event.isAllDay, calendar: calendar)
        }
    }

    private var presentsAccessLoss: Bool {
        if case .ledgerAccessLost = source { model.dayLedgerLostAccess } else { isWeekPopoverOpen }
    }

    private var isWeekPopoverOpen: Bool {
        weekEventKey != nil
    }

    private var weekEventKey: OccurrenceKey? {
        guard case .week(let origin) = source else { return nil }
        return model.weekPopoverKey(openedAt: origin)
    }

    private var movedEvent: CalendarOccurrence? {
        guard let key = weekEventKey else { return nil }
        return model.weekPopoverMove(for: key, in: calendar)
    }

    private var isDeleted: Bool {
        guard model.service.access == .fullAccess else { return false }
        switch source {
        case .week:
            guard let key = weekEventKey else { return false }
            return model.deletedWeekEvent == key
        case .ledger(let event): return model.deletedDayLedgerEvent?.key == event.key
        case .ledgerAccessLost: return false
        }
    }

    private func isPresenting(_ key: OccurrenceKey) -> Bool {
        switch source {
        case .week: !isDeleted && movedEvent == nil && model.weekPopoverEvent(for: key, in: calendar) != nil
        case .ledger: model.dayLedgerEvent?.key == key
        case .ledgerAccessLost: false
        }
    }

    var currentEvent: CalendarOccurrence? {
        guard model.service.access == .fullAccess else { return nil }
        switch source {
        case .week:
            guard let key = weekEventKey else { return nil }
            if !isDeleted, let event = model.weekPopoverEvent(for: key, in: calendar) { return event }
            return model.lastPresentedWeekEvent(for: key, in: calendar)
        case .ledger(let event): return event
        case .ledgerAccessLost: return nil
        }
    }

    private var liveEvent: CalendarOccurrence? {
        if case .ledger = source { model.dayLedgerEvent } else { currentEvent }
    }

    private func activeCallLink(for event: CalendarOccurrence) -> URL? {
        guard isPresenting(event.key) else { return nil }
        return CalendarEventActions.activeCallLink(for: event, now: currentTime())
    }

    private func joinAction(for event: CalendarOccurrence) -> CalendarAction? {
        activeCallLink(for: event).map(CalendarAction.join)
    }

    private enum BrowserLinkSource {
        case location, url, notes
    }

    private func noteLinks(for key: OccurrenceKey) -> [URL] {
        guard let detail = model.presentedEventDetail, detail.key == key, let notes = detail.notes
        else { return [] }
        return CalendarNoteLinks.find(in: notes)
    }

    private func locationLink(for event: CalendarOccurrence) -> URL? {
        guard let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines),
            let url = URL(string: location), url.scheme != nil, CallLinkHost.provider(for: url) == nil
        else { return nil }
        return url
    }

    private func presentsBrowserLink(_ url: URL, from source: BrowserLinkSource, for event: CalendarOccurrence)
        -> Bool
    {
        guard isPresenting(event.key) else { return false }
        switch source {
        case .location: return locationLink(for: event) == url
        case .url: return event.url == url
        case .notes: return noteLinks(for: event.key).contains(url)
        }
    }

    @ViewBuilder private func browserLink(
        to url: URL, from source: BrowserLinkSource, for event: CalendarOccurrence
    ) -> some View {
        let action = CalendarAction.openURL(url)
        if isPresenting(event.key), let router, case .shown(let help) = router.availability(action) {
            CalendarDetailActionButton(title: url.absoluteString, help: help, isLink: true) {
                Task { @MainActor in
                    guard let latest = liveEvent, latest.key == event.key,
                        presentsBrowserLink(url, from: source, for: latest)
                    else { return }
                    await router.perform(action)
                }
            }
        } else if source != .notes {
            Text(verbatim: url.absoluteString)
        }
    }

    @ViewBuilder private func details(for event: CalendarOccurrence) -> some View {
        Text(event.title.isEmpty ? "New Event" : event.title)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(detailInk)
            .textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)
            .modifier(CalendarValueFade(value: event.title))
        let state = popoverState(for: event)
        if let caption = state.caption {
            Label(caption, systemImage: state.captionSymbol ?? "clock")
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        if updated != nil, !isDeleted {
            Text("Updated just now")
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .padding(.horizontal, HaloTokens.Spacing.sm)
                .padding(.vertical, HaloTokens.Spacing.xxs)
                .background(
                    HaloTokens.Color.selection.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                )
        }
        ScrollView { detailRows(for: event) }
    }

    private func detailRows(for event: CalendarOccurrence) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            ForEach(Array(dateLines(for: event).enumerated()), id: \.offset) {
                Text($0.element).modifier(CalendarValueFade(value: $0.element))
            }
            if let location = event.location, !location.isEmpty {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    Text("Location").foregroundStyle(detailLabelInk)
                    if let url = locationLink(for: event) {
                        browserLink(to: url, from: .location, for: event)
                    } else {
                        Text(verbatim: location).modifier(CalendarValueFade(value: location))
                    }
                }
            }
            if let line = popoverState(for: event).callLine, let action = joinAction(for: event), let router,
                case .shown(let help) = router.availability(action)
            {
                CalendarDetailActionButton(title: line, help: help) {
                    Task { @MainActor in
                        guard let latest = liveEvent, latest.key == event.key, joinAction(for: latest) == action
                        else { return }
                        await router.perform(action)
                    }
                }
                .fixedSize()
            }
            copyCallLink(for: event)
            eventMetadata(for: event)
            invitation(for: event)
            let detail = presentedDetail(for: event)
            if let detail {
                if !detail.invitees.isEmpty {
                    if popoverState(for: event).invitationLabel == nil {
                        Text("Invitees").foregroundStyle(detailLabelInk)
                    }
                    CalendarEventInvitees(
                        names: detail.invitees.map(\.displayName), expanded: expandedInvitees == event.key
                    ) { expandedInvitees = expandedInvitees == event.key ? nil : event.key }
                }
            } else if event.hasInvitees, model.isReadingEventDetail {
                if popoverState(for: event).invitationLabel == nil {
                    Text("Invitees").foregroundStyle(detailLabelInk)
                }
                CalendarDetailSkeleton(lines: 2, increaseContrast: model.increaseContrast)
            }
            replyButton(for: event)
            if let url = event.url {
                Text("URL").foregroundStyle(detailLabelInk)
                browserLink(to: url, from: .url, for: event)
            }
            if let notes = detail?.notes, !notes.isEmpty {
                Text("Notes").foregroundStyle(detailLabelInk)
                CalendarEventNotes(
                    text: notes, fixedWidth: width.map { $0 - 2 * HaloTokens.Spacing.lg },
                    expanded: expandedNotes == event.key,
                    toggle: { expandedNotes = expandedNotes == event.key ? nil : event.key }
                ) {
                    if isPresenting(event.key) {
                        ForEach(noteLinks(for: event.key), id: \.self) { url in
                            browserLink(to: url, from: .notes, for: event)
                        }
                    }
                }
            } else if detail == nil, event.hasNotes, model.isReadingEventDetail {
                Text("Notes").foregroundStyle(detailLabelInk)
                CalendarDetailSkeleton(lines: 3, increaseContrast: model.increaseContrast)
            }
            haloRows(for: event)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .haloTextStyle(HaloTokens.Typography.callout)
        .foregroundStyle(detailInk)
        .textSelection(.enabled)
    }

    /// What Halo kept from the event (add-small-requests D1): the newest recording, whose button is Open Meeting, any
    /// earlier ones, then the notes that link to them.
    @ViewBuilder private func haloRows(for event: CalendarOccurrence) -> some View {
        if let links = links(for: event), let router {
            let earlier = links.meetings.dropFirst().filter { router.availability(.openMeeting($0.id)).isShown }
            let notes = links.notes.filter { router.availability(.openNote($0.id)).isShown }
            if let newest = links.meetings.first, router.availability(.openMeeting(newest.id)).isShown {
                Rectangle().fill(HaloTokens.Color.rule.color).frame(height: 1).accessibilityHidden(true)
                Label(newest.recordedLine, systemImage: "person.2")
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(earlier) { meeting in
                    linkButton(
                        "\(time(meeting.startedAt)) · \(meeting.recordedLine)", symbol: "person.2",
                        .openMeeting(meeting.id), event)
                }
                if !notes.isEmpty {
                    Text("Notes in Halo").foregroundStyle(detailLabelInk)
                    ForEach(notes) { linkButton($0.title, symbol: "note.text", .openNote($0.id), event) }
                }
            }
        }
    }

    @ViewBuilder private func linkButton(
        _ title: String, symbol: String, _ action: CalendarAction, _ event: CalendarOccurrence
    ) -> some View {
        if let router, case .shown(let help) = router.availability(action) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Image(systemName: symbol).foregroundStyle(detailLabelInk).frame(width: 18).accessibilityHidden(true)
                CalendarDetailActionButton(title: title, help: help, isLink: true) { openLink(action, of: event.key) }
            }
        }
    }

    /// Opens the item in the library window and closes a popover over the grid. The Day ledger keeps its selection.
    private func openLink(_ action: CalendarAction, of key: OccurrenceKey) {
        Task { @MainActor in
            guard isPresenting(key), let router, await router.perform(action) else { return }
            if case .week = source { close() }
        }
    }

    private func metadataRows(for event: CalendarOccurrence) -> [CalendarEventMetadataRow] {
        let info = model.service.calendars.first { $0.id == event.calendarID }
        return CalendarEventMetadataRow.rows(
            for: event, calendarInfo: info, alerts: alertText(for: event), calendar: calendar)
    }

    @ViewBuilder private func eventMetadata(for event: CalendarOccurrence) -> some View {
        let rows = metadataRows(for: event)
        let alertsAreLoading = event.hasAlarms && model.isReadingEventDetail
        ForEach(rows, id: \.label) { row in
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(row.label)
                    .foregroundStyle(detailLabelInk)
                    .frame(width: 68, alignment: .leading)
                if case .calendar(_, let color) = row {
                    CalendarSwatchDot(swatch: CalendarBlockContent.swatch(color))
                }
                Text(verbatim: row.value)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(CalendarValueFade(value: row.value))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(row.label), \(row.value)")
        }
        if alertsAreLoading {
            HStack(spacing: HaloTokens.Spacing.xs) {
                Text("Alerts").foregroundStyle(detailLabelInk).frame(width: 68, alignment: .leading)
                CalendarDetailSkeleton(lines: 1, increaseContrast: model.increaseContrast)
            }
        }
    }

    private var detailInk: Color { (isDeleted ? HaloTokens.Color.ink3 : HaloTokens.Color.ink).color }
    private var detailLabelInk: Color { (isDeleted ? HaloTokens.Color.ink3 : HaloTokens.Color.ink2).color }

    @ViewBuilder private func copyCallLink(for event: CalendarOccurrence) -> some View {
        if let url = activeCallLink(for: event), let router,
            case .shown(let help) = router.availability(.copyLink(url))
        {
            CalendarDetailActionButton(title: copyConfirmation == nil ? "Copy Link" : "Copied", help: help) {
                Task { @MainActor in
                    guard let latest = liveEvent, latest.key == event.key, activeCallLink(for: latest) == url
                    else { return }
                    if await router.perform(.copyLink(url)) { copyConfirmation = UUID() }
                }
            }
            .fixedSize()
        }
    }

    private func time(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The Date row: the display zone's day and times, a floating note, or the event's own zone's times with Time
    /// zone support on.
    private func dateLines(for event: CalendarOccurrence) -> [String] {
        let kind: PopoverDateRow.Kind
        if event.isAllDay {
            let span = CalendarTimeRules.allDaySpan(start: event.start, end: event.end, in: calendar)
            kind = .allDay(firstDay: span.firstDay, dayCount: span.dayCount)
        } else {
            kind = .timed(eventZone: event.timeZone)
        }
        return PopoverDateRow.lines(
            start: event.start, end: event.end, kind: kind, showsEventZone: showsEventZone, calendar: calendar)
    }

    /// D13's rows, caption, footer and primary action for `event` now (D33 re-evaluates it on each minute tick,
    /// since `currentTime` reads the section's clock).
    func popoverState(for event: CalendarOccurrence) -> EventPopoverState {
        let detail = model.presentedEventDetail.flatMap { $0.key == event.key ? $0 : nil }
        var input = CalendarEventPopoverInput.make(
            event, detail: detail, deleted: isDeleted, router: router, now: currentTime())
        input.served.openMeeting =
            meetingToOpen(for: event).map { router?.availability($0).isShown ?? false } ?? false
        return EventPopoverState(input, now: currentTime())
    }

    /// Row 9 (D13): "Invitation" with the organizer and the user's reply, or "Invitees" for an event the user
    /// organizes, then Reply or Invite in Calendar through the router's Open in Calendar.
    @ViewBuilder private func invitation(for event: CalendarOccurrence) -> some View {
        let state = popoverState(for: event)
        if let label = state.invitationLabel, let text = state.invitationText {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(label)
                    .foregroundStyle(detailLabelInk)
                    .frame(width: 68, alignment: .leading)
                Text(verbatim: text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label), \(text)")
        }
    }

    /// Reply or Invite in Calendar, after the names (D13 row 9).
    @ViewBuilder private func replyButton(for event: CalendarOccurrence) -> some View {
        let actions = popoverState(for: event).actions
        if actions.contains(.replyInCalendar) || actions.contains(.inviteInCalendar), isPresenting(event.key),
            let router, case .shown(let help) = router.availability(.openInCalendar)
        {
            CalendarDetailActionButton(
                title: actions.contains(.replyInCalendar) ? "Reply in Calendar" : "Invite in Calendar", help: help
            ) {
                Task { @MainActor in
                    guard isPresenting(event.key) else { return }
                    await router.perform(.openInCalendar)
                }
            }
            .fixedSize()
        }
    }
}

/// A value that changes in place fades over 120 ms (D12, D14). On the text alone: a row that leaves goes at once, so
/// nothing private lingers while it fades.
private struct CalendarValueFade<Value: Equatable>: ViewModifier {
    let value: Value

    func body(content: Content) -> some View {
        content.contentTransition(.opacity)
            .animation(.linear(duration: PopoverStyle(increaseContrast: false).contentFade), value: value)
    }
}

/// D14's live line and its announcements: "Updated just now" for 4 s when a drawn value changed, never for the first
/// read or a minute tick, and the deleted and access-lost states at high priority.
private struct CalendarEventLiveUpdates: ViewModifier {
    static let updatedDuration = Duration.seconds(4)

    let values: CalendarEventPopoverView.DrawnValues?
    let isDeleted: Bool
    let isMoved: Bool
    let accessLost: Bool
    /// The ledger draws its access-lost state as a new view.
    let isAccessLostLedger: Bool
    @Binding var updated: UUID?
    let announce: @MainActor (String, NSAccessibilityPriorityLevel) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: values) { old, new in
                guard let old, let new, new.differs(from: old), !isDeleted, !isMoved else { return }
                updated = UUID()
                announce("Updated just now", .medium)
            }
            .task(id: updated) { [mark = updated] in
                guard let mark else { return }
                try? await Task.sleep(for: Self.updatedDuration)
                if !Task.isCancelled, updated == mark { updated = nil }
            }
            .onChange(of: isDeleted) { _, deleted in
                if deleted { announce("This event was deleted.", .high) }
            }
            .onChange(of: accessLost, initial: true) { was, lost in
                if lost, !was || isAccessLostLedger { announce("Halo can't see your calendar anymore.", .high) }
            }
    }
}

/// Maps an occurrence into `EventPopoverState`'s input (D13). Pure.
enum CalendarEventPopoverInput {
    static func make(
        _ event: CalendarOccurrence, detail: CalendarEventDetail?, deleted: Bool, router: (any CalendarLinkRouter)?,
        now: Date
    ) -> EventPopoverState.Input {
        var input = EventPopoverState.Input(start: event.start, end: event.end)
        input.isAllDay = event.isAllDay
        input.isCanceled = event.status == .canceled
        input.isDetached = event.isDetached
        input.isRepeating = event.recurrence != nil
        input.callProvider = event.callLinkHost.map(providerName)
        input.location = event.location
        input.locationIsCallLink = event.location.map(CallLinkHost.contains) ?? false
        input.hasURL = event.url != nil
        input.hasNotes = event.hasNotes
        input.hasAlerts = event.hasAlarms
        input.showAs = showAs(event.availability)
        if event.isInvitation {
            input.invitation =
                switch event.ownStatus {
                case .accepted: .accepted
                case .tentative: .tentative
                case .declined: .declined
                case .needsReply, .none: .needsReply
                }
            input.organizerName = detail?.organizerName
        } else {
            input.organizesWithInvitees = event.hasInvitees
        }
        input.readOnly = event.readOnlyReason.map {
            switch $0 {
            case .subscribed: .subscribed
            case .holidays: .holidays
            case .birthdays: .birthdays
            case .suggestions: .suggestions
            case .invitation: .invitation
            case .calendar: .calendar
            }
        }
        if deleted { input.live = .deleted }
        let callLink = CalendarEventActions.activeCallLink(for: event, now: now)
        input.served = EventPopoverState.Served(
            join: callLink.map { router?.availability(.join($0)).isShown ?? false } ?? false,
            copyLink: callLink.map { router?.availability(.copyLink($0)).isShown ?? false } ?? false,
            openInCalendar: router?.availability(.openInCalendar).isShown ?? false,
            openURL: event.url.map { router?.availability(.openURL($0)).isShown ?? false } ?? false)
        return input
    }

    /// Availability other than Busy (D13 row 8).
    static func showAs(_ availability: CalendarAvailability) -> String? {
        switch availability {
        case .free: "Free"
        case .tentative: "Tentative"
        case .unavailable: "Out of office"
        case .busy, .notSupported: nil
        }
    }

    /// The call provider's name for the "Video call · Zoom" line.
    static func providerName(_ host: String) -> String {
        switch host {
        case "zoom.us": "Zoom"
        case "meet.google.com": "Google Meet"
        case "teams.microsoft.com": "Microsoft Teams"
        case "webex.com": "Webex"
        default: host
        }
    }
}

private struct CalendarEventInvitees: View {
    let names: [String]
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let visible = expanded ? names[...] : names.prefix(5)
        ForEach(Array(visible.enumerated()), id: \.offset) { _, name in
            Text(verbatim: name)
        }
        if names.count > 5 {
            CalendarDetailActionButton(
                title: expanded ? "Show Fewer" : "and \(names.count - 5) more",
                help: expanded ? "Show fewer invitees" : "Show all invitees", isDisclosure: true, action: toggle
            )
            .fixedSize()
        }
    }
}

/// Neutral lines where a known row's text is still being read (D12 Sizing).
private struct CalendarDetailSkeleton: View {
    let lines: Int
    let increaseContrast: Bool

    var body: some View {
        let skeleton = PopoverStyle(increaseContrast: increaseContrast).skeleton
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<lines, id: \.self) { line in
                RoundedRectangle(cornerRadius: HaloTokens.Radius.sm)
                    .fill(skeleton.token.color.opacity(skeleton.opacity))
                    .frame(maxWidth: line == lines - 1 && lines > 1 ? 160 : .infinity)
                    .frame(height: HaloTokens.Typography.callout.lineHeight - HaloTokens.Spacing.xs)
                    .padding(.vertical, HaloTokens.Spacing.xxs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement()
        .accessibilityLabel("Loading")
    }
}

private struct CalendarEventNotes<Links: View>: View {
    let text: String
    /// Known for a popover, so its first frame already has the right height; nil measures the Day ledger.
    let fixedWidth: CGFloat?
    let expanded: Bool
    let toggle: () -> Void
    @ViewBuilder let links: () -> Links
    @State private var measuredWidth: CGFloat?

    var body: some View {
        let preview = (fixedWidth ?? measuredWidth).map {
            CalendarDictationExcerptLayout.text(text, width: $0, maxLines: 8)
        }
        let clipped = preview.map { $0 != text }
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text(verbatim: expanded ? text : (preview ?? text))
                .lineLimit(expanded ? nil : 8)
                .fixedSize(horizontal: false, vertical: true)
                // A new view per state: on the Xcode 27 canary the same Text kept the excerpt as its accessibility
                // value after Show More, so VoiceOver would read the cut notes.
                .id(expanded)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: { width in
                    if width > 0 { measuredWidth = width }
                }
            if clipped == true {
                CalendarDetailActionButton(
                    title: expanded ? "Show Less" : "Show More",
                    help: expanded ? "Show fewer lines of notes" : "Show the full notes", isDisclosure: true,
                    action: toggle
                )
                .fixedSize()
            }
            if expanded || clipped == false { links() }
        }
    }
}

enum CalendarEventMetadataRow: Equatable {
    case repeatRule(String)
    case calendar(String, CalendarColor)
    case alerts(String)
    case showAs(String)

    var label: String {
        switch self {
        case .repeatRule: "Repeat"
        case .calendar: "Calendar"
        case .alerts: "Alerts"
        case .showAs: "Show as"
        }
    }

    var value: String {
        switch self {
        case .repeatRule(let value), .calendar(let value, _), .alerts(let value), .showAs(let value): value
        }
    }

    static func rows(
        for event: CalendarOccurrence, calendarInfo: CalendarInfo?, alerts: String? = nil, calendar: Calendar
    ) -> [Self] {
        var rows: [Self] = []
        if let rule = event.recurrence {
            let text = RecurrenceSummary.text(rule, locale: calendar.locale ?? .current, timeZone: calendar.timeZone)
            rows.append(.repeatRule(text))
        }
        if let info = calendarInfo {
            let text: String
            switch info.kind {
            case .birthdays: text = "Birthdays"
            case .holidays: text = "Holidays"
            default:
                text = [info.title, info.accountTitle]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            }
            if !text.isEmpty { rows.append(.calendar(text, info.color)) }
        }
        if let alerts { rows.append(.alerts(alerts)) }
        if let showAs = CalendarEventPopoverInput.showAs(event.availability) { rows.append(.showAs(showAs)) }
        return rows
    }
}
