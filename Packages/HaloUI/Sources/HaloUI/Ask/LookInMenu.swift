import AppKit

/// One Look in row, precomputed by the App from `AskScope` (R2.6): the label, whether it shows checked, how many of
/// its items are chosen (a parent row, "Projects  2 ›") and its children (a submenu).
public struct LookInRowInput: Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var symbol: String?
    public var checked: Bool
    public var count: Int?
    public var children: [LookInRowInput]
    public var enabled: Bool

    public init(
        id: String, label: String, symbol: String? = nil, checked: Bool, count: Int? = nil,
        children: [LookInRowInput] = [], enabled: Bool = true
    ) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.checked = checked
        self.count = count
        self.children = children
        self.enabled = enabled
    }

    /// "Projects 2" for a parent row with chosen items.
    var parentTitle: String {
        guard let count, count > 0 else { return label }
        return "\(label)  \(count)"
    }
}

/// The whole checklist: sections split by separators, and the footer line.
public struct LookInMenuInput: Equatable, Sendable {
    public var title: String
    public var sections: [[LookInRowInput]]
    public var footer: String

    public init(
        title: String = "Look in", sections: [[LookInRowInput]],
        footer: String = "Pick several. Click a kind to leave it out; a project or folder narrows to it."
    ) {
        self.title = title
        self.sections = sections
        self.footer = footer
    }
}

/// The checklist's keys (R2.6), as a pure model: arrows move over the enabled rows, Space toggles and stays open,
/// Return toggles and closes, Esc closes. A click toggles and stays open.
public struct LookInMenuModel: Equatable, Sendable {
    public enum Key: Equatable, Sendable { case up, down, space, returnKey, escape }

    public enum Effect: Equatable, Sendable {
        case none
        case toggle(String)
        case toggleAndClose(String)
        case close
    }

    public var input: LookInMenuInput
    public private(set) var highlighted: String?

    public init(input: LookInMenuInput, highlighted: String? = nil) {
        self.input = input
        self.highlighted = highlighted
    }

    /// The rows the keys move over, in order: top-level rows that toggle (parent rows open their submenu instead).
    public var keyRows: [String] {
        input.sections.flatMap { $0 }.filter { $0.enabled && $0.children.isEmpty }.map(\.id)
    }

    public mutating func handle(_ key: Key) -> Effect {
        let rows = keyRows
        switch key {
        case .down, .up:
            guard !rows.isEmpty else { return .none }
            guard let current = highlighted, let index = rows.firstIndex(of: current) else {
                highlighted = key == .down ? rows.first : rows.last
                return .none
            }
            let next = key == .down ? min(index + 1, rows.count - 1) : max(index - 1, 0)
            highlighted = rows[next]
            return .none
        case .space:
            guard let id = highlighted, rows.contains(id) else { return .none }
            return .toggle(id)
        case .returnKey:
            guard let id = highlighted, rows.contains(id) else { return .close }
            return .toggleAndClose(id)
        case .escape:
            return .close
        }
    }

    /// A click on a row toggles it and keeps the menu open.
    public func click(_ id: String) -> Effect {
        let row = input.sections.flatMap { $0 }.first { $0.id == id }
        guard let row, row.enabled, row.children.isEmpty else { return .none }
        return .toggle(id)
    }

    /// Rows after the owner's toggles are applied by the App and the menu is refreshed in place.
    public mutating func refresh(_ input: LookInMenuInput) {
        self.input = input
    }
}

/// The Look in checklist as an `NSMenu` (composer spec D15, K4 kept custom views): every toggling row is a custom
/// view that handles its own click without closing the menu and reads as a checkbox; parent rows are native
/// submenus; Space toggles the highlighted row and stays open, Return toggles it and closes.
@MainActor public final class LookInMenu: NSObject, NSMenuDelegate {
    public let menu = NSMenu()
    private var model: LookInMenuModel
    private let onToggle: (String) -> LookInMenuInput?
    private var rowViews: [String: LookInRowView] = [:]
    private var keyMonitor: Any?

    /// `onToggle` applies the toggle and returns the rows as they now read, so the open menu updates in place.
    public init(input: LookInMenuInput, onToggle: @escaping (String) -> LookInMenuInput?) {
        model = LookInMenuModel(input: input)
        self.onToggle = onToggle
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        build(into: menu, sections: input.sections, header: input.title, footer: input.footer)
    }

    /// Opens the menu under a view and returns when it closes.
    public func popUp(below view: NSView) {
        let point = NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4)
        menu.popUp(positioning: nil, at: point, in: view)
    }

    private func build(into menu: NSMenu, sections: [[LookInRowInput]], header: String?, footer: String?) {
        if let header { menu.addItem(NSMenuItem.sectionHeader(title: header)) }
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for row in section { menu.addItem(item(for: row)) }
        }
        if let footer {
            menu.addItem(.separator())
            let item = NSMenuItem(title: footer, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
    }

    private func item(for row: LookInRowInput) -> NSMenuItem {
        if !row.children.isEmpty {
            let item = NSMenuItem(title: row.parentTitle, action: nil, keyEquivalent: "")
            if let symbol = row.symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            item.isEnabled = row.enabled
            let submenu = NSMenu(title: row.label)
            submenu.autoenablesItems = false
            submenu.delegate = self
            build(into: submenu, sections: [row.children], header: nil, footer: nil)
            item.submenu = submenu
            return item
        }
        let item = NSMenuItem(title: row.label, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = row.id
        item.isEnabled = row.enabled
        let view = LookInRowView(row: row) { [weak self] id in self?.toggle(id, close: false) }
        item.view = view
        rowViews[row.id] = view
        return item
    }

    /// Return on a highlighted row: the menu sends the item's action and closes.
    @objc private func choose(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        toggle(id, close: true)
    }

    private func toggle(_ id: String, close: Bool) {
        guard let updated = onToggle(id) else { return }
        model.refresh(updated)
        let rows = updated.sections.flatMap { $0 } + updated.sections.flatMap { $0 }.flatMap(\.children)
        for row in rows { rowViews[row.id]?.row = row }
        if close { menu.cancelTracking() }
    }

    // MARK: NSMenuDelegate

    public func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for view in rowViews.values { view.highlighted = view.enclosingMenuItem === item && item != nil }
    }

    public func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu, keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 49, let self else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let id = self.rowViews.first(where: { $0.value.highlighted })?.key else { return false }
                self.toggle(id, close: false)
                return true
            }
            return handled ? nil : event
        }
    }

    public func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu, let monitor = keyMonitor else { return }
        NSEvent.removeMonitor(monitor)
        keyMonitor = nil
    }
}

/// A checklist row: checkmark, symbol, label; reads as a checkbox and toggles on click without closing the menu.
final class LookInRowView: NSView {
    var row: LookInRowInput {
        didSet {
            needsDisplay = true
            setAccessibilityLabel(row.label)
        }
    }
    var highlighted = false {
        didSet { if highlighted != oldValue { needsDisplay = true } }
    }
    private let onToggle: (String) -> Void

    static let height: CGFloat = 24
    static let minWidth: CGFloat = 220

    init(row: LookInRowInput, onToggle: @escaping (String) -> Void) {
        self.row = row
        self.onToggle = onToggle
        let label = (row.label as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width
        let width = max(Self.minWidth, (52 + label + 24).rounded(.up))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(row.label)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityValue() -> Any? { row.checked ? 1 : 0 }

    override func accessibilityPerformPress() -> Bool {
        guard row.enabled else { return false }
        onToggle(row.id)
        return true
    }

    override func mouseUp(with event: NSEvent) {
        guard row.enabled else { return }
        onToggle(row.id)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = highlighted && row.enabled
        if active {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 4, yRadius: 4).fill()
        }
        let ink: NSColor =
            !row.enabled ? .disabledControlTextColor : active ? .selectedMenuItemTextColor : .labelColor
        let font = NSFont.menuFont(ofSize: 0)
        if row.checked {
            let check = NSAttributedString(string: "✓", attributes: [.font: font, .foregroundColor: ink])
            check.draw(at: NSPoint(x: 12, y: (bounds.height - check.size().height) / 2))
        }
        var x: CGFloat = 30
        if let symbol = row.symbol,
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        {
            let tinted = image.tinted(ink)
            tinted.draw(in: NSRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16))
            x += 22
        }
        let label = NSAttributedString(string: row.label, attributes: [.font: font, .foregroundColor: ink])
        label.draw(at: NSPoint(x: x, y: (bounds.height - label.size().height) / 2))
    }
}

extension NSImage {
    /// A template symbol drawn in one color, for custom menu row views that draw their own highlight.
    fileprivate func tinted(_ color: NSColor) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
