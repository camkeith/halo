import AppKit
import HaloNotes

/// The editing aids of `HaloTextView` in source mode (design D11): completion, slash commands,
/// the Format commands, link following and task boxes. Every change is one undoable edit
/// that inserts or removes Markdown only, so text around it keeps its provenance.
extension HaloTextView {
    // MARK: Edits

    /// Replaces each range with its string as one undoable edit, then selects `selection`
    /// (in the new text). Ranges must not overlap.
    @discardableResult
    func replace(_ edits: [(range: NSRange, text: String)], selecting selection: NSRange, actionName: String?) -> Bool {
        guard isEditable, !edits.isEmpty, let storage = textStorage else { return false }
        let sorted = edits.sorted { $0.range.location < $1.range.location }
        guard
            shouldChangeText(
                inRanges: sorted.map { NSValue(range: $0.range) }, replacementStrings: sorted.map(\.text))
        else { return false }
        breakUndoCoalescing()
        storage.beginEditing()
        for edit in sorted.reversed() {
            storage.replaceCharacters(
                in: edit.range, with: NSAttributedString(string: edit.text, attributes: typingAttributes))
        }
        storage.endEditing()
        setSelectedRange(selection)
        didChangeText()
        if let actionName { undoManager?.setActionName(actionName) }
        breakUndoCoalescing()
        return true
    }

    var sourceText: NSString { textStorage?.mutableString ?? "" }

    /// Where the block scanner may start for `offset`: the styler's block start, else the top.
    func scanStart(atOrBefore offset: Int) -> CompletionModel.ScanStart {
        sourceStyler?.scanStart(atOrBefore: offset) ?? (0, .initial)
    }

    func scannedBlock(containing offset: Int) -> BlockScanner.ScannedBlock? {
        let start = scanStart(atOrBefore: offset)
        return BlockScanner.scanBlock(containing: offset, in: sourceText, from: start.start, state: start.state)
    }

    // MARK: Completion (design D11)

    /// Re-reads the trigger at the caret. Typing may open the popover; other changes only
    /// refresh or close one that is open.
    func updateCompletion(openNew: Bool) {
        guard let completion else { return }
        let selection = selectedRange()
        guard isEditable, readingRenderer == nil, selection.length == 0, window != nil else {
            closeCompletion()
            return
        }
        guard openNew || completion.context != nil else { return }
        completion.update(
            text: sourceText, caret: selection.location, scanStart: scanStart(atOrBefore: selection.location))
        guard completion.isActive, let context = completion.context, let window else {
            closeCompletion()
            return
        }
        let screen = firstRect(
            forCharacterRange: NSRange(location: context.range.location, length: 0), actualRange: nil)
        completionPanel.show(completion, below: screen, in: window) { [weak self] index in
            self?.completion?.select(index)
            self?.applyCompletion(self?.completion?.accept())
        }
    }

    func closeCompletion() {
        completion?.close()
        completionPanel.hide()
    }

    /// Keys while the popover is open: arrows move, ⏎ inserts, ⇥ completes, ⎋ closes and
    /// keeps the text. Returns false for every other command.
    func handleCompletionCommand(_ selector: Selector) -> Bool {
        guard let completion, completion.isActive else { return false }
        switch selector {
        case #selector(moveUp(_:)):
            completion.moveSelection(by: -1)
            completionPanel.announce(completion.selectedRow)
        case #selector(moveDown(_:)):
            completion.moveSelection(by: 1)
            completionPanel.announce(completion.selectedRow)
        case #selector(insertNewline(_:)):
            applyCompletion(completion.accept())
        case #selector(insertTab(_:)):
            applyCompletion(completion.complete() ?? completion.accept())
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            closeCompletion()
        default:
            return false
        }
        return true
    }

    func applyCompletion(_ edit: CompletionEdit?) {
        guard let edit else { return }
        if let component = edit.component {
            // The `/query` stays as typed until the component is written (add-notes-live-editing D2).
            closeCompletion()
            insertComponent(component, placement: .replacing(query: edit.range))
            return
        }
        let caret = NSRange(location: edit.range.location + edit.caret, length: 0)
        replace([(edit.range, edit.text)], selecting: caret, actionName: nil)
        if let title = edit.createsNote { onCreateNote?(title) }
        if let command = edit.command { onSlashCommand?(command) }
        if edit.keepsOpen || edit.text.hasSuffix("[[") {
            updateCompletion(openNew: true)
        } else {
            closeCompletion()
        }
    }

    // MARK: Format commands (design D11)

    @objc public func formatBold(_ sender: Any?) { toggleWrap("**", actionName: "Bold") }
    @objc public func formatItalic(_ sender: Any?) { toggleWrap("*", actionName: "Italic") }
    @objc public func formatStrikethrough(_ sender: Any?) { toggleWrap("~~", actionName: "Strikethrough") }
    @objc public func formatHighlight(_ sender: Any?) { toggleWrap("==", actionName: "Highlight") }
    @objc public func formatInlineCode(_ sender: Any?) { toggleWrap("`", actionName: "Inline Code") }
    @objc public func formatHeading1(_ sender: Any?) { setHeading(1) }
    @objc public func formatHeading2(_ sender: Any?) { setHeading(2) }
    @objc public func formatHeading3(_ sender: Any?) { setHeading(3) }
    @objc public func formatChecklist(_ sender: Any?) { toggleChecklist() }

    /// Link… (⌘K) with a selection: `[[|selection]]` with the caret after `[[` and the link
    /// popover open, so the chosen note becomes `[[Target|selection]]`. With no selection the
    /// text view does not answer, so ⌘K reaches the library palette.
    @objc public func formatLink(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length > 0 else { return }
        let edits = [
            (NSRange(location: NSMaxRange(selection), length: 0), "]]"),
            (NSRange(location: selection.location, length: 0), "[[|"),
        ]
        guard replace(edits, selecting: NSRange(location: selection.location + 2, length: 0), actionName: "Link")
        else { return }
        updateCompletion(openNew: true)
    }

    static let formatActions: Set<Selector> = [
        #selector(formatBold(_:)), #selector(formatItalic(_:)), #selector(formatStrikethrough(_:)),
        #selector(formatHighlight(_:)), #selector(formatInlineCode(_:)), #selector(formatHeading1(_:)),
        #selector(formatHeading2(_:)), #selector(formatHeading3(_:)), #selector(formatChecklist(_:)),
    ]

    /// The selection, or the word at the caret, or an empty range at the caret.
    func wordRange(at caret: Int) -> NSRange {
        let text = sourceText
        func isWord(_ index: Int) -> Bool {
            guard index >= 0, index < text.length, let scalar = Unicode.Scalar(text.character(at: index)) else {
                return false
            }
            return scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_"
                || scalar == "'"
        }
        var start = caret
        var end = caret
        while isWord(start - 1) { start -= 1 }
        while isWord(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    func toggleWrap(_ marker: String, actionName: String) {
        let text = sourceText
        let length = (marker as NSString).length
        let selection = selectedRange()
        let target = selection.length > 0 ? selection : wordRange(at: selection.location)
        let starRun = marker.allSatisfy { $0 == "*" }
        func present(_ before: Int, _ after: Int) -> Bool {
            let count = min(before, after)
            if !starRun { return count >= 1 }
            return length == 1 ? count % 2 == 1 : count >= 2
        }
        func run(from index: Int, step: Int, limit: Int) -> Int {
            // Whole markers (or single stars) repeated from `index` in direction `step`.
            var count = 0
            var position = index
            while true {
                let probe = step < 0 ? position - length : position
                guard probe >= 0, probe + length <= limit,
                    text.substring(with: NSRange(location: probe, length: length)) == marker
                else { break }
                count += 1
                position += step * length
                if !starRun { break }
            }
            return starRun ? count * length : count
        }
        let end = NSMaxRange(target)
        // Markers just outside the target.
        let outsideBefore = run(from: target.location, step: -1, limit: text.length)
        let outsideAfter = run(from: end, step: 1, limit: text.length)
        if target.length > 0, present(outsideBefore, outsideAfter) {
            let edits = [
                (NSRange(location: end, length: length), ""),
                (NSRange(location: target.location - length, length: length), ""),
            ]
            replace(
                edits, selecting: NSRange(location: target.location - length, length: target.length),
                actionName: actionName)
            return
        }
        // Markers just inside a selection.
        if target.length >= 2 * length {
            let insideBefore = run(from: target.location, step: 1, limit: end)
            let insideAfter = run(from: end, step: -1, limit: end)
            if present(insideBefore, insideAfter) {
                let edits = [
                    (NSRange(location: end - length, length: length), ""),
                    (NSRange(location: target.location, length: length), ""),
                ]
                replace(
                    edits, selecting: NSRange(location: target.location, length: target.length - 2 * length),
                    actionName: actionName)
                return
            }
        }
        let edits = [
            (NSRange(location: end, length: 0), marker), (NSRange(location: target.location, length: 0), marker),
        ]
        let selected =
            target.length > 0
            ? NSRange(location: target.location + length, length: target.length)
            : NSRange(location: target.location + length, length: 0)
        replace(edits, selecting: selected, actionName: actionName)
    }

    /// The caret's line, without its line ending.
    func currentLine() -> NSRange {
        let text = sourceText
        var start = 0
        var end = 0
        var contentsEnd = 0
        text.getLineStart(
            &start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: selectedRange().location, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    /// Sets the line's `#` prefix; the same level again removes it.
    func setHeading(_ level: Int) {
        let line = currentLine()
        let content = sourceText.substring(with: line)
        let existing = content.prefixMatch(of: /^#{1,6}(?:[ \t]+|$)/).map { String($0.output) } ?? ""
        let existingLevel = existing.filter { $0 == "#" }.count
        let prefix = existingLevel == level ? "" : String(repeating: "#", count: level) + " "
        let delta = (prefix as NSString).length - (existing as NSString).length
        let selection = selectedRange()
        let caret = max(line.location, selection.location + delta)
        replace(
            [(NSRange(location: line.location, length: (existing as NSString).length), prefix)],
            selecting: NSRange(location: caret, length: selection.length), actionName: "Heading \(level)")
    }

    /// Adds `- [ ] ` after the indent (turning a bullet into a checkbox); a checklist line loses it.
    func toggleChecklist() {
        let line = currentLine()
        let content = sourceText.substring(with: line)
        let indent = (content.prefixMatch(of: /^[ \t]*/).map { String($0.output) } ?? "" as String) as NSString
        let rest = String(content.dropFirst(indent.length))
        let existing: String
        let replacement: String
        if let task = rest.prefixMatch(of: /^[-*+][ \t]+\[[ xX]\][ \t]?/) {
            existing = String(task.output)
            replacement = ""
        } else if let bullet = rest.prefixMatch(of: /^[-*+][ \t]+/) {
            existing = String(bullet.output)
            replacement = "- [ ] "
        } else {
            existing = ""
            replacement = "- [ ] "
        }
        let delta = (replacement as NSString).length - (existing as NSString).length
        let selection = selectedRange()
        let at = line.location + indent.length
        replace(
            [(NSRange(location: at, length: (existing as NSString).length), replacement)],
            selecting: NSRange(location: max(at, selection.location + delta), length: selection.length),
            actionName: "Checklist")
    }

    // MARK: Following links (design D5)

    /// The link at `offset` in source mode: a wikilink, embed, Markdown link, autolink or URL.
    /// `includingEnd` accepts the offset just after it (a caret at the link's end).
    public func link(at offset: Int, includingEnd: Bool = false) -> Link? {
        let text = sourceText
        guard offset >= 0, offset <= text.length, let block = scannedBlock(containing: offset) else { return nil }
        let kinds: Set<BlockScanner.InlineToken.Kind> = [.wikilink, .embed, .link, .autolink, .url]
        guard
            let token = BlockScanner.tokens(of: block, in: text).first(where: {
                kinds.contains($0.kind) && $0.range.location <= offset
                    && (offset < NSMaxRange($0.range) || (includingEnd && offset == NSMaxRange($0.range)))
            })
        else { return nil }
        if token.kind == .wikilink || token.kind == .embed {
            return BlockScanner.wikilink(at: token.range.location, in: text, inTableRow: block.kind == .tableRow)
        }
        guard var link = HaloMarkdown.parse(text.substring(with: token.range)).links.first else { return nil }
        link.range.location += token.range.location
        link.targetRange.location += token.range.location
        return link
    }

    /// The link a mouse-down follows: only with ⌘ held, only in source mode.
    func linkToFollow(for event: NSEvent) -> Link? {
        guard followLink != nil, readingRenderer == nil,
            event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        else { return nil }
        return link(at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)))
    }

    /// The pointing hand over a link only while ⌘ is held.
    func updateLinkCursor(commandHeld: Bool) {
        guard readingRenderer == nil, followLink != nil, commandHeld, let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point), link(at: characterIndexForInsertion(at: point)) != nil else { return }
        NSCursor.pointingHand.set()
    }

    // MARK: Task boxes (design D11)

    /// The offset of the `[` of the task box whose `[ ]` holds `offset`, outside code.
    func taskMarker(containing offset: Int) -> Int? {
        let text = sourceText
        guard offset >= 0, offset < text.length else { return nil }
        let lineRange = text.lineRange(for: NSRange(location: offset, length: 0))
        let line = text.substring(with: lineRange)
        guard let match = line.prefixMatch(of: /^[ \t>]*(?:[-*+]|[0-9]{1,9}[.)])[ \t]+(\[[ xX]\])/) else { return nil }
        let box = NSRange(match.output.1.startIndex..<match.output.1.endIndex, in: line)
        let location = lineRange.location + box.location
        guard offset >= location, offset < location + box.length,
            let block = scannedBlock(containing: offset), case .listItem = block.kind
        else { return nil }
        return location
    }

    /// Toggles the `[ ]` or `[x]` whose `[` is at `location`: one character, one Undo.
    @discardableResult
    public func toggleTask(markerAt location: Int) -> Bool {
        willInteract?()
        let text = sourceText
        guard location >= 0, location + 3 <= text.length else { return false }
        let box = text.substring(with: NSRange(location: location, length: 3))
        guard ["[ ]", "[x]", "[X]"].contains(box) else { return false }
        let mark = box == "[ ]" ? "x" : " "
        return replace(
            [(NSRange(location: location + 1, length: 1), mark)], selecting: selectedRange(),
            actionName: box == "[ ]" ? "Check Task" : "Uncheck Task")
    }
}
