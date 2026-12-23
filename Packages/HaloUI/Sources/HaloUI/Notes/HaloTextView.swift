import AppKit
import HaloCore
import HaloNotes
import os

/// The one text view for notes (design D5): TextKit 2 only, plain Markdown kept byte for
/// byte, private by default, every character carrying its provenance (`.haloTaint`).
public final class HaloTextView: NSTextView {
    /// The action name of a dictation insert, so Edit shows "Undo Dictation".
    public static let dictationActionName = "Dictation"
    public static let foreignTextHelp = "Text you didn't write in Halo"
    public static let foreignTextRotorLabel = "Text from outside Halo"

    /// Context menu actions refused unless `TextServicesPolicy.allowed` (design D19): Look Up and
    /// Translate (`_rvMenuItemAction`), Writing Tools, and Search With and Share, which hand the
    /// selection to another app or the web.
    static let refusedMenuActions: Set<String> = [
        "_rvMenuItemAction", "showWritingTools:", "_searchWithGoogleFromMenu:", "_performStandardShareMenuItem:",
    ]

    /// True once the view was switched to TextKit 1; it never should be.
    public private(set) var didSwitchToTextKit1 = false
    public var textServicesPolicy: TextServicesPolicy = .shared
    /// The App's paste and copy support; without it every paste is third-party plain text.
    public weak var pasteboardProvider: (any NotePasteboard)?
    /// Size actions step it; the styler restyles when it changes.
    public var readingStyle: ReadingStyle? {
        didSet {
            if let oldValue {
                NotificationCenter.default.removeObserver(self, name: ReadingStyle.didChange, object: oldValue)
            }
            if let readingStyle {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(readingStyleDidChange(_:)), name: ReadingStyle.didChange,
                    object: readingStyle)
            }
        }
    }
    /// Styled source mode; nil in the Reading view.
    public var sourceStyler: SourceStyler? {
        didSet {
            oldValue?.textView = nil
            sourceStyler?.textView = self
            if readingStyle == nil { readingStyle = sourceStyler?.readingStyle }
            sourceStyler?.styleAll()
        }
    }

    /// The Reading view's renderer; nil in source mode.
    public var readingRenderer: ReadingRenderer?
    /// Receives a click on a `.link` (the Reading view). A link never falls through to
    /// AppKit, which would open it with `NSWorkspace` (design D12).
    public var linkHandler: (@MainActor (Any) -> Void)?

    /// Link, mention, tag and slash completion (design D11); nil turns it off.
    public var completionSource: CompletionSource? {
        didSet {
            closeCompletion()
            completion = completionSource.map(CompletionModel.init(source:))
        }
    }
    public internal(set) var completion: CompletionModel?
    let completionPanel = CompletionPanel()
    /// Called after a "Create" row inserted its link: the App creates the note (design D9).
    public var onCreateNote: (@MainActor (String) -> Void)?
    /// Slash commands the App performs (Insert Template…).
    public var onSlashCommand: (@MainActor (SlashCommand) -> Void)?
    /// What VoiceOver hears after a block component is inserted (add-notes-live-editing D2); tests record it.
    public var announce: @MainActor (String) -> Void = NoteComponent.postAnnouncement
    /// Opens a component's chooser anchored at a range and calls back once with the choice, or nil when it was
    /// closed without one (add-notes-live-editing D2).
    public var presentChooser:
        (@MainActor (NoteComponent.Chooser, NSRange, @escaping @MainActor (ComponentChoice?) -> Void) -> Void)?
    /// Image or PDF…: the App opens the file panel and writes the embed where `placement` says (design D2).
    public var onChooseAttachment: (@MainActor (ComponentPlacement) -> Void)?
    /// The choosers this view opens when `presentChooser` is nil.
    lazy var componentChoosers = ComponentChoosers()
    /// Replaces the system beep for a refused list key (tests count it).
    var beepHook: (@MainActor () -> Void)?
    /// Turn Into's answers for the last text and selection a menu asked about.
    var turnIntoAnswers: TurnIntoAnswers?
    /// The block "+" in the gutter (add-notes-live-editing D2, D16).
    lazy var blockPlus: BlockInsertButton = {
        let button = BlockInsertButton()
        button.target = self
        button.action = #selector(showBlockPlusMenu(_:))
        return button
    }()
    /// True from a keystroke until the pointer moves.
    var blockPlusHiddenByTyping = false
    /// The pointer in view coordinates while it is over the text view, else nil (the "+" follows the caret).
    var blockPlusPointer: NSPoint?
    private var blockPlusTracking: NSTrackingArea?
    /// Follows a link in source mode on ⌘-click or ⌘⏎ (design D5).
    public var followLink: (@MainActor (Link) -> Void)?
    /// Called before the owner acts on the view (focus, a click, a key, a paste, an insertion,
    /// a task box toggle), so the App can give a view of a note that another view of it left
    /// behind the note's one editing session again before anything is edited (design D15).
    public var willInteract: (@MainActor () -> Void)?
    /// The undo manager while the view is out of its window (the source view behind the
    /// Reading view), so a task box toggled there is one Undo in the window (design D11).
    var undoManagerFallback: (@MainActor () -> UndoManager?)?

    public override var undoManager: UndoManager? {
        super.undoManager ?? undoManagerFallback?()
    }

    private var contentStorage: NSTextContentStorage?
    private let layoutDelegate = NoteLayoutDelegate()
    private var pendingEdit: (range: NSRange, newLength: Int)?
    private var pendingDictation: [String] = []
    private var pendingKeys: [NSEvent] = []
    private var busyWaiters: [CheckedContinuation<Void, Never>] = []
    private var composingWaiters: [CheckedContinuation<Void, Never>] = []
    private var dictationFlushScheduled = false
    /// While `replace` applies several replacements as one storage edit: each one's range in the text at its turn and
    /// its change in length, in the order applied.
    var editSteps: [(range: NSRange, delta: Int)]?
    /// The latest paste waits for earlier pastes, so closing can drain them in order.
    public var pendingAttachmentPaste: Task<Void, Never>?
    private var editableBeforeBusy = true
    private var keystrokeInterval: OSSignpostIntervalState?
    private lazy var foreignTextRotor = ForeignTextRotor(view: self)

    // MARK: Creation

    public override convenience init(frame frameRect: NSRect) {
        self.init(frame: frameRect, textContainer: nil)
    }

    public convenience init() {
        self.init(frame: .zero)
    }

    /// Always TextKit 2: a container without a text layout manager is replaced by one that has it.
    public override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        var storage: NSTextContentStorage?
        var textContainer = container
        if container?.textLayoutManager == nil {
            let layoutManager = NSTextLayoutManager()
            let newContainer = NSTextContainer(
                size: NSSize(width: frameRect.width, height: CGFloat.greatestFiniteMagnitude))
            newContainer.widthTracksTextView = true
            layoutManager.textContainer = newContainer
            let contentStorage = NSTextContentStorage()
            contentStorage.addTextLayoutManager(layoutManager)
            storage = contentStorage
            textContainer = newContainer
        }
        super.init(frame: frameRect, textContainer: textContainer)
        contentStorage = storage ?? textContentStorage
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("HaloTextView is created in code")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsImageEditing = false
        usesFontPanel = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        smartInsertDeleteEnabled = false
        inlinePredictionType = .no
        mathExpressionCompletionType = .no
        isContinuousSpellCheckingEnabled = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        allowsUndo = true
        drawsBackground = false
        textContainerInset = NSSize(width: NoteLayoutFragment.ruleOffset + HaloTokens.Spacing.sm, height: 0)
        typingAttributes = [
            .font: NSFont.systemFont(ofSize: ReadingStyle.humanSizes[ReadingStyle.defaultStep]),
            .foregroundColor: HaloTokens.Color.ink.nsColor,
        ]
        textLayoutManager?.delegate = layoutDelegate
        NotificationCenter.default.addObserver(
            self, selector: #selector(willSwitchToTextKit1(_:)),
            name: NSTextView.willSwitchToNSLayoutManagerNotification,
            object: self)
        addToolTip(bounds, owner: self, userData: nil)
    }

    @objc private func willSwitchToTextKit1(_ notification: Notification) {
        didSwitchToTextKit1 = true
        HaloLog.notes.error("notes textkit1 switch")
        assertionFailure("notes textkit1 switch")
    }

    // MARK: Provenance

    /// Typed text is first-party, whatever run the caret follows (design D8).
    public override var typingAttributes: [NSAttributedString.Key: Any] {
        get {
            var attributes = super.typingAttributes
            attributes[.haloTaint] = EditorTaint.firstParty.rawValue
            return attributes
        }
        set {
            var attributes = newValue
            attributes[.haloTaint] = EditorTaint.firstParty.rawValue
            super.typingAttributes = attributes
        }
    }

    /// The text's runs that are not first-party.
    public var taintRuns: [EditorTaintRun] {
        textStorage.map { NoteTextTaint.runs(in: $0) } ?? []
    }

    /// Replaces the whole text with `text` and its runs, outside Undo (loading a note).
    public func load(_ text: String, runs: [EditorTaintRun]) {
        let attributed = NSMutableAttributedString(string: text, attributes: typingAttributes)
        NoteTextTaint.apply(runs, to: attributed)
        textStorage?.setAttributedString(attributed)
        undoManager?.removeAllActions(withTarget: self)
        setSelectedRange(NSRange(location: 0, length: 0))
        sourceStyler?.styleAll()
    }

    /// Inserts `text` over the selection with `runs` (offsets into `text`) as one undoable edit.
    @discardableResult
    public func insert(_ text: String, runs: [EditorTaintRun], actionName: String? = nil) -> Bool {
        willInteract?()
        let range = rangeForUserTextChange
        // While an input method composes, the range for a change is its marked text: nothing is inserted then.
        guard isEditable, !hasMarkedText(), let storage = textStorage, range.location != NSNotFound,
            range.location <= storage.length, range.length <= storage.length - range.location,
            shouldChangeText(in: range, replacementString: text)
        else { return false }
        let attributed = NSMutableAttributedString(string: text, attributes: typingAttributes)
        NoteTextTaint.apply(runs, to: attributed)
        storage.replaceCharacters(in: range, with: attributed)
        setSelectedRange(NSRange(location: range.location + attributed.length, length: 0))
        didChangeText()
        if let actionName { undoManager?.setActionName(actionName) }
        return true
    }

    /// Halo's own dictation, inserted in process as first-party text and one Undo (design D8).
    /// The App wraps the view in HaloPlatform's `OwnTextTarget` (`NoteDictationTarget`),
    /// because HaloUI does not depend on HaloPlatform.
    /// While the view is read-only (a Halo write is in progress) or an input method composes, the text waits and is
    /// inserted at the caret once the view is editable and the composition is committed or cancelled; it is never
    /// dropped (add-notes-live-editing D4). True when the words are in the note now, false while they wait.
    @discardableResult
    public func insert(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        guard isEditable, !hasMarkedText() else {
            pendingDictation.append(text)
            return false
        }
        // Words that waited go first, in order.
        flushPendingDictation()
        insertDictation(text)
        return true
    }

    /// Dictated text waiting for the view to be editable again or for a composition to end.
    public var pendingDictationCount: Int { pendingDictation.count }

    /// The view is being left (its note closes, or another view takes the note over): an open composition is kept as
    /// typed, as when the view loses focus, and the dictations that waited land at the caret (D4). Returns, and no
    /// longer holds, the words that cannot land because a Halo write holds the view, for the view that takes over.
    public func landPendingDictation() -> [String] {
        if hasMarkedText() {
            unmarkText()
            inputContext?.discardMarkedText()
        }
        flushPendingDictation()
        let stranded = pendingDictation
        pendingDictation = []
        return stranded
    }

    /// Inserts the waiting dictations, in order, once the view takes text.
    private func flushPendingDictation() {
        guard isEditable, !hasMarkedText(), !pendingDictation.isEmpty else { return }
        let waiting = pendingDictation
        pendingDictation = []
        for text in waiting { insertDictation(text) }
    }

    // MARK: Busy and reload (design D15, K7)

    /// True while a Halo write to this note runs. The view is read-only meanwhile; keys typed
    /// then wait and are replayed in order when it ends, after the reload, so none is lost.
    /// Dictation waits the same way (`insert(_:)`).
    public var isBusy = false {
        didSet {
            guard isBusy != oldValue else { return }
            if isBusy {
                editableBeforeBusy = isEditable
                isEditable = false
                placeBlockPlus(pointer: blockPlusPointer)
                return
            }
            isEditable = editableBeforeBusy
            placeBlockPlus(pointer: blockPlusPointer)
            let waiting = pendingKeys
            pendingKeys = []
            for event in waiting { keyDown(with: event) }
            let resumes = busyWaiters
            busyWaiters.removeAll()
            for resume in resumes { resume.resume() }
        }
    }

    public func waitUntilNotBusy() async {
        while isBusy { await withCheckedContinuation { busyWaiters.append($0) } }
    }

    /// Waits until the view is neither busy nor composing with an input method, so a late write (a stored file's
    /// embed, a chosen template) lands on committed text (add-notes-live-editing D4).
    public func waitUntilWritable() async {
        while isBusy || hasMarkedText() {
            if isBusy {
                await waitUntilNotBusy()
            } else {
                await withCheckedContinuation { composingWaiters.append($0) }
            }
        }
    }

    /// Resumes `waitUntilWritable` callers once the input method committed or cancelled its text, and inserts the
    /// dictations that waited for it after the input method's own call returns, so the commit and the words stay
    /// two Undo steps.
    private func resumeComposingWaiters() {
        guard !hasMarkedText() else { return }
        if !pendingDictation.isEmpty, isEditable, !dictationFlushScheduled {
            dictationFlushScheduled = true
            Task { @MainActor [weak self] in
                self?.dictationFlushScheduled = false
                self?.flushPendingDictation()
            }
        }
        guard !composingWaiters.isEmpty else { return }
        let resumes = composingWaiters
        composingWaiters.removeAll()
        for resume in resumes { resume.resume() }
    }

    public override func unmarkText() {
        super.unmarkText()
        resumeComposingWaiters()
    }

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        resumeComposingWaiters()
    }

    /// Keys typed while busy, not applied yet.
    public var pendingKeyCount: Int { pendingKeys.count }

    public override func keyDown(with event: NSEvent) {
        willInteract?()
        hideBlockPlusForTyping()
        if isBusy {
            pendingKeys.append(event)
            return
        }
        super.keyDown(with: event)
    }

    /// Replaces the text with `text` and its `runs` by the one smallest edit, outside Undo
    /// (a Halo write landed): the selection stays, shifted when it is past the edit, and so
    /// does the scroll position. Typing undo from before the edit is dropped.
    public func reload(_ text: String, runs: [EditorTaintRun]) {
        guard let storage = textStorage else { return }
        let origin = enclosingScrollView?.contentView.bounds.origin
        var selection = selectedRanges.map(\.rangeValue)
        if let (range, replacement) = TextChange.difference(from: storage.string, to: text) {
            // A Halo write closes an open chooser without a choice and says so (add-notes-live-editing D2).
            if componentChoosers.isOpen {
                componentChoosers.cancel()
                announce(Self.chooserClosedByEdit)
            }
            let length = (replacement as NSString).length
            let delta = length - range.length
            storage.replaceCharacters(
                in: range, with: NSAttributedString(string: replacement, attributes: typingAttributes))
            selection = selection.map { Self.shifted($0, past: range, delta: delta) }
            // Typing undo holds offsets into the old text; replaying it over the new text would edit the wrong
            // characters. The Halo write has its own Undo in the window (design D15).
            breakUndoCoalescing()
            undoManager?.removeAllActions(withTarget: self)
            undoManager?.removeAllActions(withTarget: storage)
            sourceStyler?.textDidChange(
                editedRange: NSRange(location: range.location, length: length), changeInLength: delta)
        }
        if NoteTextTaint.runs(in: storage) != runs {
            storage.beginEditing()
            NoteTextTaint.apply(runs, to: storage)
            storage.endEditing()
        }
        setSelectedRanges(selection.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
        if let origin, let clip = enclosingScrollView?.contentView {
            clip.scroll(to: origin)
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        // A Halo write can end a composition; what waited for its end goes on now.
        resumeComposingWaiters()
    }

    /// `range` after `edited` (in the old text) was replaced by `delta` more units. A range
    /// that touched the edit keeps its start and clamps to the new end.
    static func shifted(_ range: NSRange, past edited: NSRange, delta: Int) -> NSRange {
        if range.location >= edited.location + edited.length {
            return NSRange(location: range.location + delta, length: range.length)
        }
        if range.location + range.length <= edited.location { return range }
        let end = max(range.location, range.location + range.length + delta)
        return NSRange(location: range.location, length: end - range.location)
    }

    public override var isEditable: Bool {
        didSet {
            if isEditable != oldValue { placeBlockPlus(pointer: blockPlusPointer) }
            guard isEditable, !oldValue else { return }
            flushPendingDictation()
        }
    }

    private func insertDictation(_ text: String) {
        breakUndoCoalescing()
        let grouped = (undoManager?.groupingLevel ?? 1) == 0
        if grouped { undoManager?.beginUndoGrouping() }
        insert(text, runs: [], actionName: Self.dictationActionName)
        if grouped { undoManager?.endUndoGrouping() }
        breakUndoCoalescing()
    }

    /// Text set by an assistive app is inserted as typing is: first-party (design D8).
    public override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        guard isEditable, let accessibilitySelectedText else { return }
        insert(accessibilitySelectedText, runs: [])
    }

    /// An assistive app that sets the whole value changes only the units that differ (the one smallest edit, by
    /// common prefix and suffix, as one undoable edit): the units it left keep their labels, and the units it put
    /// in are labelled as an outside paste, `third-party`, since it may have taken them from anywhere. AppKit's own
    /// setter would replace the whole text with typing attributes and make every unit first-party. A real AX set
    /// (`AXUIElementSetAttributeValue`) reaches this override and the selected-text one; AppKit's deprecated
    /// `accessibilitySetValue(_:forAttribute:)` has its own implementation and bypasses both, but only code inside
    /// this process can call it, so nothing here may.
    public override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard isEditable, let text = accessibilityValue as? String, let storage = textStorage,
            let (range, replacement) = TextChange.difference(from: storage.string, to: text)
        else { return }
        let length = (replacement as NSString).length
        setSelectedRange(range)
        insert(replacement, runs: length == 0 ? [] : [EditorTaintRun(start: 0, end: length, label: .thirdParty)])
    }

    // MARK: Paste and copy (design D8, D19)

    /// AppKit's own types (Services and drags use the legacy string type) plus Halo's and image data.
    public override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let own = super.readablePasteboardTypes
        return own + NotePaste.readableTypes.filter { !own.contains($0) }
    }

    public override func paste(_ sender: Any?) {
        _ = readPaste(from: NSPasteboard.general, matchStyle: false)
    }

    public override func pasteAsRichText(_ sender: Any?) {
        _ = readPaste(from: NSPasteboard.general, matchStyle: false)
    }

    public override func pasteAsPlainText(_ sender: Any?) {
        _ = readPaste(from: NSPasteboard.general, matchStyle: true)
    }

    /// Drops and services arrive here; they follow the same order as a paste.
    public override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        readPaste(from: pboard, matchStyle: false)
    }

    /// Reads a paste in the design D19 order and inserts it with its provenance.
    @discardableResult
    public func readPaste(from pasteboard: any NotePasteboardReading, matchStyle: Bool) -> Bool {
        willInteract?()
        guard !hasMarkedText() else {
            // A paste never lands in the middle of a composition (add-notes-live-editing D4).
            beep()
            return false
        }
        guard isEditable, let content = NotePaste.read(pasteboard, provider: pasteboardProvider, matchStyle: matchStyle)
        else { return false }
        switch content {
        case .attachments:
            return pasteboardProvider?.pasteAttachments(from: pasteboard, into: self) ?? false
        case .text(let text, let runs):
            insert(text, runs: runs)
            return true
        }
    }

    public override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        pasteboardProvider == nil
            ? super.writablePasteboardTypes : super.writablePasteboardTypes + [NotePaste.taintRunsType]
    }

    public override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == NotePaste.taintRunsType else { return super.writeSelection(to: pboard, type: type) }
        let ranges = selectedRanges.map(\.rangeValue)
        guard let provider = pasteboardProvider, ranges.count == 1, let range = ranges.first, range.length > 0,
            let storage = textStorage,
            let data = NotePaste.payload(
                text: (storage.string as NSString).substring(with: range),
                runs: NoteTextTaint.runs(in: storage, range: range), provider: provider)
        else { return false }
        return pboard.setData(data, forType: type)
    }

    // MARK: Text services (design D19)

    public override var writingToolsBehavior: NSWritingToolsBehavior {
        get { textServicesPolicy.allowed ? .default : .none }
        set {}
    }

    public override func validRequestor(
        forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?
    ) -> Any? {
        textServicesPolicy.allowed ? super.validRequestor(forSendType: sendType, returnType: returnType) : nil
    }

    public override func showDefinition(for attrString: NSAttributedString?, at textBaselineOrigin: NSPoint) {
        guard textServicesPolicy.allowed else { return }
        super.showDefinition(for: attrString, at: textBaselineOrigin)
    }

    public override func quickLook(with event: NSEvent) {
        guard textServicesPolicy.allowed else { return }
        super.quickLook(with: event)
    }

    public override func quickLookPreviewItems(_ sender: Any?) {
        guard textServicesPolicy.allowed else { return }
        super.quickLookPreviewItems(sender)
    }

    /// The note's own context menu items (Mark as My Own Writing, Open As Of…, Move to Trash), after the text
    /// items (add-notes-editor D8, D14, D18). Nil outside a note. Insert and Turn Into come first
    /// (add-notes-live-editing D2, D3).
    public var noteMenuItems: (@MainActor () -> [NSMenuItem])?

    public override func menu(for event: NSEvent) -> NSMenu? {
        guard let base = super.menu(for: event) else { return nil }
        let menu = textServicesPolicy.allowed ? base : Self.privateMenu(base)
        let components = componentMenuItems()
        if !components.isEmpty {
            if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
            for item in components.reversed() { menu.insertItem(item, at: 0) }
        }
        if let items = noteMenuItems?(), !items.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for item in items { menu.addItem(item) }
        }
        return menu
    }

    /// The menu without Look Up, Translate, Writing Tools, Search With, Share and Services.
    static func privateMenu(_ menu: NSMenu) -> NSMenu {
        let services = NSApp?.servicesMenu
        for item in menu.items.reversed() {
            let action = item.action.map(NSStringFromSelector) ?? ""
            if refusedMenuActions.contains(action) || (services != nil && item.submenu === services) {
                menu.removeItem(item)
            }
        }
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, previousWasSeparator {
                menu.removeItem(item)
            } else {
                previousWasSeparator = item.isSeparatorItem
            }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        return menu
    }

    // MARK: Text size (design D5)

    @objc public func makeTextLarger(_ sender: Any?) { readingStyle?.bigger() }
    @objc public func makeTextSmaller(_ sender: Any?) { readingStyle?.smaller() }
    @objc public func makeTextStandardSize(_ sender: Any?) { readingStyle?.actualSize() }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(makeTextLarger(_:)): return readingStyle?.canGrow ?? false
        case #selector(makeTextSmaller(_:)): return readingStyle?.canShrink ?? false
        case #selector(makeTextStandardSize(_:)): return !(readingStyle?.isDefault ?? true)
        case #selector(formatLink(_:)):
            let why = linkHelp
            explain(item, why?.tooltip, accessibility: why?.accessibility)
            return isEditable && selectedRange().length > 0 && canInsert(.link)
        case #selector(editLink(_:)):
            explain(item, editLinkHelp)
            return isEditable && readingRenderer == nil && !hasMarkedText() && editableLink() != nil
        case #selector(insertNoteComponent(_:)):
            guard let menuItem = item as? NSMenuItem, let request = menuItem.representedObject as? NoteComponentRequest
            else { return false }
            if readingRenderer == nil, isEditable, hasMarkedText() {
                menuItem.toolTip = Self.finishComposingFirst
                menuItem.setAccessibilityHelp(Self.finishComposingFirst)
            } else if case .atCaret = request.placement, isEditable, readingRenderer == nil {
                // An item off where the caret is says why (design D2 "Where a block can go").
                let region = BlockEdits.region(in: string, selection: selectedRange())
                let why = request.component.unavailableHelp(in: region, plusListsIt: true)
                menuItem.toolTip = why?.tooltip ?? request.component.help
                menuItem.setAccessibilityHelp(why?.accessibility)
            } else if readingRenderer != nil {
                menuItem.toolTip = Self.switchToSourceToAdd
                menuItem.setAccessibilityHelp(Self.switchToSourceToAdd)
            }
            return canInsert(request.component, placement: request.placement)
        case let action? where Self.turnIntoActions.contains(action):
            guard let component = Self.turnIntoItems.first(where: { $0.action == action })?.component else {
                return false
            }
            explain(item, turnIntoHelp(component))
            return canTurnInto(component)
        case #selector(formatIndent(_:)), #selector(formatOutdent(_:)):
            explain(item, formatHelp)
            return isEditable && readingRenderer == nil && !hasMarkedText()
        case let action? where Self.formatActions.contains(action):
            explain(item, formatHelp)
            return isEditable && !hasMarkedText()
        default: return super.validateUserInterfaceItem(item)
        }
    }

    /// Sets a menu item's help to why it is off (nil where it acts), for the pointer and for VoiceOver.
    private func explain(_ item: any NSValidatedUserInterfaceItem, _ why: String?, accessibility: String? = nil) {
        guard let menuItem = item as? NSMenuItem else { return }
        menuItem.toolTip = why
        menuItem.setAccessibilityHelp(accessibility ?? why)
    }

    @objc private func readingStyleDidChange(_ notification: Notification) {
        sourceStyler?.styleAll()
        readingRenderer?.restyle()
    }

    // MARK: Links (design D5, D12)

    public override func clicked(onLink link: Any, at charIndex: Int) {
        linkHandler?(link)
    }

    /// In source mode a plain click places the caret; ⌘-click follows a link and a click on a
    /// task box toggles it (design D5, D11).
    public override func mouseDown(with event: NSEvent) {
        willInteract?()
        if let link = linkToFollow(for: event) {
            followLink?(link)
            return
        }
        if readingRenderer == nil, isEditable, event.clickCount == 1,
            event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
            let marker = taskMarker(containing: characterIndex(at: event))
        {
            toggleTask(markerAt: marker)
            return
        }
        super.mouseDown(with: event)
    }

    /// The character under a mouse event (not the insertion point beside it).
    func characterIndex(at event: NSEvent) -> Int {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        guard index > 0, let layoutManager = textLayoutManager,
            let fragment = layoutManager.textLayoutFragment(
                for: CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)),
            let storage = textContentStorage
        else { return index }
        // An insertion point after the glyph the pointer is over belongs to the glyph before it.
        let start = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        let caret = firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
        let screen = window?.convertPoint(toScreen: event.locationInWindow) ?? .zero
        return index > start && screen.x < caret.minX ? index - 1 : index
    }

    /// ⌘⏎ with the caret inside a link follows it. ⌘K with a selection in an editable note is Link…, and with the
    /// caret in a link Edit Link…, ahead of the menu's Command Palette, which keeps ⌘K everywhere else (design D11,
    /// D18; add-notes-live-editing D5).
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let commandOnly = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76, commandOnly,
            window?.firstResponder === self, readingRenderer == nil, let followLink,
            let link = link(at: selectedRange().location, includingEnd: true)
        {
            followLink(link)
            return true
        }
        if event.type == .keyDown, commandOnly, event.charactersIgnoringModifiers?.lowercased() == "k",
            window?.firstResponder === self, readingRenderer == nil, isEditable
        {
            // ⌘K edits the link at the caret, or links the selection where a link can go; anywhere else it stays
            // the palette (D5).
            if selectedRange().length > 0, canInsert(.link) {
                formatLink(nil)
                return true
            }
            if editableLink() != nil {
                editLink(nil)
                return true
            }
        }
        // Calendar owns ⌘I, ⌘+ and ⌘− in the menu while it ships. When those items are disabled (a note is
        // focused, or Day and Week are not showing), the editor still answers them (add-notes-editor D5, D11).
        if event.type == .keyDown, commandOnly, window?.firstResponder === self {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+",
                "=" where readingStyle?.canGrow == true:
                makeTextLarger(nil)
                return true
            case "-" where readingStyle?.canShrink == true:
                makeTextSmaller(nil)
                return true
            case "i" where isEditable && readingRenderer == nil:
                formatItalic(nil)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateLinkCursor(commandHeld: event.modifierFlags.contains(.command))
        blockPlusPointer = convert(event.locationInWindow, from: nil)
        blockPlusPointerMoved(event)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea === blockPlusTracking || event.trackingArea == nil else { return }
        blockPlusPointer = nil
        placeBlockPlus(pointer: nil)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let blockPlusTracking { removeTrackingArea(blockPlusTracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        blockPlusTracking = area
    }

    public override func accessibilityChildren() -> [Any]? {
        let others = (super.accessibilityChildren() ?? []).filter { !($0 is BlockInsertButton) }
        guard blockPlus.superview === self, !blockPlus.isHidden else { return others }
        return others + [blockPlus]
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updateLinkCursor(commandHeld: event.modifierFlags.contains(.command))
    }

    // MARK: Completion keys (design D11)

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        hideBlockPlusForTyping()
        super.insertText(string, replacementRange: replacementRange)
        updateCompletion(openNew: true)
        resumeComposingWaiters()
    }

    public override func deleteBackward(_ sender: Any?) {
        super.deleteBackward(sender)
        updateCompletion(openNew: false)
    }

    public override func doCommand(by selector: Selector) {
        if handleCompletionCommand(selector) { return }
        if handleBlockKey(selector) { return }
        super.doCommand(by: selector)
    }

    public override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        if !stillSelectingFlag, completion?.context != nil { updateCompletion(openNew: false) }
        if !stillSelectingFlag, blockPlusPointer == nil { placeBlockPlus(pointer: nil) }
    }

    public override func becomeFirstResponder() -> Bool {
        willInteract?()
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        closeCompletion()
        return super.resignFirstResponder()
    }

    // MARK: Editing hooks

    public override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings) else {
            return false
        }
        let ranges = affectedRanges.map(\.rangeValue)
        if let replacementStrings, let lower = ranges.map(\.location).min(),
            let upper = ranges.map({ $0.location + $0.length }).max()
        {
            let removed = ranges.reduce(0) { $0 + $1.length }
            let inserted = replacementStrings.reduce(0) { $0 + ($1 as NSString).length }
            pendingEdit = (NSRange(location: lower, length: upper - lower), upper - lower - removed + inserted)
            if keystrokeInterval == nil {
                keystrokeInterval = HaloLog.signposter.beginInterval("editorKeystroke")
            }
        }
        return true
    }

    /// Undo and Redo do not ask `shouldChangeText`, so `UndoneTextReporter` says what they changed for the styler.
    func willReportUndo(of range: NSRange, changeInLength delta: Int) {
        pendingEdit = (NSRange(location: range.location, length: range.length - delta), range.length)
    }

    public override func didChangeText() {
        super.didChangeText()
        if let edit = pendingEdit {
            pendingEdit = nil
            let delta = edit.newLength - edit.range.length
            sourceStyler?.textDidChange(
                editedRange: NSRange(location: edit.range.location, length: edit.newLength), changeInLength: delta)
        }
        if let interval = keystrokeInterval {
            keystrokeInterval = nil
            HaloLog.signposter.endInterval("editorKeystroke", interval)
        }
        placeBlockPlus(pointer: blockPlusPointer)
        if componentChoosers.isOpen {
            // An edit while a chooser is open (a dictation landing in the note) closes it without a choice, so
            // the choice never commits to text that moved (add-notes-live-editing D2).
            componentChoosers.cancel()
            announce(Self.chooserClosedByEdit)
        }
    }

    /// Said when an edit closed an open chooser.
    public static let chooserClosedByEdit = "The note changed, so nothing was inserted."

    /// The character range of the text laid out in the viewport, or nil before layout.
    public var visibleCharacterRange: NSRange? {
        guard let layoutManager = textLayoutManager, let storage = textContentStorage,
            let viewport = layoutManager.textViewportLayoutController.viewportRange
        else { return nil }
        let start = storage.offset(from: storage.documentRange.location, to: viewport.location)
        let end = storage.offset(from: storage.documentRange.location, to: viewport.endLocation)
        return NSRange(location: start, length: max(0, end - start))
    }

    // MARK: Accessibility (design D8)

    public override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        super.accessibilityCustomRotors()
            + [NSAccessibilityCustomRotor(label: Self.foreignTextRotorLabel, itemSearchDelegate: foreignTextRotor)]
    }

    /// The ranges the "Text from outside Halo" rotor visits, in order.
    public var foreignTextRanges: [NSRange] {
        textStorage.map { NoteTextTaint.foreignRanges(in: $0) } ?? []
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
        if window != nil { placeBlockPlus(pointer: blockPlusPointer) }
    }
}

extension HaloTextView: NSViewToolTipOwner {
    /// The margin rule's help tag, only beside lines that hold text from outside Halo.
    public func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard point.x < textContainerOrigin.x, let layoutManager = textLayoutManager else { return "" }
        let local = CGPoint(x: 0, y: point.y - textContainerOrigin.y)
        guard let fragment = layoutManager.textLayoutFragment(for: local),
            let paragraph = fragment.textElement as? NSTextParagraph
        else { return "" }
        for line in fragment.textLineFragments {
            let bounds = line.typographicBounds.offsetBy(dx: 0, dy: fragment.layoutFragmentFrame.minY)
            if bounds.minY <= local.y, local.y < bounds.maxY,
                NoteLayoutFragment.isForeign(paragraph.attributedString, line.characterRange)
            {
                return Self.foreignTextHelp
            }
        }
        return ""
    }
}

/// The "Text from outside Halo" rotor: steps through the ranges that are not first-party.
final class ForeignTextRotor: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    weak var view: HaloTextView?

    init(view: HaloTextView) {
        self.view = view
    }

    func rotor(
        _ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let view else { return nil }
        let ranges = MainActor.assumeIsolated { view.foreignTextRanges }
        let current = searchParameters.currentItem?.targetRange
        let next: NSRange?
        switch searchParameters.searchDirection {
        case .next:
            next = ranges.first { current == nil || $0.location > current!.location }
        case .previous:
            next = ranges.last { current == nil || $0.location < current!.location }
        @unknown default:
            next = nil
        }
        guard let next else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: view)
        result.targetRange = next
        return result
    }
}
