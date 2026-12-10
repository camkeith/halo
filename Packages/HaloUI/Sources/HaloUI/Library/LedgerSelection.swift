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
    func ledgerSelection() -> some View {
        modifier(LedgerSelectionScope())
    }

    /// One row of a ledger: its words turn `onGraphite` on the focused selection, and it hands its table to the
    /// painter. `selected` is the row's own selection state.
    func ledgerRow(selected: Bool) -> some View {
        modifier(LedgerRowModifier(selected: selected))
    }
}

private struct LedgerSelectionScope: ViewModifier {
    @State private var focus = LedgerFocus()

    func body(content: Content) -> some View {
        content.environment(\.ledgerFocus, focus)
    }
}

private struct LedgerRowModifier: ViewModifier {
    let selected: Bool
    @Environment(\.ledgerFocus) private var focus

    func body(content: Content) -> some View {
        content
            .environment(\.ledgerOnGraphite, selected && (focus?.isFocused ?? false))
            .environment(\.ledgerSelected, selected)
            .background(LedgerSelectionAnchor(focus: focus, selected: selected))
    }
}

/// A zero-size view inside a row that finds the row's `NSTableView` and hands it to the painter. It asks for a
/// repaint when it joins a window, when its row's selection changes and when the appearance changes.
private struct LedgerSelectionAnchor: NSViewRepresentable {
    let focus: LedgerFocus?
    let selected: Bool

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.focus = focus
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.focus = focus
        if view.selected != selected {
            view.selected = selected
            view.attach()
        }
    }

    final class AnchorView: NSView {
        weak var focus: LedgerFocus?
        var selected = false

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
            LedgerSelectionPainter.attach(to: table, focus: focus)
        }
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

    static func attach(to table: NSTableView, focus: LedgerFocus?) {
        let painter: LedgerSelectionPainter
        if let existing = painters.object(forKey: table) {
            painter = existing
        } else {
            painter = LedgerSelectionPainter(table: table)
            painters.setObject(painter, forKey: table)
        }
        if let focus { painter.focus = focus }
        painter.setNeedsRepaint()
    }

    private weak var table: NSTableView?
    private weak var focus: LedgerFocus?
    private weak var observedWindow: NSWindow?
    private var windowTokens: [NSObjectProtocol] = []
    private var tableTokens: [NSObjectProtocol] = []
    private var responderObservation: NSKeyValueObservation?
    private var repaintPending = false

    private init(table: NSTableView) {
        self.table = table
        super.init()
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

    func setNeedsRepaint() {
        guard !repaintPending else { return }
        repaintPending = true
        Task { @MainActor [weak self] in self?.repaint() }
    }

    private func repaint() {
        repaintPending = false
        guard let table else { return }
        observe(table.window)
        if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
        let focused = Self.isFocused(table)
        if let focus, focus.isFocused != focused { focus.isFocused = focused }
        table.enumerateAvailableRowViews { rowView, row in
            Self.paint(rowView, selected: table.isRowSelected(row), focused: focused)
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

    /// Shows, sizes and colors the row's fill, or hides it. The fill sits below the row's cells.
    static func paint(_ rowView: NSTableRowView, selected: Bool, focused: Bool) {
        rowView.wantsLayer = true
        guard let host = rowView.layer else { return }
        let existing = host.sublayers?.first { $0.name == layerName }
        guard selected || existing != nil else { return }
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
        fill.isHidden = !selected
        if selected {
            fill.frame = rowView.bounds.insetBy(dx: horizontalInset, dy: 0)
            fill.cornerRadius = HaloTokens.Radius.md
            let token = focused ? HaloTokens.Color.graphite : HaloTokens.Color.selection
            var color: CGColor?
            rowView.effectiveAppearance.performAsCurrentDrawingAppearance { color = token.nsColor.cgColor }
            fill.backgroundColor = color
        }
        CATransaction.commit()
    }
}
