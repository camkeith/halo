import AppKit
import SwiftUI

/// Whether a ledger's table has keyboard focus in the key window, as `LedgerSelectionPainter` reads it from AppKit.
/// One per list or table; the rows read it so their words turn `onGraphite` exactly when the painter fills graphite.
@MainActor @Observable final class LedgerFocus {
    var isFocused = false
}

extension EnvironmentValues {
    /// The enclosing ledger's focus, set by `ledgerSelection()`.
    @Entry var ledgerFocus: LedgerFocus? = nil
    /// True on a selected row of a focused ledger: the row sits on graphite, so every line is `onGraphite`.
    @Entry var ledgerOnGraphite = false
    @Entry var ledgerSelected = false
}

extension View {
    /// Draws the list's or table's selection with Touchstone tokens instead of the system's grey (DESIGN.md Colors,
    /// Roles): the selection token when the ledger is not focused, graphite when it is, both inset and rounded, so
    /// Timeline, List, the results, Trash and Dictations select alike. Each row reports itself with
    /// `ledgerRow(selected:)`.
    func ledgerSelection(hoveredRow: Int? = nil, openRow: ((Int) -> Void)? = nil) -> some View {
        modifier(LedgerSelectionScope(hoveredRow: hoveredRow, openRow: openRow))
    }

    /// Adds a full-width click and hover for a mounted row while keeping native table selection.
    public func nativeTableRowAction(_ open: (@MainActor () -> Void)?) -> some View {
        background(
            LedgerSelectionAnchor(
                focus: nil, selected: false, hoveredRow: nil, openRow: nil, open: open, nativeSelection: true))
    }

    /// One row of a ledger: its words turn `onGraphite` on the focused selection, and it hands its table to the
    /// painter. `selected` is the row's own selection state.
    func ledgerRow(selected: Bool, open: (@MainActor () -> Void)? = nil) -> some View {
        modifier(LedgerRowModifier(selected: selected, open: open))
    }
}

private struct LedgerSelectionScope: ViewModifier {
    let hoveredRow: Int?
    let openRow: ((Int) -> Void)?
    @State private var focus = LedgerFocus()

    func body(content: Content) -> some View {
        content
            .environment(\.ledgerFocus, focus)
            .environment(\.ledgerHoveredRow, hoveredRow)
            .environment(\.ledgerOpenRow, openRow)
    }
}

private enum LedgerOpenRowKey: EnvironmentKey {
    static var defaultValue: ((Int) -> Void)? { nil }
}

extension EnvironmentValues {
    @Entry fileprivate var ledgerHoveredRow: Int? = nil
    fileprivate var ledgerOpenRow: ((Int) -> Void)? {
        get { self[LedgerOpenRowKey.self] }
        set { self[LedgerOpenRowKey.self] = newValue }
    }
}

private struct LedgerRowModifier: ViewModifier {
    let selected: Bool
    let open: (@MainActor () -> Void)?
    @Environment(\.ledgerFocus) private var focus
    @Environment(\.ledgerHoveredRow) private var hoveredRow
    @Environment(\.ledgerOpenRow) private var openRow

    func body(content: Content) -> some View {
        content
            .environment(\.ledgerOnGraphite, selected && (focus?.isFocused ?? false))
            .environment(\.ledgerSelected, selected)
            .background(
                LedgerSelectionAnchor(
                    focus: focus, selected: selected, hoveredRow: hoveredRow, openRow: openRow, open: open))
    }
}

/// A zero-size view inside a row that finds the row's `NSTableView` and hands it to the painter. It asks for a
/// repaint when it joins a window, when its row's selection changes and when the appearance changes.
private struct LedgerSelectionAnchor: NSViewRepresentable {
    let focus: LedgerFocus?
    let selected: Bool
    let hoveredRow: Int?
    let openRow: ((Int) -> Void)?
    let open: (@MainActor () -> Void)?

    var nativeSelection = false

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.nativeSelection = nativeSelection
        view.focus = focus
        view.hoveredRow = hoveredRow
        view.openRow = openRow
        view.open = open
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.focus = focus
        view.openRow = openRow
        view.open = open
        if view.selected != selected || view.hoveredRow != hoveredRow || openRow != nil || open != nil
            || nativeSelection
        {
            view.selected = selected
            view.hoveredRow = hoveredRow
            view.attach()
        }
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.open = nil
        view.openRow = nil
    }

    final class AnchorView: NSView {
        var nativeSelection = false
        weak var focus: LedgerFocus?
        var selected = false
        var hoveredRow: Int?
        var openRow: ((Int) -> Void)?
        var open: (@MainActor () -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            attach()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func attach() {
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            guard let table = view as? NSTableView else { return }
            LedgerSelectionPainter.attach(
                to: table, focus: focus, hoveredRow: hoveredRow, openRow: openRow, opensAnchoredRows: open != nil,
                nativeSelection: nativeSelection)
        }
    }
}

/// The end of a table's header over a scroll bar that always shows: the header's own `ground`, where the system's corner
/// is a white square.
final class LedgerTableCorner: NSView {
    override func draw(_ dirtyRect: NSRect) {
        HaloTokens.Color.ground.nsColor.setFill()
        // Not `dirtyRect`: it can reach past the view, over the whole table.
        bounds.fill()
    }
}

/// Paints one table's selection with tokens: it turns the system highlight off and puts an inset, rounded fill
/// under each selected row, graphite while the table has focus in the key window and the selection token otherwise.
/// It repaints on a selection, scroll, size, key-window or first-responder change, and whenever a row joins.
@MainActor final class LedgerSelectionPainter: NSObject {
    /// The fill's inset from each side of the row: 8 pt outside the 20 pt content inset, so the words keep air.
    static let horizontalInset = HaloTokens.Layout.contentInset - HaloTokens.Spacing.sm
    static let layerName = "halo.ledger.selection"

    private static let painters = NSMapTable<NSTableView, LedgerSelectionPainter>.weakToStrongObjects()

    static func attach(
        to table: NSTableView, focus: LedgerFocus?, hoveredRow: Int?, openRow: ((Int) -> Void)?,
        opensAnchoredRows: Bool, nativeSelection: Bool = false
    ) {
        let painter: LedgerSelectionPainter
        if let existing = painters.object(forKey: table) {
            painter = existing
        } else {
            painter = LedgerSelectionPainter(table: table, nativeSelection: nativeSelection)
            painters.setObject(painter, forKey: table)
        }
        if let focus { painter.focus = focus }
        painter.hoveredRow = hoveredRow
        painter.openRow = openRow
        if openRow != nil || opensAnchoredRows { painter.installClick() }
        painter.setNeedsRepaint()
    }

    private let nativeSelection: Bool
    private var hoverPointInWindow: NSPoint?
    private weak var table: NSTableView?
    private weak var focus: LedgerFocus?
    private weak var observedWindow: NSWindow?
    private var windowTokens: [NSObjectProtocol] = []
    private var tableTokens: [NSObjectProtocol] = []
    private var responderObservation: NSKeyValueObservation?
    private var repaintPending = false
    private var hoveredRow: Int?
    private var openRow: ((Int) -> Void)?
    private weak var tableTarget: AnyObject?
    private var tableAction: Selector?
    private var tableDoubleAction: Selector?

    private init(table: NSTableView, nativeSelection: Bool) {
        self.table = table
        self.nativeSelection = nativeSelection
        super.init()
        if table.headerView != nil { table.cornerView = LedgerTableCorner() }
        if nativeSelection {
            table.addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
                    owner: self, userInfo: nil))
        }
        let center = NotificationCenter.default
        let repaint: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.setNeedsRepaint() }
        }
        tableTokens.append(
            center.addObserver(
                forName: NSTableView.selectionDidChangeNotification, object: table, queue: .main, using: repaint))
        table.postsFrameChangedNotifications = true
        tableTokens.append(
            center.addObserver(forName: NSView.frameDidChangeNotification, object: table, queue: .main, using: repaint))
        if let clip = table.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            tableTokens.append(
                center.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clip, queue: .main, using: repaint))
        }
    }

    isolated deinit {
        for token in tableTokens + windowTokens { NotificationCenter.default.removeObserver(token) }
    }

    private func installClick() {
        guard let table else { return }
        let click = #selector(didClick(_:))
        let doubleClick = #selector(didDoubleClick(_:))
        guard table.target !== self || table.action != click || table.doubleAction != doubleClick else { return }
        if table.target !== self { tableTarget = table.target }
        if table.action != click { tableAction = table.action }
        if table.doubleAction != doubleClick { tableDoubleAction = table.doubleAction }
        table.target = self
        table.action = click
        table.doubleAction = doubleClick
    }

    @objc private func didClick(_ sender: NSTableView) {
        let clickedRow = sender.clickedRow
        let open = openRow
        let event = NSApp.currentEvent
        let openAnchoredRow =
            clickedRow >= 0 && open == nil
            ? sender.rowView(atRow: clickedRow, makeIfNecessary: false).flatMap(Self.rowAction(in:)) : nil
        if let tableAction { NSApp.sendAction(tableAction, to: tableTarget, from: sender) }
        guard let event,
            event.type == .leftMouseDown || event.type == .leftMouseUp,
            event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
            clickedRow >= 0
        else { return }
        open?(clickedRow)
        openAnchoredRow?()
    }

    static func rowAction(in view: NSView) -> (@MainActor () -> Void)? {
        guard !view.isHidden else { return nil }
        if let anchor = view as? LedgerSelectionAnchor.AnchorView { return anchor.open }
        for subview in view.subviews {
            if let open = rowAction(in: subview) { return open }
        }
        return nil
    }

    @objc private func didDoubleClick(_ sender: NSTableView) {
        if let tableDoubleAction { NSApp.sendAction(tableDoubleAction, to: tableTarget, from: sender) }
    }

    @objc(mouseEntered:) private func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    @objc(mouseMoved:) private func mouseMoved(with event: NSEvent) {
        guard let table else { return }
        let oldRow = hoverPointInWindow.map { table.row(at: table.convert($0, from: nil)) }
        hoverPointInWindow = event.locationInWindow
        if oldRow != table.row(at: table.convert(event.locationInWindow, from: nil)) { setNeedsRepaint() }
    }

    @objc(mouseExited:) private func mouseExited(with event: NSEvent) {
        hoverPointInWindow = nil
        setNeedsRepaint()
    }

    func setNeedsRepaint() {
        guard !repaintPending else { return }
        repaintPending = true
        Task { @MainActor [weak self] in self?.repaint() }
    }

    private func repaint() {
        repaintPending = false
        guard let table else { return }
        observe(table.window)
        if nativeSelection {
            let hovered = hoverPointInWindow.map { table.row(at: table.convert($0, from: nil)) }
            let active = table.window?.isKeyWindow == true
            table.enumerateAvailableRowViews { view, index in
                let highlight =
                    active && index == hovered && !table.isRowSelected(index) && Self.rowAction(in: view) != nil
                guard highlight || view.layer?.sublayers?.contains(where: { $0.name == Self.layerName }) == true else {
                    return
                }
                Self.paint(view, selected: false, focused: false, hovered: highlight)
            }
            return
        }
        if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
        let focused = Self.isFocused(table)
        if let focus, focus.isFocused != focused { focus.isFocused = focused }
        table.enumerateAvailableRowViews { rowView, row in
            Self.paint(
                rowView, selected: table.isRowSelected(row), focused: focused, hovered: row == hoveredRow,
                corners: Self.corners(
                    joinsAbove: row > 0 && table.isRowSelected(row - 1),
                    joinsBelow: row + 1 < table.numberOfRows && table.isRowSelected(row + 1)))
        }
    }

    /// The table, or a view inside it, is the first responder of the key window.
    private static func isFocused(_ table: NSTableView) -> Bool {
        guard let window = table.window, window.isKeyWindow,
            let responder = window.firstResponder as? NSView
        else { return false }
        return responder === table || responder.isDescendant(of: table)
    }

    private func observe(_ window: NSWindow?) {
        guard window !== observedWindow else { return }
        for token in windowTokens { NotificationCenter.default.removeObserver(token) }
        windowTokens = []
        responderObservation = nil
        observedWindow = window
        guard let window else { return }
        let repaint: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.setNeedsRepaint() }
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            windowTokens.append(center.addObserver(forName: name, object: window, queue: .main, using: repaint))
        }
        responderObservation = window.observe(\.firstResponder, options: []) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.setNeedsRepaint() }
        }
    }

    static let allCorners: CACornerMask = [
        .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
    ]

    /// A run of selected rows reads as one block: only its outer corners are round. The rows are flipped, so a fill's
    /// smallest y is its top.
    static func corners(joinsAbove: Bool, joinsBelow: Bool) -> CACornerMask {
        var corners = allCorners
        if joinsAbove { corners.subtract([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if joinsBelow { corners.subtract([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        return corners
    }

    /// Shows, sizes and colors the row's fill, or hides it. The fill sits below the row's cells. `corners` are the
    /// round ones of a selected row; a hovered row stands alone.
    static func paint(
        _ rowView: NSTableRowView, selected: Bool, focused: Bool, hovered: Bool = false,
        corners: CACornerMask = allCorners
    ) {
        rowView.wantsLayer = true
        guard let host = rowView.layer else { return }
        let existing = host.sublayers?.first { $0.name == layerName }
        guard selected || hovered || existing != nil else { return }
        let fill = existing ?? CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if existing == nil {
            fill.name = layerName
            fill.zPosition = -1
            fill.cornerCurve = .continuous
            fill.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            host.insertSublayer(fill, at: 0)
        }
        fill.isHidden = !selected && !hovered
        if selected || hovered {
            fill.frame = rowView.bounds.insetBy(dx: horizontalInset, dy: 0)
            fill.cornerRadius = HaloTokens.Radius.md
            fill.maskedCorners = selected ? corners : allCorners
            let token = selected && focused ? HaloTokens.Color.graphite : HaloTokens.Color.selection
            fill.opacity = selected ? 1 : 0.6
            var color: CGColor?
            rowView.effectiveAppearance.performAsCurrentDrawingAppearance { color = token.nsColor.cgColor }
            fill.backgroundColor = color
        }
        CATransaction.commit()
    }
}
