import AppKit
import HaloCore
import SwiftUI

/// Up or Down in the field, for message history (composer spec R2.5).
public enum AskHistoryDirection: Sendable, Equatable {
    case up, down
}

/// What the field tells its composer. The composer decides what each key means in its state (send, queue, finish a
/// dictation, the Esc ladder); the field only reports the keys it does not handle itself.
public struct AskComposerFieldActions {
    /// Return with no modifier and no marked text.
    public var onReturn: @MainActor () -> Void
    /// ⌘Return: send now.
    public var onCommandReturn: @MainActor () -> Void
    /// Esc with no marked text. The field never clears its text on Esc.
    public var onEscape: @MainActor () -> Void
    /// Up on the first visual line or Down on the last; returns true when history took the key.
    public var onHistory: @MainActor (AskHistoryDirection) -> Bool
    /// A paste the injected rule calls long; the field's text is left as it was.
    public var onLongPaste: @MainActor (String) -> Void
    /// Backspace at the start of an empty field; returns true when a card took focus (R2.7).
    public var onBackspaceAtStart: @MainActor () -> Bool
    /// Published from `becomeFirstResponder` and `resignFirstResponder`, so a reader never walks the responder
    /// chain (add-ask D13).
    public var onFocusChange: @MainActor (Bool) -> Void
    public var onFileDropTargeted: @MainActor (Bool) -> Void
    public var onFileDrop: (@MainActor ([URL]) -> Bool)?

    public init(
        onReturn: @escaping @MainActor () -> Void = {},
        onCommandReturn: @escaping @MainActor () -> Void = {},
        onEscape: @escaping @MainActor () -> Void = {},
        onHistory: @escaping @MainActor (AskHistoryDirection) -> Bool = { _ in false },
        onLongPaste: @escaping @MainActor (String) -> Void = { _ in },
        onBackspaceAtStart: @escaping @MainActor () -> Bool = { false },
        onFocusChange: @escaping @MainActor (Bool) -> Void = { _ in },
        onFileDropTargeted: @escaping @MainActor (Bool) -> Void = { _ in },
        onFileDrop: (@MainActor ([URL]) -> Bool)? = nil
    ) {
        self.onReturn = onReturn
        self.onCommandReturn = onCommandReturn
        self.onEscape = onEscape
        self.onHistory = onHistory
        self.onLongPaste = onLongPaste
        self.onBackspaceAtStart = onBackspaceAtStart
        self.onFocusChange = onFocusChange
        self.onFileDropTargeted = onFileDropTargeted
        self.onFileDrop = onFileDrop
    }
}

/// The imperative side of the field for its owner: dictated words land at the caret through `insertText` (no
/// pasteboard, no accessibility write, add-ask D13), and a recalled history entry replaces the text with the caret
/// at its start after Up and at its end after Down (R2.5).
@MainActor public final class AskComposerFieldHandle {
    weak var textView: AskComposerTextView?
    weak var thread: AskThreadView?

    public init() {}

    public func copyAnswerAction(in window: NSWindow) -> (() -> Void)? {
        guard let thread, thread.window === window, !thread.isHiddenOrHasHiddenAncestor else { return nil }
        return thread.copyAnswerAction(firstResponder: window.firstResponder)
    }

    public var isFocused: Bool { textView?.isFocused ?? false }
    public var window: NSWindow? { textView?.window }
    public var mountedFieldID: UUID? { textView?.dictationFieldID }

    /// The identity belongs to the mounted editor, not to the handle that can outlive it.
    public var dictationFieldID: UUID? {
        guard let view = textView, view.isFocused, view.isEditable else { return nil }
        return view.dictationFieldID
    }

    /// `origins` marks the parts of `text`. Without them it is of unknown origin, as for Paste Last Transcript.
    public func insertDictation(_ text: String, origins: [AskInputSpan] = [], into id: UUID) -> Bool {
        guard dictationFieldID == id, let view = textView, !view.hasMarkedText() else { return false }
        view.editing(as: .marked(origins)) {
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        return true
    }

    /// Inserts at the caret, replacing the selection, as typing would (undoable).
    public func insert(_ text: String) {
        textView?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Replaces the whole text, for history recall and draft restore.
    public func replace(with input: AskInput, caretAtStart: Bool) {
        guard let view = textView else { return }
        view.replaceAll(with: input.text, origins: input.origins)
        let caret = caretAtStart ? 0 : (input.text as NSString).length
        view.setSelectedRange(NSRange(location: caret, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
    }

    public func focus() {
        guard let view = textView else { return }
        view.window?.makeFirstResponder(view)
    }
}

/// The composer's text field (add-ask D11): a TextKit 2 `NSTextView` whose height comes from
/// `usageBoundsForTextContainer` in the same layout pass as the keystroke, so the composer grows upward a whole line
/// at a time and the caret never lags. Past the line cap it scrolls inside and follows the caret.
public struct AskComposerField: NSViewRepresentable {
    @Binding var text: String
    /// Where each part of `text` came from (add-agent-memory D4). The field writes it right after `text`.
    @Binding var origins: [AskInputSpan]
    var placeholder: String
    var shortPlaceholder: String?
    var maxLines: Int
    var menuOpen: Bool
    var dictating: Bool
    var increaseContrast: Bool
    var handle: AskComposerFieldHandle?
    var comparesUTF8Bytes: Bool
    var isLongPaste: (String) -> Bool
    var actions: AskComposerFieldActions

    public init(
        text: Binding<String>,
        origins: Binding<[AskInputSpan]> = .constant([]),
        placeholder: String,
        shortPlaceholder: String? = nil,
        maxLines: Int,
        menuOpen: Bool = false,
        dictating: Bool = false,
        increaseContrast: Bool = false,
        handle: AskComposerFieldHandle? = nil,
        comparesUTF8Bytes: Bool = false,
        isLongPaste: @escaping (String) -> Bool,
        actions: AskComposerFieldActions
    ) {
        _text = text
        _origins = origins
        self.placeholder = placeholder
        self.shortPlaceholder = shortPlaceholder
        self.maxLines = maxLines
        self.menuOpen = menuOpen
        self.dictating = dictating
        self.increaseContrast = increaseContrast
        self.handle = handle
        self.comparesUTF8Bytes = comparesUTF8Bytes
        self.isLongPaste = isLongPaste
        self.actions = actions
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, origins: $origins, comparesUTF8Bytes: comparesUTF8Bytes)
    }

    public func makeNSView(context: Context) -> AskComposerFieldView {
        let view = AskComposerFieldView()
        view.textView.delegate = context.coordinator
        view.textView.replaceAll(with: text, origins: origins)
        apply(to: view, context: context)
        return view
    }

    public func updateNSView(_ view: AskComposerFieldView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.origins = $origins
        context.coordinator.comparesUTF8Bytes = comparesUTF8Bytes
        if !context.coordinator.matches(view.textView.string, text) {
            view.textView.replaceAll(with: text, origins: origins)
            view.textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        } else if view.textView.origins != origins {
            view.textView.origins = origins
        }
        apply(to: view, context: context)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: AskComposerFieldView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.bounds.width
        return CGSize(width: width, height: nsView.fittingHeight(forWidth: width))
    }

    private func apply(to view: AskComposerFieldView, context: Context) {
        let field = view.textView
        field.maxLines = maxLines
        field.placeholder = placeholder
        field.shortPlaceholder = shortPlaceholder
        field.menuOpen = menuOpen
        field.dictating = dictating
        field.increaseContrast = increaseContrast
        field.isLongPaste = isLongPaste
        field.actions = actions
        handle?.textView = field
    }

    @MainActor public final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var origins: Binding<[AskInputSpan]>
        var comparesUTF8Bytes: Bool

        init(text: Binding<String>, origins: Binding<[AskInputSpan]>, comparesUTF8Bytes: Bool) {
            self.text = text
            self.origins = origins
            self.comparesUTF8Bytes = comparesUTF8Bytes
        }

        func matches(_ first: String, _ second: String) -> Bool {
            comparesUTF8Bytes ? first.utf8.elementsEqual(second.utf8) : first == second
        }

        public func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? AskComposerTextView else { return }
            if !matches(text.wrappedValue, view.string) { text.wrappedValue = view.string }
            if origins.wrappedValue != view.origins { origins.wrappedValue = view.origins }
            view.enclosingFieldView?.textHeightMayHaveChanged()
        }
    }
}

/// Hosts the scroll view; its height is the text's, capped at the line cap.
public final class AskComposerFieldView: NSView {
    let scrollView = NSScrollView()
    let textView = AskComposerTextView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = textView
        scrollView.automaticallyAdjustsContentInsets = false
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { nil }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight(forWidth: bounds.width))
    }

    public override func layout() {
        super.layout()
        scrollView.frame = bounds
        textView.minSize = NSSize(width: bounds.width, height: bounds.height)
        textView.frame.size.width = bounds.width
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// The field's height at this width: whole lines from TextKit 2 layout, at least one, at most the cap.
    public func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        CGFloat(min(textView.visualLineCount(forWidth: width), textView.maxLines)) * AskComposerTextView.lineHeight
    }

    func textHeightMayHaveChanged() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}

/// The text view itself. Keys it reports go to `actions`; everything else is a plain-text `NSTextView`.
public final class AskComposerTextView: NSTextView {
    /// SF Pro 14/20 (`reading-human`), the same as a sent bubble (R2.9).
    static let lineHeight: CGFloat = HaloTokens.Typography.readingHuman.lineHeight
    static let font = NSFont.systemFont(ofSize: HaloTokens.Typography.readingHuman.size)

    var maxLines = Int(HaloTokens.Layout.composerMaxLines)
    // A separate, click-through view can disappear even when TextKit redraws only edited glyphs.
    private final class Hint: NSTextField {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private let hint = Hint(labelWithString: "")
    var placeholder = "" { didSet { if placeholder != oldValue { updatePlaceholder() } } }
    /// Shown instead under the composer's narrow size class (R2.6), decided from this view's own width in the same
    /// layout pass, never by measuring after display.
    var shortPlaceholder: String? { didSet { if shortPlaceholder != oldValue { updatePlaceholder() } } }
    /// The field is the composer's width less its 16 pt insets, so the 440 pt composer threshold is 408 here.
    static let shortPlaceholderBelow: CGFloat = 440 - 2 * 16
    var menuOpen = false
    var dictating = false
    var increaseContrast = false { didSet { if increaseContrast != oldValue { updatePlaceholder() } } }
    var isLongPaste: (String) -> Bool = { _ in false }
    var actions = AskComposerFieldActions() {
        didSet {
            if (oldValue.onFileDrop == nil) != (actions.onFileDrop == nil) { updateDragTypeRegistration() }
        }
    }
    /// Where pastes read from; tests pass a private pasteboard so the owner's clipboard is never touched.
    var pasteboard: NSPasteboard = .general
    private(set) var isFocused = false
    let dictationFieldID = UUID()

    /// Where each part of the text came from (add-agent-memory D4). Every change of the text passes
    /// `textStorage(_:didProcessEditing:)`, and one that nothing here explains has no mark.
    fileprivate(set) var origins: [AskInputSpan] = []
    private var source = Source.unknown
    /// A key press without Command or Control is being handled.
    var isTyping = false
    private var previous = ""
    /// The marks of every state of this draft, by the text's hash, for Undo and Redo. One text that had two has the
    /// lower ones.
    private var states: [Int: [AskInputSpan]] = [:]

    enum Source {
        case unknown, outside
        /// The characters a key press puts in. Anything else that changes with them is unknown.
        case typed(String)
        case marked([AskInputSpan])
        /// A correction of the text it replaces, except for these words, which the correction brings from elsewhere.
        case correction(except: [String] = [])
        /// The whole text of a new draft.
        case draft([AskInputSpan])
    }

    var enclosingFieldView: AskComposerFieldView? {
        var view = superview
        while let current = view {
            if let field = current as? AskComposerFieldView { return field }
            view = current.superview
        }
        return nil
    }

    convenience init() {
        let storage = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        storage.addTextLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.textContainer = container
        self.init(frame: .zero, textContainer: container)
        configure()
    }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        isHorizontallyResizable = false
        isVerticallyResizable = true
        autoresizingMask = [.width]
        textContainerInset = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        font = Self.font
        textColor = HaloTokens.Color.ink.nsColor
        let paragraph = Self.paragraphStyle
        defaultParagraphStyle = paragraph
        typingAttributes = Self.attributes
        textStorage?.delegate = self
        hint.setAccessibilityElement(false)
        hint.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.lineHeight * 2)
        hint.autoresizingMask = [.width]
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping
        addSubview(hint)
        updatePlaceholder()
        setAccessibilityLabel("Ask Halo")
        setAccessibilityHelp("Return sends. Shift-Return adds a line.")
    }

    static var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        return style
    }

    /// Glyphs centered in the 20 pt line (a minimum line height alone sits them on its bottom).
    static var attributes: [NSAttributedString.Key: Any] {
        let natural = font.ascender - font.descender + font.leading
        return [
            .font: font,
            .foregroundColor: HaloTokens.Color.ink.nsColor,
            .paragraphStyle: paragraphStyle,
            .baselineOffset: ((lineHeight - natural) / 2).rounded(),
        ]
    }

    /// Sets the whole text with the field's attributes, without going through the undo stack.
    func replaceAll(with text: String, origins: [AskInputSpan] = []) {
        editing(as: .draft(origins)) {
            textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
        }
        typingAttributes = Self.attributes
        enclosingFieldView?.textHeightMayHaveChanged()
        updatePlaceholder()
    }

    // MARK: Origins

    func editing(as source: Source, _ change: () -> Void) {
        let outer = self.source
        self.source = source
        defer { self.source = outer }
        change()
    }

    /// The marks of what took the place of `old`.
    private func marks(of new: String, replacing old: Range<Int>) -> [AskInputSpan] {
        let whole = 0..<new.utf16.count
        switch source {
        case .draft(let origins), .marked(let origins): return origins
        case .outside: return whole.isEmpty ? [] : [AskInputSpan(whole, .outside)]
        case .correction(let others):
            return others.contains(where: new.contains) ? [] : origins.lowest(in: old, count: whole.count)
        case .typed(new) where !whole.isEmpty: return [AskInputSpan(whole, .typed)]
        case .typed, .unknown:
            let before = (previous as NSString).substring(with: NSRange(old))
            // In a text that was set as a whole, AppKit can report the unchanged rest together with the key's character.
            if case .typed(let key) = source, !key.isEmpty, new.hasPrefix(key) {
                let count = key.utf16.count
                let rest = (new as NSString).substring(from: count)
                if before.hasSuffix(rest) {
                    let kept = origins.part(old.upperBound - rest.utf16.count..<old.upperBound)
                    return [AskInputSpan(0..<count, .typed)] + kept.shifted(by: count)
                }
            }
            return Self.isRestyled(before, new) ? origins.lowest(in: old, count: whole.count) : []
        }
    }

    /// Curly quotes, long dashes and an accent on the same letter: whatever put them there, the words are the same.
    private static func isRestyled(_ old: String, _ new: String) -> Bool {
        func plain(_ text: String) -> String {
            var text = text.folding(options: .diacriticInsensitive, locale: nil)
            for (form, plain) in [
                ("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2014}", "--"),
                ("\u{2013}", "--"),
            ] { text = text.replacing(form, with: plain) }
            return text
        }
        return !old.isEmpty && plain(old) == plain(new)
    }

    fileprivate func textChanged(in range: NSRange, by delta: Int) {
        let text = string
        hint.isHidden = !text.isEmpty
        let old = range.location..<range.location + range.length - delta
        if case .draft = source { states = [:] }
        if undoManager?.isUndoing == true || undoManager?.isRedoing == true {
            origins = states[text.hashValue] ?? origins.replacing(old, count: range.length)
        } else {
            let new = marks(of: (text as NSString).substring(with: range), replacing: old)
            origins = origins.replacing(old, count: range.length, with: new)
            states[text.hashValue] = states[text.hashValue]?.lowered(by: origins) ?? origins
        }
        previous = text
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        guard case .unknown = source else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        // An input method commits what its keys composed, also when a candidate is clicked. Without one, a key press
        // puts in one character, and a longer text comes from a macro.
        let source: Source =
            isTyping && (hasMarkedText() || text.count == 1)
            ? .typed(text) : hasMarkedText() ? .correction() : .unknown
        editing(as: source) { super.insertText(string, replacementRange: replacementRange) }
    }

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        editing(as: isTyping ? .typed(text) : .unknown) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
    }

    public override func yank(_ sender: Any?) {
        editing(as: .marked([])) { super.yank(sender) }
    }

    /// Paste, drop and Services all read here.
    public override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        var isRead = false
        editing(as: .outside) { isRead = super.readSelection(from: board, type: type) }
        return isRead
    }

    /// The system's own fixes of quotes, dashes and spelling keep the mark of what they replace. A text replacement
    /// puts in words from a list, so it has none.
    public override func handleTextCheckingResults(
        _ results: [NSTextCheckingResult], forRange range: NSRange, types: NSTextCheckingTypes,
        options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int
    ) {
        let fixes: NSTextCheckingResult.CheckingType = [.quote, .dash, .spelling, .correction]
        let others = results.filter { !fixes.contains($0.resultType) }.compactMap(\.replacementString)
        editing(as: .correction(except: others)) {
            super.handleTextCheckingResults(
                results, forRange: range, types: types, options: options, orthography: orthography,
                wordCount: wordCount)
        }
    }

    // MARK: Layout

    private var laidOutHeight: CGFloat {
        guard let layout = textLayoutManager else { return 0 }
        layout.ensureLayout(for: layout.documentRange)
        return layout.usageBoundsForTextContainer.height
    }

    /// Visual lines at a width, from TextKit 2's usage bounds (wrapped lines count; an empty field is one line).
    func visualLineCount(forWidth width: CGFloat) -> Int {
        guard width > 0, width.isFinite, let container = textLayoutManager?.textContainer else { return 1 }
        let previous = container.size
        if previous.width != width {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        let height = laidOutHeight
        // A probe at another width (SwiftUI sizing) never leaves the field wrapped at that width.
        if previous.width > 0, previous.width != width { container.size = previous }
        return max(1, Int((height / Self.lineHeight).rounded(.up)))
    }

    /// The caret's vertical middle in container coordinates, or nil with a selection.
    private var caretMidY: CGFloat? {
        let selection = selectedRange()
        guard selection.length == 0, let layout = textLayoutManager,
            let storage = layout.textContentManager as? NSTextContentStorage
        else { return nil }
        layout.ensureLayout(for: layout.documentRange)
        guard let location = storage.location(layout.documentRange.location, offsetBy: selection.location),
            let range = NSTextRange(location: location, end: location)
        else { return nil }
        var mid: CGFloat?
        layout.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, rect, _, _ in
            mid = rect.midY
            return false
        }
        return mid
    }

    /// True when the field is empty or the caret (no selection) is on the first visual line.
    var caretIsOnFirstLine: Bool {
        if string.isEmpty { return selectedRange().length == 0 }
        guard let mid = caretMidY else { return false }
        return mid < Self.lineHeight
    }

    /// True when the field is empty or the caret (no selection) is on the last visual line.
    var caretIsOnLastLine: Bool {
        if string.isEmpty { return selectedRange().length == 0 }
        guard let mid = caretMidY else { return false }
        return mid > max(laidOutHeight, Self.lineHeight) - Self.lineHeight
    }

    // MARK: Keys

    private enum Key {
        static let returnKey: UInt16 = 36
        static let enter: UInt16 = 76
        static let escape: UInt16 = 53
        static let up: UInt16 = 126
        static let down: UInt16 = 125
        static let backspace: UInt16 = 51
    }

    public override func keyDown(with event: NSEvent) {
        isTyping = event.modifierFlags.isDisjoint(with: [.command, .control])
        defer { isTyping = false }
        handleKey(event)
    }

    private func handleKey(_ event: NSEvent) {
        // An input method composing text owns every key until it commits (R2.5, composer spec 8.1).
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        switch event.keyCode {
        case Key.returnKey, Key.enter:
            if modifiers.isEmpty {
                actions.onReturn()
                return
            }
            if modifiers == .command {
                actions.onCommandReturn()
                return
            }
            if modifiers == .shift || modifiers == .option {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
        case Key.escape where modifiers.isEmpty:
            actions.onEscape()
            return
        case Key.up where modifiers.isEmpty:
            if historyKeysAllowed, caretIsOnFirstLine, actions.onHistory(.up) { return }
        case Key.down where modifiers.isEmpty:
            if historyKeysAllowed, caretIsOnLastLine, actions.onHistory(.down) { return }
        case Key.backspace where modifiers.isEmpty:
            if string.isEmpty, actions.onBackspaceAtStart() { return }
        default:
            break
        }
        super.keyDown(with: event)
    }

    /// History yields to an open menu or picker and to dictation (R2.5).
    private var historyKeysAllowed: Bool { !menuOpen && !dictating && !hasMarkedText() }

    public override func cancelOperation(_ sender: Any?) {
        if !hasMarkedText() { actions.onEscape() }
    }

    /// Tab moves between the field and the controls; ⌥Tab still types a tab (composer spec 8.1).
    public override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(nil)
    }

    public override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(nil)
    }

    // MARK: Paste

    public override func paste(_ sender: Any?) {
        if let text = pasteboard.string(forType: .string), isLongPaste(text) {
            actions.onLongPaste(text)
            return
        }
        _ = readSelection(from: pasteboard)
    }

    public override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    public override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    // MARK: Drop

    public override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        let types = super.acceptableDragTypes
        return actions.onFileDrop == nil || types.contains(.fileURL) ? types : types + [.fileURL]
    }

    private func isFileDrop(_ sender: any NSDraggingInfo) -> Bool {
        actions.onFileDrop != nil && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isFileDrop(sender) else { return super.draggingEntered(sender) }
        let canCopy = sender.draggingSourceOperationMask.contains(.copy)
        actions.onFileDropTargeted(canCopy)
        return canCopy ? .copy : []
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isFileDrop(sender) ? draggingEntered(sender) : super.draggingUpdated(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        actions.onFileDropTargeted(false)
        if let sender, isFileDrop(sender) { return }
        super.draggingExited(sender)
    }

    public override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isFileDrop(sender) ? sender.draggingSourceOperationMask.contains(.copy) : super.prepareForDragOperation(sender)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isFileDrop(sender) else { return super.performDragOperation(sender) }
        actions.onFileDropTargeted(false)
        guard sender.draggingSourceOperationMask.contains(.copy) else { return false }
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return actions.onFileDrop?(urls as? [URL] ?? []) ?? false
    }

    // MARK: Focus

    public override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { setFocused(true) }
        return became
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { setFocused(false) }
        return resigned
    }

    private func setFocused(_ focused: Bool) {
        guard focused != isFocused else { return }
        isFocused = focused
        actions.onFocusChange(focused)
    }

    // MARK: Placeholder

    /// The placeholder this width shows.
    var visiblePlaceholder: String {
        if let shortPlaceholder, bounds.width > 0, bounds.width < Self.shortPlaceholderBelow { return shortPlaceholder }
        return placeholder
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let crossed = (frame.width < Self.shortPlaceholderBelow) != (newSize.width < Self.shortPlaceholderBelow)
        super.setFrameSize(newSize)
        if crossed { updatePlaceholder() }
    }

    private func updatePlaceholder() {
        hint.isHidden = !string.isEmpty
        var attributes = Self.attributes
        let token = increaseContrast ? HaloTokens.Color.ink : HaloTokens.Color.ink2
        attributes[.foregroundColor] = token.nsColor
        hint.attributedStringValue = NSAttributedString(string: visiblePlaceholder, attributes: attributes)
    }

    public override func accessibilityPlaceholderValue() -> String? { visiblePlaceholder }
}

extension AskComposerTextView: @preconcurrency NSTextStorageDelegate {
    public func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range: NSRange,
        changeInLength delta: Int
    ) {
        if editedMask.contains(.editedCharacters) { textChanged(in: range, by: delta) }
    }
}
