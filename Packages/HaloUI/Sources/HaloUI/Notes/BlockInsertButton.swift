import AppKit
import HaloNotes

/// The block "+" in the note's leading gutter (add-notes-live-editing D2, D16): one 16 pt `plus` in a 20 pt target,
/// centered 28 pt left of the text container, beside the block at the pointer's height, or the caret's block while
/// the pointer is outside the text view. It is a view, never a character, so it changes no text. Its menu is the
/// catalog, placed after its block.
@MainActor final class BlockInsertButton: NSButton {
    /// The target's side.
    static let side: CGFloat = 20
    /// The glyph's point size.
    static let glyphSize: CGFloat = 16
    /// How far left of the text container's leading edge the target's center sits.
    static let centerOffset: CGFloat = 28
    /// The note column's leading gutter in front of the content inset (D16).
    static let gutter: CGFloat = 24
    static let label = "Insert block"

    /// The block the "+" stands beside.
    var block = NSRange(location: 0, length: 0)
    private(set) var isHovered = false
    var onHoverChange: (@MainActor (Bool) -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: Self.glyphSize, weight: .regular))
        wantsLayer = true
        layer?.cornerRadius = HaloTokens.Radius.md
        setAccessibilityLabel(Self.label)
        toolTip = Self.label
        isHidden = true
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        applyColors()
        onHoverChange?(hovered)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// ink-3 on ground at rest, ink-2 on the sunken hover fill (D16, `note_plus_nontext_3`).
    private func applyColors() {
        contentTintColor = (isHovered ? HaloTokens.Color.ink2 : HaloTokens.Color.ink3).nsColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered ? HaloTokens.Color.sunken.nsColor.cgColor : nil
        }
    }

    /// Out of the accessibility tree while hidden.
    override func isAccessibilityElement() -> Bool { !isHidden }
}

extension HaloTextView {
    /// Whether the "+" may show: an editable note in Source, not busy.
    var showsBlockPlus: Bool { isEditable && !isBusy && readingRenderer == nil && window != nil }

    /// Puts the "+" beside the block at `point` (view coordinates), or beside the caret's block when `point` is nil.
    /// While the pointer is over the "+" it keeps its block.
    func placeBlockPlus(pointer point: NSPoint?) {
        let button = blockPlus
        if button.superview !== self { addSubview(button) }
        guard showsBlockPlus, !blockPlusHiddenByTyping else {
            button.isHidden = true
            return
        }
        if let point, button.frame.contains(point), !button.isHidden { return }
        let text = string
        let offset: Int
        if let point {
            // Any x in the row, gutter included, reads the line at that height.
            offset = min(characterIndexForInsertion(at: point), (text as NSString).length)
        } else {
            offset = selectedRange().location
        }
        let block = BlockEdits.plusBlock(in: text, at: offset)
        guard let line = lineRect(at: block.location) else {
            button.isHidden = true
            return
        }
        button.block = block
        let side = BlockInsertButton.side
        button.frame = NSRect(
            x: textContainerOrigin.x - BlockInsertButton.centerOffset - side / 2, y: line.midY - side / 2, width: side,
            height: side)
        button.isHidden = false
    }

    /// The first line's rectangle at `offset` in view coordinates, read from the text layout.
    private func lineRect(at offset: Int) -> NSRect? {
        guard let window else { return nil }
        let screen = firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
        guard screen != .zero else { return nil }
        let local = convert(window.convertFromScreen(screen), from: nil)
        let height = max(local.height, font?.boundingRectForFont.height ?? 0)
        return NSRect(x: local.minX, y: local.minY, width: max(local.width, 1), height: height)
    }

    /// The "+"'s action: the catalog as a menu, placed after its block.
    @objc func showBlockPlusMenu(_ sender: Any?) {
        let button = blockPlus
        blockPlusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    /// The catalog, each item placed after the "+"'s block.
    func blockPlusMenu() -> NSMenu {
        let menu = NSMenu(title: BlockInsertButton.label)
        for item in NoteComponent.menuItems(placement: .after(block: blockPlus.block), target: self) {
            menu.addItem(item)
        }
        return menu
    }

    /// A keystroke hides the "+" until the pointer moves.
    func hideBlockPlusForTyping() {
        blockPlusHiddenByTyping = true
        blockPlus.isHidden = true
    }

    /// The pointer moved over the text view: the "+" shows again beside the block at its height.
    func blockPlusPointerMoved(_ event: NSEvent) {
        blockPlusHiddenByTyping = false
        placeBlockPlus(pointer: convert(event.locationInWindow, from: nil))
    }
}
