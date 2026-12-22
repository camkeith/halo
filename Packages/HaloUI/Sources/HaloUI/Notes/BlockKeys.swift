import AppKit
import HaloNotes

/// Changing a block's kind and the list and quote keys (add-notes-live-editing D3, D4): Format's block items, the
/// context menu's Insert and Turn Into, and Return, Tab, Shift-Tab and Backspace in lists and quotes. Each writes
/// Markdown through `replace(_:selecting:actionName:)` as one Undo.
extension HaloTextView {
    // MARK: Format and Turn Into (design D3)

    @objc public func formatBodyText(_ sender: Any?) { turnInto(.bodyText) }
    @objc public func formatBulletedList(_ sender: Any?) { turnInto(.bulletedList) }
    @objc public func formatNumberedList(_ sender: Any?) { turnInto(.numberedList) }
    @objc public func formatQuote(_ sender: Any?) { turnInto(.quote) }
    @objc public func formatCallout(_ sender: Any?) { turnInto(.callout) }
    @objc public func formatCodeBlock(_ sender: Any?) { turnInto(.codeBlock) }
    @objc public func formatIndent(_ sender: Any?) {
        _ = applyKey(BlockEdits.indent(in: string, selection: selectedRange()), name: "Indent")
    }
    @objc public func formatOutdent(_ sender: Any?) {
        _ = applyKey(BlockEdits.outdent(in: string, selection: selectedRange()), name: "Outdent")
    }

    /// The block kinds Format and Turn Into offer, in menu order, with their actions.
    static let turnIntoItems: [(component: NoteComponent, action: Selector)] = [
        (.bodyText, #selector(formatBodyText(_:))), (.heading1, #selector(formatHeading1(_:))),
        (.heading2, #selector(formatHeading2(_:))), (.heading3, #selector(formatHeading3(_:))),
        (.bulletedList, #selector(formatBulletedList(_:))), (.numberedList, #selector(formatNumberedList(_:))),
        (.checklist, #selector(formatChecklist(_:))), (.quote, #selector(formatQuote(_:))),
        (.callout, #selector(formatCallout(_:))), (.codeBlock, #selector(formatCodeBlock(_:))),
    ]

    static let turnIntoActions = Set(turnIntoItems.map(\.action))

    /// Whether Format's block item or Turn Into for `component` acts here: an editable note in Source, where the
    /// change would rewrite no properties, table, HTML or nested code and misread no line below (design D3).
    func canTurnInto(_ component: NoteComponent) -> Bool {
        guard isEditable, readingRenderer == nil, !hasMarkedText() else { return false }
        return turnIntoRefusal(component) == nil
    }

    /// Why `BlockEdits` refuses `component` on the selection, or nil. A menu asks for ten kinds, twice each, so the
    /// check and its answers are kept while the text and the selection are the same.
    private func turnIntoRefusal(_ component: NoteComponent) -> BlockEdits.TurnIntoRefusal? {
        let text = string
        let selection = selectedRange()
        if turnIntoAnswers?.text != text || turnIntoAnswers?.selection != selection {
            turnIntoAnswers = TurnIntoAnswers(
                text: text, selection: selection, check: BlockEdits.TurnIntoCheck(in: text, selection: selection))
        }
        if let known = turnIntoAnswers?.refusals[component] { return known }
        let kind: BlockEdits.Component? =
            switch component {
            case .callout: .callout(type: "note")
            case .codeBlock: .codeBlock(language: "")
            default: component.blockComponent(nil)
            }
        let refusal = kind.flatMap { turnIntoAnswers?.check.refusal(for: $0) }
        turnIntoAnswers?.refusals.updateValue(refusal, forKey: component)
        return refusal
    }

    /// One text and selection's Turn Into answers.
    struct TurnIntoAnswers {
        var text: String
        var selection: NSRange
        var check: BlockEdits.TurnIntoCheck
        var refusals: [NoteComponent: BlockEdits.TurnIntoRefusal?] = [:]
    }

    /// Help for an Insert item in the Reading view, where nothing is inserted.
    public static let switchToSourceToAdd = "Switch to Source to add this."
    /// Help for a Format block item or Turn Into in the Reading view.
    public static let switchToSourceToChange = "Switch to Source to change this."
    /// Help for an Insert or Format item while an input method composes (add-notes-live-editing D4).
    public static let finishComposingFirst = "Finish the text you're composing first."
    /// Help for Link… with nothing selected.
    public static let selectWordsToLink = "Select the words to link."
    /// Help for Edit Link… with the caret outside a link.
    public static let caretInLinkToEdit = "Put the caret in a link to edit it."

    /// Why Format's block item or Turn Into for `component` is off where the caret is, or nil where it acts
    /// (design D3).
    func turnIntoHelp(_ component: NoteComponent) -> String? {
        if readingRenderer != nil { return Self.switchToSourceToChange }
        guard isEditable else { return nil }
        if hasMarkedText() { return Self.finishComposingFirst }
        switch turnIntoRefusal(component) {
        case .table?: return "Move out of the table to change this block."
        case .frontMatter?: return "Move out of the properties to change this block."
        case .html?: return "Halo keeps HTML as you wrote it, so it doesn't change this block."
        case .nestedCode?:
            return "Halo keeps code in a quote, callout or list as you wrote it, so it doesn't change this block."
        case .unevenIndent?:
            return "Halo keeps lines indented with a tab as you wrote them, so it doesn't change this block."
        case .innerItem?:
            return "Halo keeps the lines under an item in a quote or list as you wrote them, "
                + "so it doesn't change this block."
        case .linesBelow?:
            return "The lines below would read differently after this change. Outdent them first."
        case nil: return nil
        }
    }

    /// Why Link… is off where the selection is, or nil where it acts.
    var linkHelp: (tooltip: String, accessibility: String)? {
        if readingRenderer != nil { return (Self.switchToSourceToAdd, Self.switchToSourceToAdd) }
        guard isEditable else { return nil }
        if hasMarkedText() { return (Self.finishComposingFirst, Self.finishComposingFirst) }
        if let why = NoteComponent.link.unavailableHelp(
            in: BlockEdits.region(in: string, selection: selectedRange()), plusListsIt: false)
        {
            return why
        }
        return selectedRange().length == 0 ? (Self.selectWordsToLink, Self.selectWordsToLink) : nil
    }

    /// Why Edit Link… is off, or nil where it acts.
    var editLinkHelp: String? {
        if readingRenderer != nil { return Self.switchToSourceToChange }
        guard isEditable else { return nil }
        if hasMarkedText() { return Self.finishComposingFirst }
        return editableLink() == nil ? Self.caretInLinkToEdit : nil
    }

    /// Why an inline style, Indent or Outdent is off, or nil where it acts.
    var formatHelp: String? {
        if readingRenderer != nil { return Self.switchToSourceToChange }
        guard isEditable else { return nil }
        return hasMarkedText() ? Self.finishComposingFirst : nil
    }

    /// Turns the selected blocks into `component`'s kind. Callout asks its type (on a callout, a new type) and Code
    /// Block its language first, except on a fenced code block, which Code Block makes body text again.
    func turnInto(_ component: NoteComponent) {
        if hasMarkedText() {
            beep()
            return
        }
        guard canTurnInto(component) else { return }
        let inFence = component == .codeBlock && BlockEdits.touchesFencedCode(in: string, selection: selectedRange())
        guard let chooser = component.chooser, !inFence else {
            applyTurnInto(component, choice: inFence ? .codeBlock(language: "") : nil)
            return
        }
        let before = string
        let selection = selectedRange()
        let present = presentChooser ?? { [weak self] in self?.presentDefaultChooser($0, anchor: $1, done: $2) }
        present(chooser, selection) { [weak self] choice in
            guard let self, self.string == before else { return }
            self.setSelectedRange(selection)
            if let choice { self.applyTurnInto(component, choice: choice) }
        }
    }

    private func applyTurnInto(_ component: NoteComponent, choice: ComponentChoice?) {
        let kind: BlockEdits.Component? =
            switch (component, choice) {
            case (.callout, .callout(let type)?): .callout(type: type)
            case (.codeBlock, .codeBlock(let language)?): .codeBlock(language: language)
            case (.callout, _), (.codeBlock, _): nil
            default: component.blockComponent(nil)
            }
        guard let kind, let edit = BlockEdits.turnInto(kind, in: string, selection: selectedRange()) else { return }
        replace(edit.replacements, selecting: edit.selection, actionName: component.plainTitle)
    }

    // MARK: List and quote keys (design D4)

    /// Return, Tab, Shift-Tab and Backspace in lists and quotes, in Source. Nothing acts while marked text is
    /// composing or the completion popover is open, and `BlockEdits` leaves code blocks and front matter alone.
    func handleBlockKey(_ selector: Selector) -> Bool {
        guard isEditable, readingRenderer == nil, !hasMarkedText(), completion?.isActive != true else {
            return false
        }
        let text = string
        let selection = selectedRange()
        switch selector {
        case #selector(insertNewline(_:)):
            guard let edit = BlockEdits.returnKey(in: text, selection: selection) else { return false }
            return applyKey(edit.change.isEmpty ? .refuse : .edit(edit), name: nil)
        case #selector(insertTab(_:)):
            return applyKey(BlockEdits.indent(in: text, selection: selection), name: nil)
        case #selector(insertBacktab(_:)):
            return applyKey(BlockEdits.outdent(in: text, selection: selection), name: nil)
        case #selector(deleteBackward(_:)):
            guard let edit = BlockEdits.backspace(in: text, selection: selection) else { return false }
            return replace(edit.replacements, selecting: edit.selection, actionName: nil)
        default:
            return false
        }
    }

    /// Makes a key's edit, or beeps and changes nothing when there is nowhere to indent or outdent to, or when code
    /// under the item would read differently.
    private func applyKey(_ result: BlockEdits.KeyResult, name: String?) -> Bool {
        switch result {
        case .edit(let edit):
            return replace(edit.replacements, selecting: edit.selection, actionName: name)
        case .refuse:
            beep()
            return true
        case .notApplicable:
            return false
        }
    }

    /// The system beep; tests replace it to count.
    func beep() { (beepHook ?? NSSound.beep)() }

    // MARK: Context menu (design D2)

    /// Insert (the catalog at the caret) and Turn Into (design D3), ahead of the text items. A disabled Insert item
    /// says why in its tooltip and accessibility help (design D2 "Where a block can go").
    func componentMenuItems() -> [NSMenuItem] {
        guard isEditable, readingRenderer == nil else { return [] }
        let region = BlockEdits.region(in: string, selection: selectedRange())
        let insert = NSMenuItem(title: "Insert", action: nil, keyEquivalent: "")
        let insertMenu = NSMenu(title: "Insert")
        for item in NoteComponent.menuItems(placement: .atCaret, target: self) {
            if let request = item.representedObject as? NoteComponentRequest,
                let why = request.component.unavailableHelp(in: region, plusListsIt: true)
            {
                item.toolTip = why.tooltip
                item.setAccessibilityHelp(why.accessibility)
            }
            insertMenu.addItem(item)
        }
        insert.submenu = insertMenu
        let turn = NSMenuItem(title: "Turn Into", action: nil, keyEquivalent: "")
        let turnMenu = NSMenu(title: "Turn Into")
        for (component, action) in Self.turnIntoItems {
            let item = NSMenuItem(title: component.menuTitle, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: component.symbol, accessibilityDescription: nil)
            turnMenu.addItem(item)
        }
        turn.submenu = turnMenu
        return [insert, turn]
    }
}

extension NoteComponent {
    /// Why this item is off in `region` (design D2), or nil when it is on there: the tooltip names the "+" only for
    /// an item the "+" lists; the accessibility help is the first sentence alone.
    public func unavailableHelp(in region: BlockEdits.Region, plusListsIt: Bool) -> (
        tooltip: String, accessibility: String
    )? {
        guard !isAvailable(in: region) else { return nil }
        return Self.unavailableHelp(in: region, plusListsIt: plusListsIt)
    }

    /// The design D2 help for an item that is off in `region`.
    public static func unavailableHelp(in region: BlockEdits.Region, plusListsIt: Bool) -> (
        tooltip: String, accessibility: String
    )? {
        let place: String
        switch region {
        case .body: return nil
        case .table: place = "table"
        case .codeBlock: place = "code block"
        case .frontMatter: place = "properties"
        }
        let first = "Move out of the \(place) to add this."
        let tooltip = plusListsIt ? first + " The + beside the \(place) adds it after the \(place)." : first
        return (tooltip, first)
    }
}
