import AppKit
import SwiftUI

/// Which of the note editor's two modes is showing (design D5).
public enum NoteEditorMode: Sendable, Equatable {
    case source
    case reading
}

/// The note editor column (design D5), on the `DictationDetailScrollView` pattern: one
/// `NSScrollView` fills the column, paints `ground` under the floating sidebar and the toolbar,
/// and takes the toolbar edge from `automaticallyAdjustsContentInsets`. Its document view is
/// either mode's `HaloTextView`, text leading-aligned in the 680 pt measure. Switching modes is
/// a cut that keeps the top visible block in place; it never changes the note's text.
public final class NoteEditorScrollView: NSScrollView {
    public let sourceView: HaloTextView
    public let readingView: HaloTextView
    public let renderer: ReadingRenderer
    public private(set) var mode: NoteEditorMode = .source
    /// The plan the Reading view shows, which maps blocks between the two modes.
    public private(set) var plan: ReadingPlan?

    /// `actions.toggleTask` is answered here: a Reading view task box edits the source view's
    /// `[ ]` as one undoable change, so the App saves it like typing (design D11).
    public init(readingStyle: ReadingStyle, actions: ReadingActions) {
        let source = HaloTextView(frame: .zero)
        sourceView = source
        readingView = HaloTextView(frame: .zero)
        var own = actions
        own.toggleTask = { [weak source] offset in source?.toggleTask(markerAt: offset) }
        renderer = ReadingRenderer(readingStyle: readingStyle, actions: own)
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = HaloTokens.Color.ground.nsColor
        automaticallyAdjustsContentInsets = true
        borderType = .noBorder
        for view in [sourceView, readingView] {
            view.isVerticallyResizable = true
            view.isHorizontallyResizable = false
            view.autoresizingMask = [.width]
            view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            view.textContainer?.widthTracksTextView = false
            view.readingStyle = readingStyle
        }
        readingView.isEditable = false
        readingView.setAccessibilityLabel(Self.readingLabel)
        sourceView.setAccessibilityLabel(Self.sourceLabel)
        sourceView.undoManagerFallback = { [weak self] in self?.window?.undoManager }
        documentView = sourceView
    }

    required init?(coder: NSCoder) { nil }

    public static let sourceLabel = "Note"
    public static let readingLabel = "Reading view"

    /// The text view showing now.
    public var activeTextView: HaloTextView { mode == .source ? sourceView : readingView }

    // MARK: Modes

    /// Shows the Reading view of `plan` (the note as the source view holds it), with the block
    /// at the top of the source view at the top.
    public func showReading(_ plan: ReadingPlan) {
        let top = mode == .source ? topVisibleOffset(in: sourceView) : nil
        let anchor = plan.displayOffset(forSource: top ?? 0)
        self.plan = plan
        renderer.render(plan, into: readingView, anchor: anchor)
        show(readingView, mode: .reading)
        if top != nil { scroll(readingView, toOffset: anchor) }
    }

    /// Shows the source view, with the block at the top of the Reading view at the top.
    public func showSource() {
        guard mode == .reading else { return }
        let top = topVisibleOffset(in: readingView)
        show(sourceView, mode: .source)
        if let plan, let top { scroll(sourceView, toOffset: plan.sourceOffset(forDisplay: top)) }
    }

    /// The index of the top-level block at the top of the viewport, counted in the plan's blocks.
    public func topBlockIndex() -> Int? {
        guard let plan, let offset = topVisibleOffset(in: activeTextView) else { return nil }
        return mode == .source ? plan.blockIndex(forSource: offset) : plan.blockIndex(forDisplay: offset)
    }

    private func show(_ view: HaloTextView, mode: NoteEditorMode) {
        let wasFirstResponder = window?.firstResponder === activeTextView
        self.mode = mode
        if documentView !== view { documentView = view }
        fitMeasure()
        if wasFirstResponder { window?.makeFirstResponder(view) }
    }

    // MARK: Measure

    public override func tile() {
        super.tile()
        fitMeasure()
    }

    /// Where a note's text starts: the content inset plus the block "+"'s 24 pt gutter (add-notes-live-editing
    /// D16). The title uses the same leading padding, so the text stays aligned with it in every view.
    public static let textLeading = HaloTokens.Layout.contentInset + BlockInsertButton.gutter

    /// Text leading-aligned with the title after the gutter, no wider than the measure (which gives up the gutter's
    /// 24 pt at narrow widths).
    private func fitMeasure() {
        let inset = HaloTokens.Layout.contentInset
        let leading = Self.textLeading
        let width = max(1, min(HaloTokens.Layout.readingMeasure, contentView.bounds.width - leading - inset))
        for view in [sourceView, readingView] {
            if view.textContainerInset != NSSize(width: leading, height: inset) {
                view.textContainerInset = NSSize(width: leading, height: inset)
            }
            if view.textContainer?.size.width != width {
                view.textContainer?.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            }
            view.minSize = NSSize(width: 0, height: contentView.bounds.height)
        }
        if let view = documentView, view.frame.width != contentView.bounds.width {
            view.setFrameSize(NSSize(width: contentView.bounds.width, height: view.frame.height))
        }
    }

    // MARK: Scroll position

    /// The character offset at the top of the viewport, below the toolbar.
    public func topVisibleOffset(in view: HaloTextView) -> Int? {
        guard let layoutManager = view.textLayoutManager, let storage = view.textContentStorage else { return nil }
        let top = contentView.bounds.minY + contentInsets.top - view.textContainerOrigin.y
        layoutManager.ensureLayout(for: CGRect(x: 0, y: max(0, top), width: 1, height: contentView.bounds.height))
        var probe = max(0, top)
        while probe < top + contentView.bounds.height {
            if let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: probe)) {
                return storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            }
            probe += 4
        }
        return nil
    }

    /// Scrolls so the paragraph holding `offset` starts at the top of the viewport.
    public func scroll(_ view: HaloTextView, toOffset offset: Int) {
        guard let layoutManager = view.textLayoutManager, let storage = view.textContentStorage,
            let location = storage.location(storage.documentRange.location, offsetBy: offset),
            let range = NSTextRange(location: storage.documentRange.location, end: location)
        else { return }
        layoutManager.ensureLayout(for: range)
        guard let fragment = layoutManager.textLayoutFragment(for: location) else { return }
        let lines = fragment.textLineFragments.first?.typographicBounds.minY ?? 0
        let y = fragment.layoutFragmentFrame.minY + lines + view.textContainerOrigin.y - contentInsets.top
        let height = layoutManager.usageBoundsForTextContainer.height + 2 * view.textContainerInset.height
        if view.frame.height < y + contentView.bounds.height {
            view.setFrameSize(NSSize(width: view.frame.width, height: max(height, y + contentView.bounds.height)))
        }
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }
}

extension ReadingPlan {
    /// The index of the rendered top-level block that holds `sourceOffset`.
    public func blockIndex(forSource sourceOffset: Int) -> Int {
        max(0, (marks.lastIndex { $0.source <= sourceOffset }) ?? 0)
    }

    /// The index of the rendered top-level block shown at `displayOffset`.
    public func blockIndex(forDisplay displayOffset: Int) -> Int {
        max(0, (marks.lastIndex { $0.display <= displayOffset }) ?? 0)
    }
}

/// The note editor in SwiftUI: hosts the App's `NoteEditorScrollView`, which owns both modes'
/// text views, so a mode switch or a SwiftUI update never recreates them.
public struct NoteEditorView: NSViewRepresentable {
    private let editor: NoteEditorScrollView

    public init(editor: NoteEditorScrollView) {
        self.editor = editor
    }

    public func makeNSView(context: Context) -> NoteEditorScrollView { editor }

    public func updateNSView(_ view: NoteEditorScrollView, context: Context) {}
}
