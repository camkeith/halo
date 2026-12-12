import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// Presents Calendar details and overflow at their originating control.
@MainActor final class CalendarPopoverController: NSObject, NSPopoverDelegate {
    private let popover: NSPopover
    private var monitor: Any?
    private var onClose: (() -> Void)?
    private var afterClose: (() -> Void)?
    private var outsideClick: ((NSEvent) -> Bool)?
    private(set) var suppressesAnchorActivation = false
    var isKey: Bool { popover.isShown && popover.contentViewController?.view.window?.isKeyWindow == true }

    private final class KeyboardRoot<Content: View>: NSHostingView<Content> {
        override var acceptsFirstResponder: Bool { true }
        override func becomeFirstResponder() -> Bool { true }
    }

    init(popover: NSPopover = NSPopover()) {
        self.popover = popover
        super.init()
    }

    isolated deinit { stopMonitoring() }

    func show(
        beside anchor: NSView, reduceMotion: Bool, placementKind: AnchorKind = .block, content: some View,
        fitContent: Bool = false, keepOpeningDoubleClick: Bool = false,
        outsideClick: ((NSEvent) -> Bool)? = nil, afterClose: (() -> Void)? = nil,
        handleKey: ((NSEvent) -> Bool)? = nil,
        keyboardClose: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    )
        -> Bool
    {
        guard !popover.isShown, let window = anchor.window, !anchor.visibleRect.isEmpty else { return false }
        stopMonitoring()
        let width: CGFloat = placementKind == .header ? 280 : 320
        let placement = placement(for: anchor, in: window, width: width, kind: placementKind)
        let maxHeight = max(1, placement.maxHeight)
        let body = content.frame(width: width).frame(maxHeight: maxHeight)
        let height: CGFloat
        let host: NSViewController
        if keyboardClose != nil {
            let root = KeyboardRoot(rootView: body)
            height = fitContent ? ceil(root.fittingSize.height) : 360
            root.sizingOptions = []
            host = NSViewController()
            host.view = root
        } else {
            let hostingController = NSHostingController(rootView: body)
            height = fitContent ? ceil(hostingController.view.fittingSize.height) : 360
            hostingController.sizingOptions = []
            host = hostingController
        }
        popover.behavior = .applicationDefined
        popover.animates = !reduceMotion
        popover.delegate = self
        popover.contentViewController = host
        popover.contentSize = NSSize(width: width, height: min(max(1, height), maxHeight))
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
        if keyboardClose != nil, let child = host.view.window {
            child.makeKey()
            child.makeFirstResponder(host.view)
        }
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if handleKey != nil || keyboardClose != nil { mask.insert(.keyDown) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self, weak window, weak host] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard let root = host?.view, let child = root.window, event.window === child else { return event }
                if handleKey?(event) == true { return nil }
                if let keyboardClose, Self.handleDetailKey(event, in: child, root: root, close: keyboardClose) {
                    return nil
                }
                return event
            }
            if suppressesAnchorActivation {
                stopMonitoring()
            } else if let window, event.window === window {
                let hitAnchor = outsideClick?(event) == true
                if keepOpeningDoubleClick, hitAnchor, event.clickCount == 2 { return nil }
                suppressesAnchorActivation = hitAnchor
                close(immediately: placementKind == .header || suppressesAnchorActivation)
            }
            return event
        }
        return true
    }

    private static func handleDetailKey(_ event: NSEvent, in window: NSWindow, root: NSView, close: () -> Void)
        -> Bool
    {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        guard modifiers.isEmpty else { return false }
        if event.keyCode == 53 {
            close()
            return true
        }
        guard window.firstResponder === root else { return false }
        if event.keyCode == 49 {
            close()
            return true
        }
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        // The hosting view does not forward plain Return to its native button subtree.
        if let primary = primaryButton(in: root) { primary.performClick(nil) } else { close() }
        return true
    }

    private static func primaryButton(in view: NSView) -> NSButton? {
        guard !view.isHidden else { return nil }
        if let button = view as? NSButton, button.isEnabled, button.keyEquivalent == "\r" { return button }
        return view.subviews.lazy.compactMap { primaryButton(in: $0) }.first
    }

    func close(immediately: Bool = false) {
        if immediately { popover.animates = false }
        notifyClosed()
        popover.close()
    }

    func reposition(beside anchor: NSView, kind: AnchorKind = .block) {
        guard popover.isShown, let window = anchor.window, !anchor.visibleRect.isEmpty else { return }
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

/// Serializes Calendar popovers without waiting for a SwiftUI update to dismiss them.
@MainActor final class CalendarPopoverCoordinator {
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
    var isKey: Bool { presenter.isKey }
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
        guard let view = dictationAnchors[id]?.view, view.window != nil, !view.visibleRect.isEmpty else { return false }
        return dictation(id, in: model) != nil
    }

    func toggleDictation(_ id: String, in model: CalendarModel, calendar: Calendar) {
        if model.openPopover == .halo(.dictation, id) {
            presenter.close(immediately: true)
        } else if let item = dictation(id, in: model), let view = dictationAnchors[id]?.view {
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
        model.openPopover == nil && selectedWeekAnchor(in: model) != nil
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

    private func selectedWeekAnchor(in model: CalendarModel) -> (CalendarOccurrence, NSView)? {
        guard model.period.view == .week, model.service.access == .fullAccess,
            case .event(let key) = model.selection,
            let event = model.occurrences[key]
        else { return nil }
        let candidates =
            event.isAllDay
            ? weekAllDayAnchors[key]?.sorted { $0.key < $1.key }.map(\.value) ?? []
            : [weekAnchors[key]].compactMap { $0 }
        guard
            let anchor = candidates.compactMap(\.view).first(where: {
                $0.window != nil && !$0.bounds.intersection($0.visibleRect).isEmpty
            })
        else { return nil }
        return (event, anchor)
    }

    @discardableResult
    func openSelectedWeekEvent(in model: CalendarModel, calendar: Calendar, beforeOpen: () -> Void = {}) -> Bool {
        guard model.openPopover == nil, let (event, anchor) = selectedWeekAnchor(in: model) else { return false }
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
        // All of the initial rows are already in the occurrence when no extra detail is flagged.
        // Leave the existing presentation path alone for events whose optional rows still need a read.
        let fitContent = !event.hasNotes && !event.hasInvitees && !event.hasAlarms
        if fitContent { model.beginWeekPopover(for: event.key, router: router) }
        let content = CalendarEventPopoverView(
            model: model, source: .week(event.key), calendar: calendar, router: router, goThere: goToWeekEvent,
            currentTime: currentTime, focusRootOnOpen: period.view == .month, fitsInitialContent: fitContent
        ) { [weak self] in
            self?.presenter.close()
        }
        if presenter.show(
            beside: positioning, reduceMotion: model.reduceMotion, content: content, fitContent: fitContent,
            keepOpeningDoubleClick: period.view == .month || event.isAllDay,
            outsideClick: { [weak self] event in
                guard event.type == .leftMouseDown, let anchor = self?.eventAnchor else { return false }
                return anchor.bounds.intersection(anchor.visibleRect).contains(
                    anchor.convert(event.locationInWindow, from: nil))
            },
            afterClose: restoreFocus.map { restore in
                { [weak anchor, weak model] in
                    guard let window = anchor?.window, model?.period == period, model?.selection == target else {
                        return
                    }
                    window.makeKey()
                    restore()
                }
            },
            keyboardClose: period.view == .week
                ? { [weak self, weak window = anchor.window] in
                    guard let self else { return }
                    presenter.close(immediately: true)
                    guard let window, let weekGrid, weekGrid.window === window else { return }
                    window.makeKey()
                    window.makeFirstResponder(weekGrid)
                } : nil,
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
            if !fitContent { model.beginWeekPopover(for: event.key, router: router) }
        } else {
            positioning.removeFromSuperview()
            if fitContent, model.openPopover == target { model.openPopover = nil }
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
        ) {
            [weak self] in
            guard let self, dictationPositioning === positioning else { return }
            presenter.close(immediately: true)
        }
        if presenter.show(
            beside: positioning, reduceMotion: model.reduceMotion, placementKind: .gridItem, content: content,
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
        let close: () -> Void = { [weak self] in self?.presenter.close(immediately: true) }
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
            fitContent: true,
            handleKey: { [keyboardNavigation] event in
                rows.handle(event, keyboardNavigation: keyboardNavigation(), open: open)
            },
            keyboardClose: close,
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
        let content = CalendarOverflowView(
            day: day, rows: rows, span: span, model: model, calendar: calendar, router: router,
            currentTime: currentTime, openDay: navigate, choose: choose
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

    private var canCopy: Bool {
        model.openPopover == .halo(.dictation, id)
            && model.haloItems.contains(where: { $0.id == id && $0.kind == .dictation && $0.state == .ready })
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
                if item.state == .ready, let router,
                    case .shown(let help) = router.availability(.copyDictation(id))
                {
                    CalendarDetailActionButton(
                        title: copied ? "Copied" : "Copy", help: help,
                        copySymbol: copied ? "checkmark" : "doc.on.doc", action: copy
                    )
                    .fixedSize()
                }
                let action = CalendarAction.openDictation(id)
                if let router, case .shown(let help) = router.availability(action) {
                    CalendarDetailActionButton(title: "Open in Dictations", help: help, isPrimary: true) {
                        Task { @MainActor in
                            guard model.openPopover == .halo(.dictation, id),
                                model.haloItems.contains(where: { $0.id == id && $0.kind == .dictation })
                            else { return }
                            if await router.perform(action), model.openPopover == .halo(.dictation, id) { close() }
                        }
                    }
                    .fixedSize()
                }
            } else if isDeleted {
                Text("This dictation was deleted.")
                    .haloTextStyle(HaloTokens.Typography.callout)
            }
            if isDeleted {
                CalendarDetailActionButton(
                    title: "Close", help: "Close dictation details", isPrimary: true, focusOnMount: true, action: close
                )
                .fixedSize()
            } else {
                Button("Close", action: close)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HaloTokens.Spacing.lg)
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
        .onChange(of: isDeleted) { _, deleted in
            if deleted {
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
                try? await Task.sleep(for: LibraryWindowModel.copiedHold)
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

    var events: [CalendarOccurrence] {
        guard model.service.access == .fullAccess else { return [] }
        return keys.compactMap { model.occurrences[$0] }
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
    let openDay: (() -> Void)?
    let choose: (OccurrenceKey) -> Void
    let close: () -> Void
    @FocusState private var listFocused: Bool

    var body: some View {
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
                    currentTime: currentTime, focusRootOnOpen: true, close: back)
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

struct CalendarTimedEventInteraction: ViewModifier {
    let model: CalendarModel
    let event: CalendarOccurrence
    let calendar: Calendar
    let select: (CalendarObjectKey?) -> Void
    let popovers: CalendarPopoverCoordinator
    var beforeOpen: () -> Void = {}
    @State private var anchor = CalendarAnchor()

    func body(content: Content) -> some View {
        let target = CalendarObjectKey.event(event.key)
        content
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
                popovers.dismissEvent(at: anchor.view)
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
    var focusRootOnOpen = false
    var onEscape: (() -> Void)? = nil
    var fitsInitialContent = false
    let close: () -> Void
    @FocusState private var rootFocused: Bool
    @State private var copyConfirmation: UUID? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if model.service.access != .fullAccess {
                Text("Halo can't see your calendar anymore.")
                    .foregroundStyle(HaloTokens.Color.ink.color)
            } else if isDeleted {
                Text("This event was deleted.")
                    .foregroundStyle(HaloTokens.Color.ink.color)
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
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer(minLength: 0)
                if model.service.access != .fullAccess {
                    accessLostActions
                } else if isDeleted {
                    CalendarBannerButton(title: "Close", keyEquivalent: "\r", action: close)
                        .fixedSize()
                } else if movedEvent != nil, let goThere {
                    CalendarBannerButton(title: "Go There", keyEquivalent: "\r") {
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
                if let event = currentEvent, let action = joinAction(for: event), let router,
                    case .shown(let help) = router.availability(action)
                {
                    CalendarDetailActionButton(
                        title: "Join", help: help, isPrimary: event.start.timeIntervalSince(currentTime()) <= 600
                    ) {
                        Task { @MainActor in
                            guard let latest = liveEvent, latest.key == event.key, joinAction(for: latest) == action
                            else { return }
                            await router.perform(action)
                        }
                    }
                    .fixedSize()
                }
                if model.service.access == .fullAccess, !isDeleted {
                    Button("Close", action: close).buttonStyle(.plain)
                }
            }
        }
        .padding(HaloTokens.Spacing.lg)
        .focusable(focusRootOnOpen)
        .focused($rootFocused)
        .onAppear { if focusRootOnOpen { rootFocused = true } }
        .onExitCommand(perform: onEscape ?? close)
        .onChange(of: isWeekPopoverOpen) { _, shown in
            if !shown { close() }
        }
        .onChange(of: currentEvent?.key) { copyConfirmation = nil }
        .onChange(of: currentEvent?.callLinkURL) { copyConfirmation = nil }
        .task(id: copyConfirmation) { [confirmation = copyConfirmation] in
            guard let confirmation else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, copyConfirmation == confirmation { copyConfirmation = nil }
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
            CalendarBannerButton(title: "Close", action: close).fixedSize()
        } else {
            CalendarBannerButton(title: "Close", keyEquivalent: "\r", action: close).fixedSize()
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
            CalendarDetailActionButton(title: url.absoluteString, help: help) {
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
        if fitsInitialContent {
            ViewThatFits(in: .vertical) {
                detailRows(for: event)
                ScrollView { detailRows(for: event) }
            }
        } else {
            ScrollView { detailRows(for: event) }
        }
    }

    private func detailRows(for event: CalendarOccurrence) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            let dateStyle = Date.FormatStyle(date: .complete, calendar: calendar, timeZone: calendar.timeZone)
            Text(event.start.formatted(dateStyle))
            if event.isAllDay {
                Text("All day")
            } else if calendar.isDate(event.start, inSameDayAs: event.end) {
                Text("\(time(event.start)) to \(time(event.end))")
            } else {
                Text("\(time(event.start)) to \(event.end.formatted(dateStyle)), \(time(event.end))")
            }
            if let location = event.location, !location.isEmpty {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    Text("Location").foregroundStyle(detailLabelInk)
                    if let url = locationLink(for: event) {
                        browserLink(to: url, from: .location, for: event)
                    } else {
                        Text(verbatim: location)
                    }
                }
            }
            copyCallLink(for: event)
            eventMetadata(for: event)
            if let detail = model.presentedEventDetail, detail.key == event.key {
                if let organizer = detail.organizerName { Text("From \(organizer).") }
                if !detail.invitees.isEmpty {
                    Text("Invitees").foregroundStyle(detailLabelInk)
                    ForEach(Array(detail.invitees.enumerated()), id: \.offset) { _, invitee in
                        Text(invitee.displayName)
                    }
                }
            }
            if let url = event.url {
                Text("URL").foregroundStyle(detailLabelInk)
                browserLink(to: url, from: .url, for: event)
            }
            if let detail = model.presentedEventDetail, detail.key == event.key,
                let notes = detail.notes, !notes.isEmpty
            {
                Text(verbatim: notes)
                if isPresenting(event.key) {
                    ForEach(noteLinks(for: event.key), id: \.self) { url in
                        browserLink(to: url, from: .notes, for: event)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .haloTextStyle(HaloTokens.Typography.callout)
        .foregroundStyle(detailInk)
        .textSelection(.enabled)
    }

    private func eventMetadata(for event: CalendarOccurrence) -> some View {
        let info = model.service.calendars.first { $0.id == event.calendarID }
        let rows = CalendarEventMetadataRow.rows(for: event, calendarInfo: info, calendar: calendar)
        return ForEach(rows, id: \.label) { row in
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                Text(row.label)
                    .foregroundStyle(detailLabelInk)
                    .frame(width: 68, alignment: .leading)
                if case .calendar(_, let color) = row {
                    CalendarSwatchDot(swatch: CalendarBlockContent.swatch(color))
                }
                Text(verbatim: row.value)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(row.label), \(row.value)")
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
}

enum CalendarEventMetadataRow: Equatable {
    case repeatRule(String)
    case calendar(String, CalendarColor)

    var label: String {
        switch self {
        case .repeatRule: "Repeat"
        case .calendar: "Calendar"
        }
    }

    var value: String {
        switch self {
        case .repeatRule(let value), .calendar(let value, _): value
        }
    }

    static func rows(for event: CalendarOccurrence, calendarInfo: CalendarInfo?, calendar: Calendar) -> [Self] {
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
        return rows
    }
}

private struct CalendarDetailActionButton: NSViewRepresentable {
    let title: String
    let help: String
    var isPrimary = false
    var copySymbol: String?
    var focusOnMount = false
    let action: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let button: NSButton
        if focusOnMount {
            button = CalendarDeletedDictationCloseButton(
                title: title, target: context.coordinator, action: #selector(Coordinator.press))
        } else if copySymbol != nil {
            button = CalendarDictationCopyButton(
                title: title, target: context.coordinator, action: #selector(Coordinator.press))
        } else {
            button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
        }
        button.controlSize = .small
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        button.isBordered = isPrimary
        button.bezelColor = isPrimary ? HaloTokens.Color.graphite.nsColor : nil
        button.keyEquivalent = isPrimary ? "\r" : ""
        if let copySymbol {
            button.image = NSImage(systemSymbolName: copySymbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.keyEquivalent = "c"
            button.keyEquivalentModifierMask = .command
            button.setAccessibilityLabel(title)
        }
        button.toolTip = help
        button.setAccessibilityHelp(help)
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        var action: (() -> Void)?
        @objc func press() { action?() }
    }
}

private final class CalendarDeletedDictationCloseButton: NSButton {
    private var assignedFocus = false
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !assignedFocus, let window else { return }
        assignedFocus = window.makeFirstResponder(self)
    }
}

private final class CalendarDictationCopyButton: NSButton {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.windowNumber == window?.windowNumber else { return false }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c",
            let text = window?.firstResponder as? NSTextView, text.selectedRange().length > 0
        {
            return false
        }
        return super.performKeyEquivalent(with: event)
    }
}
